const std = @import("std");
const workspace = @import("workspace_packages");

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const skip = args.len > 1 and std.mem.eql(u8, args[1], "--skip-symlinks");
    if (args.len != @as(usize, if (skip) 3 else 2)) {
        std.debug.print("usage: workspace-packages [--skip-symlinks] ROOT\n", .{});
        return 2;
    }

    const root = try std.Io.Dir.cwd().openDir(init.io, args[args.len - 1], .{ .follow_symlinks = false });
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
    var out = std.Io.File.stdout().writer(init.io, &buffer);
    for (snapshot.members) |member| {
        const dir = if (member.directory.len == 0) "." else member.directory;
        try std.json.Stringify.value(.{ .dir = dir, .name = member.name }, .{}, &out.interface);
        try out.interface.writeByte('\n');
    }
    try out.interface.flush();
    return 0;
}
