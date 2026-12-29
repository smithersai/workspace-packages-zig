const std = @import("std");
const workspace = @import("workspace_packages");

const usage = "usage: workspace-packages [--skip-symlinks] ROOT\n";

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 2 and (std.mem.eql(u8, args[1], "-h") or std.mem.eql(u8, args[1], "--help"))) {
        try std.Io.File.stdout().writeStreamingAll(init.io, usage ++
            "List packages from ROOT/pnpm-workspace.yaml as JSON Lines.\n" ++
            "  --skip-symlinks    Omit linked entries when scanning a trusted workspace.\n");
        return 0;
    }
    const skip = args.len > 1 and std.mem.eql(u8, args[1], "--skip-symlinks");
    if (args.len != @as(usize, if (skip) 3 else 2)) {
        std.debug.print(usage, .{});
        return 2;
    }

    const path = args[args.len - 1];
    const root = std.Io.Dir.cwd().openDir(init.io, path, .{ .follow_symlinks = false }) catch |err| {
        const reason = switch (err) {
            error.FileNotFound => "directory does not exist",
            error.NotDir => "expected a directory",
            error.AccessDenied, error.PermissionDenied => "permission denied",
            error.SymLinkLoop => "use a directory path without symlinks",
            else => @errorName(err),
        };
        std.debug.print("workspace-packages: cannot open '{s}': {s}\n", .{ path, reason });
        return 1;
    };
    defer root.close(init.io);
    var snapshot = workspace.discover(init.gpa, init.io, root, .{ .skip_symlinks = skip }) catch |err| {
        std.debug.print("workspace-packages: {s}\n", .{@errorName(err)});
        if (err == error.Filesystem) {
            std.debug.print("Check that pnpm-workspace.yaml exists and the tree is readable. Check for symlinks.\n", .{});
            if (!skip) std.debug.print("For a trusted tree, --skip-symlinks omits linked entries.\n", .{});
        }
        return 1;
    };
    defer snapshot.deinit();

    var buffer: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    for (snapshot.members) |member| {
        const dir = if (member.directory.len == 0) "." else member.directory;
        try std.json.Stringify.value(.{ .dir = dir, .name = member.name }, .{}, &out.interface);
        try out.interface.writeByte('\n');
    }
    try out.interface.flush();
    return 0;
}
