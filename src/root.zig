//! Read-only workspace discovery for a stable POSIX directory tree.
const std = @import("std");
const yaml = @import("yaml");
const tinyglobby = @import("tinyglobby");
const targets = @import("smithers").repo_targets;
const sources = targets.WorkspaceSources;
const Allocator = std.mem.Allocator;
const Dir = std.Io.Dir;
const Text = []const u8;

pub const Snapshot = sources.Snapshot;
pub const Error = targets.Error;
pub const ExpansionLimits = tinyglobby.ExpansionLimits;

pub const Options = struct {
    /// Reject a partially expanded workspace selector before reading manifests.
    strict_brace_limits: ?ExpansionLimits = null,
    limits: sources.Limits = .{},
    max_yaml_bytes: usize = 2 * 1024 * 1024,
    /// Skip links encountered by the walker in a trusted checkout. No link is followed.
    skip_symlinks: bool = false,
};

/// Borrows root for this call. The caller owns the result and must call deinit.
pub fn discover(allocator: Allocator, io: std.Io, root: Dir, options: Options) Error!Snapshot {
    var adapter: Adapter = .{ .root = root, .allocator = allocator, .options = options };
    return sources.discover(allocator, io, .{
        .context = &adapter,
        .workspace_patterns = Adapter.patterns,
        .manifests = Adapter.manifests,
        .read = Adapter.read,
        .exists = Adapter.exists,
    }, options.limits);
}

const Adapter = struct {
    root: Dir,
    allocator: Allocator,
    options: Options,

    fn get(ctx: ?*anyopaque) *const Adapter {
        return @ptrCast(@alignCast(ctx.?));
    }

    fn manifests(ctx: ?*anyopaque, arena: Allocator, io: std.Io, selected: []const Text, ignore: []const Text) Error![]const Text {
        const self = get(ctx);
        // Use a freeing allocator for the walker's per-path scratch buffers.
        var paths = tinyglobby.glob(self.allocator, io, self.root, selected, .{
            .strict_brace_limits = self.options.strict_brace_limits,
            .ignore = ignore,
            .skip_symlinks = self.options.skip_symlinks,
        }) catch |err| return mapError(err);
        defer paths.deinit();
        if (paths.items.len > self.options.limits.max_members) return error.LimitExceeded;
        const copied = try arena.alloc(Text, paths.items.len);
        for (copied, paths.items) |*dst, path| dst.* = try arena.dupe(u8, path);
        return copied;
    }

    fn open(self: *const Adapter, io: std.Io, path: Text) !std.Io.File {
        // Reopen one component at a time, including after the glob walk.
        var dir = self.root;
        var owned = false;
        defer if (owned) dir.close(io);
        var parts = std.mem.splitScalar(u8, path, '/');
        while (parts.next()) |part| {
            if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return error.InvalidPath;
            if (parts.peek() == null) {
                if ((try dir.statFile(io, part, .{ .follow_symlinks = false })).kind != .file) return error.Filesystem;
                return dir.openFile(io, part, .{ .follow_symlinks = false });
            }
            const child = try dir.openDir(io, part, .{ .follow_symlinks = false });
            if (owned) dir.close(io);
            dir = child;
            owned = true;
        }
        return error.InvalidPath;
    }

    fn exists(ctx: ?*anyopaque, io: std.Io, path: Text) Error!bool {
        const file = get(ctx).open(io, path) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return mapError(err),
        };
        file.close(io);
        return true;
    }

    fn read(ctx: ?*anyopaque, arena: Allocator, io: std.Io, path: Text, limit: usize) Error!Text {
        const file = get(ctx).open(io, path) catch |err| return mapError(err);
        defer file.close(io);
        var reader = file.reader(io, &.{});
        const data = reader.interface.allocRemaining(arena, .limited(limit +| 1)) catch |err| switch (err) {
            error.ReadFailed => return mapError(reader.err.?),
            else => return mapError(err),
        };
        if (data.len > limit) return error.LimitExceeded;
        return data;
    }

    fn patterns(ctx: ?*anyopaque, arena: Allocator, io: std.Io, path: Text) Error![]const Text {
        const options = get(ctx).options;
        const bytes = try read(ctx, arena, io, path, options.max_yaml_bytes);
        const doc = yaml.parse(arena, bytes, .{
            .merge_keys = false,
            .max_depth = 64,
            .max_alias_nodes = 4096,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NestingTooDeep, error.AliasBudgetExceeded => return error.LimitExceeded,
            error.YamlParseError => return error.InvalidWorkspace,
        };
        const packages = doc.get("packages") orelse return error.InvalidWorkspace;
        if (packages != .seq or packages.seq.len == 0) return error.InvalidWorkspace;
        // yaml.Value.get uses the last matching key. Refuse ambiguous declarations.
        var seen = false;
        for (doc.map) |pair| {
            if (pair.key == .string and std.mem.eql(u8, pair.key.string, "packages")) {
                if (seen) return error.InvalidWorkspace;
                seen = true;
            }
        }
        if (packages.seq.len > options.limits.max_patterns) return error.LimitExceeded;
        const result = try arena.alloc(Text, packages.seq.len);
        for (packages.seq, result) |item, *pattern| {
            if (item != .string or item.string.len == 0) return error.InvalidWorkspace;
            pattern.* = item.string;
        }
        return result;
    }
};

fn mapError(err: anyerror) Error {
    return switch (err) {
        error.Canceled => error.Canceled,
        error.OutOfMemory => error.OutOfMemory,
        error.ExpansionLimit, error.DepthLimit, error.WorkLimit => error.LimitExceeded,
        error.EntryLimitExceeded, error.ResultLimitExceeded, error.DepthLimitExceeded, error.MatchLimit, error.PatternTooLong, error.StreamTooLong => error.LimitExceeded,
        error.InvalidPattern, error.InvalidUtf8, error.InvalidPath => error.InvalidPath,
        else => error.Filesystem,
    };
}

const t = std.testing;
const yaml_file = "pnpm-workspace.yaml";

fn put(root: Dir, path: Text, data: Text) !void {
    if (std.fs.path.dirnamePosix(path)) |parent| try root.createDirPath(t.io, parent);
    try root.writeFile(t.io, .{ .sub_path = path, .data = data });
}

test "Smithers rejects named classes but explicit ranges select the same ASCII directories" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try put(tmp.dir, yaml_file, "packages: ['packages/[[:alpha:]]']");
    try put(tmp.dir, "packages/a/package.json", "{\"name\":\"a\"}");
    try put(tmp.dir, "packages/é/package.json", "{\"name\":\"accented\"}");
    try t.expectError(error.InvalidPath, discover(t.allocator, t.io, tmp.dir, .{}));
    try put(tmp.dir, yaml_file, "packages: ['packages/[a-zA-Z]']");
    var positive = try discover(t.allocator, t.io, tmp.dir, .{});
    defer positive.deinit();
    try t.expectEqual(1, positive.members.len);
    try t.expectEqualStrings("a", positive.get("packages/a").?.name);
    try put(tmp.dir, yaml_file, "packages: ['packages/*', '!packages/[[:alpha:]]']");
    try t.expectError(error.InvalidPath, discover(t.allocator, t.io, tmp.dir, .{}));
    try put(tmp.dir, yaml_file, "packages: ['packages/*', '!packages/[a-zA-Z]']");
    var negative = try discover(t.allocator, t.io, tmp.dir, .{});
    defer negative.deinit();
    try t.expectEqual(1, negative.members.len);
    try t.expectEqualStrings("accented", negative.get("packages/é").?.name);
}

test "workspace limits reject partial membership in both directions" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try put(tmp.dir, yaml_file, "packages: ['packages/{a,b}']");
    try put(tmp.dir, "packages/a/package.json", "{\"name\":\"a\"}");
    try put(tmp.dir, "packages/b/package.json", "{\"name\":\"b\"}");
    for ([_]ExpansionLimits{
        .{ .max_results = 1 },
        .{ .max_bytes = 2 },
        .{ .max_depth = 0 },
        .{ .max_work = 1 },
    }) |limits| try t.expectError(error.LimitExceeded, discover(t.allocator, t.io, tmp.dir, .{ .strict_brace_limits = limits }));

    const exact: Options = .{ .strict_brace_limits = .{ .max_results = 2 } };
    var both = try discover(t.allocator, t.io, tmp.dir, exact);
    defer both.deinit();
    try t.expectEqual(2, both.members.len);
    try t.expectEqualStrings("a", both.get("packages/a").?.name);
    try t.expectEqualStrings("b", both.get("packages/b").?.name);
    try put(tmp.dir, yaml_file, "packages: ['packages/*', '!packages/{a,b}']");
    try t.expectError(error.LimitExceeded, discover(t.allocator, t.io, tmp.dir, .{ .strict_brace_limits = .{ .max_results = 1 } }));
    var excluded = try discover(t.allocator, t.io, tmp.dir, exact);
    defer excluded.deinit();
    try t.expectEqual(0, excluded.members.len);
}

test "YAML aliases, quoted patterns, exclusions, ignored trees and nested members" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try put(tmp.dir, yaml_file,
        \\members: &members
        \\  - '!packages/skip'
        \\  - './packages/**/' # overlaps the next entry
        \\  - "packages/\u0061"
        \\  - '\!apps/*'
        \\packages: *members
        \\linkWorkspacePackages: true
    );
    try put(tmp.dir, "packages/a/work/package.json", "{\"name\":\"nested\"}");
    try put(tmp.dir, "packages/a/package.json", "{\"name\":\"outer\",\"private\":true}");
    try put(tmp.dir, "!apps/demo/package.json", "{\"name\":\"demo\"}");
    for ([_]Text{
        "packages/skip/package.json",
        "packages/node_modules/dep/package.json",
        "packages/a/bower_components/dep/package.json",
        "packages/.hidden/package.json",
        "undeclared/package.json",
    }) |ignored| try put(tmp.dir, ignored, "invalid");
    var result = try discover(t.allocator, t.io, tmp.dir, .{});
    defer result.deinit();
    try t.expectEqual(3, result.members.len);
    try t.expectEqualStrings("!apps/demo", result.members[0].directory);
    try t.expectEqualStrings("packages/a", result.members[1].directory);
    try t.expectEqualStrings("nested", result.members[2].name);
    try t.expect(result.get("packages/a").?.manifest.object.get("private").?.bool);
}

test "reject malformed packages, duplicate declarations and merge keys as a source" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]Text{
        "",                    "null",           "[]",                           "packages: null",      "packages: {}",   "packages: packages/*",
        "packages: []",        "packages: ['']", "packages: [false]",            "packages: [7]",       "packages: [{}]", "packages: [[]]",
        "packages: [a, null]", "packages: [a",   "packages: [a]\npackages: [b]", "<<: {packages: [a]}",
    }) |input| {
        try put(tmp.dir, yaml_file, input);
        try t.expectError(error.InvalidWorkspace, discover(t.allocator, t.io, tmp.dir, .{}));
    }
}

test "honor exact file bounds and reject excess bytes, patterns, members or nesting" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const input = "packages: ['.']";
    const manifest = "{\"name\":\"root\"}";
    try put(tmp.dir, yaml_file, input);
    try put(tmp.dir, "package.json", manifest);
    var result = try discover(t.allocator, t.io, tmp.dir, .{
        .max_yaml_bytes = input.len,
        .limits = .{ .max_manifest_bytes = manifest.len },
    });
    defer result.deinit();
    try t.expectEqualStrings("root", result.get(".").?.name);
    for ([_]Options{
        .{ .max_yaml_bytes = input.len - 1 },
        .{ .limits = .{ .max_manifest_bytes = manifest.len - 1 } },
        .{ .limits = .{ .max_patterns = 0 } },
        .{ .limits = .{ .max_members = 0 } },
    }) |opts| try t.expectError(error.LimitExceeded, discover(t.allocator, t.io, tmp.dir, opts));
    const opens: [70]u8 = @splat('[');
    const closes: [70]u8 = @splat(']');
    try put(tmp.dir, yaml_file, input ++ "\nextra: " ++ opens ++ closes);
    try t.expectError(error.LimitExceeded, discover(t.allocator, t.io, tmp.dir, .{}));
}

test "preserve Smithers errors for invalid paths, malformed manifests and duplicate names" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try put(tmp.dir, yaml_file, "packages: ['../escape']");
    try t.expectError(error.InvalidPath, discover(t.allocator, t.io, tmp.dir, .{}));
    try put(tmp.dir, yaml_file, "packages: ['*']");
    try put(tmp.dir, "a/package.json", "{\"name\":\"shared\"}");
    for ([_]Text{ "{", "{}", "{\"name\":5}" }) |invalid| {
        try put(tmp.dir, "b/package.json", invalid);
        try t.expectError(error.InvalidManifest, discover(t.allocator, t.io, tmp.dir, .{}));
    }
    try put(tmp.dir, "b/package.json", "{\"name\":\"shared\"}");
    try t.expectError(error.DuplicateMember, discover(t.allocator, t.io, tmp.dir, .{}));
}

test "skip is explicit, never follows linked directories or files, and still rejects linked YAML" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try put(tmp.dir, yaml_file, "packages: ['apps/*']");
    try put(tmp.dir, "real/package.json", "{\"name\":\"hidden\"}");
    try tmp.dir.createDirPath(t.io, "apps/file");
    try tmp.dir.symLink(t.io, "../real", "apps/dir", .{});
    try tmp.dir.symLink(t.io, "../../real/package.json", "apps/file/package.json", .{});
    try t.expectError(error.Filesystem, discover(t.allocator, t.io, tmp.dir, .{}));
    var result = try discover(t.allocator, t.io, tmp.dir, .{ .skip_symlinks = true });
    defer result.deinit();
    try t.expectEqual(0, result.members.len);
    var adapter: Adapter = .{ .root = tmp.dir, .allocator = t.allocator, .options = .{} };
    for ([_]Text{ "apps/dir/package.json", "apps/file/package.json" }) |path| {
        try t.expectError(error.Filesystem, Adapter.read(&adapter, t.allocator, t.io, path, 128));
    }
    try t.expect(try Adapter.exists(&adapter, t.io, "real/package.json"));
    try t.expect(!try Adapter.exists(&adapter, t.io, "missing"));
    try put(tmp.dir, "actual.yaml", "packages: ['apps/*']");
    try tmp.dir.deleteFile(t.io, yaml_file);
    try tmp.dir.symLink(t.io, "actual.yaml", yaml_file, .{});
    try t.expectError(error.Filesystem, discover(t.allocator, t.io, tmp.dir, .{ .skip_symlinks = true }));
}

fn inventoryWithAllocator(allocator: Allocator, dir: Dir) !void {
    var result = try discover(allocator, t.io, dir, .{});
    defer result.deinit();
    try t.expectEqualStrings("core", result.get("packages/core").?.name);
}

test "allocation failures unwind the parser, glob walk and owned snapshot" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try put(tmp.dir, yaml_file, "packages: ['packages/*']");
    try put(tmp.dir, "packages/core/package.json", "{\"name\":\"core\"}");
    try t.checkAllAllocationFailures(t.allocator, inventoryWithAllocator, .{tmp.dir});
}

test "discovery propagates read failures after valid YAML and closes the file" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const input = "packages: ['.']";
    try put(tmp.dir, yaml_file, input);
    try put(tmp.dir, "package.json", "{\"name\":\"root\"}");

    const File = std.Io.File;
    const Fault = struct {
        cause: File.ReadPositionalError,
        failed: ?File.Handle = null,
        closed: bool = false,

        fn stat(_: ?*anyopaque, dir: Dir, path: Text, options: Dir.StatFileOptions) Dir.StatFileError!File.Stat {
            return dir.statFile(t.io, path, options);
        }

        fn open(_: ?*anyopaque, dir: Dir, path: Text, options: Dir.OpenFileOptions) File.OpenError!File {
            return dir.openFile(t.io, path, options);
        }

        fn read(ctx: ?*anyopaque, file: File, data: []const []u8, offset: u64) File.ReadPositionalError!usize {
            if (offset < input.len) return file.readPositional(t.io, data, offset);
            // Fail instead of reporting EOF after a complete, valid document.
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.failed = file.handle;
            return self.cause;
        }

        fn close(ctx: ?*anyopaque, files: []const File) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            for (files) |file| {
                file.close(t.io);
                if (self.failed == file.handle) self.closed = true;
            }
        }
    };

    var vtable = std.Io.failing.vtable.*;
    vtable.dirStatFile = Fault.stat;
    vtable.dirOpenFile = Fault.open;
    vtable.fileReadPositional = Fault.read;
    vtable.fileClose = Fault.close;
    for ([_]struct { cause: File.ReadPositionalError, expected: Error }{
        .{ .cause = error.Canceled, .expected = error.Canceled },
        .{ .cause = error.InputOutput, .expected = error.Filesystem },
    }) |case| {
        var fault: Fault = .{ .cause = case.cause };
        const io: std.Io = .{ .userdata = &fault, .vtable = &vtable };
        try t.expectError(case.expected, discover(t.allocator, io, tmp.dir, .{}));
        try t.expect(fault.closed);
    }

    var result = try discover(t.allocator, t.io, tmp.dir, .{});
    defer result.deinit();
    try t.expectEqualStrings("root", result.get(".").?.name);
}
