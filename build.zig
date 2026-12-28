const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const lib = b.addModule("workspace_packages", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    inline for (.{ "smithers", "yaml", "tinyglobby" }) |name| {
        const package = b.dependency(name, .{ .target = target, .optimize = optimize });
        lib.addImport(name, package.module(name));
    }

    const executable = b.addExecutable(.{
        .name = "workspace-packages",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    executable.root_module.addImport("workspace_packages", lib);
    b.installArtifact(executable);
    const run = b.addRunArtifact(executable);
    run.addPassthruArgs();
    b.step("run", "List workspace members as JSON Lines").dependOn(&run.step);

    const check = b.step("test", "Run unit tests and check CLI output");
    check.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = lib })).step);
    const smoke = b.addRunArtifact(executable);
    smoke.addDirectoryArg(b.path("test/fixture"));
    smoke.expectStdOutEqual("{\"dir\":\"packages/core\",\"name\":\"@sample/core\"}\n");
    check.dependOn(&smoke.step);

    const empty = b.addWriteFiles().getDirectory();
    for ([_][]const u8{ "-h", "--help" }) |flag| {
        const help = b.addRunArtifact(executable);
        help.setCwd(empty);
        help.addArg(flag);
        help.expectStdOutMatch("usage: workspace-packages [--skip-symlinks] ROOT");
        help.expectStdErrEqual("");
        check.dependOn(&help.step);
    }
    const missing = b.addRunArtifact(executable);
    missing.setCwd(empty);
    missing.addArg("missing-root");
    missing.expectExitCode(1);
    missing.expectStdOutEqual("");
    missing.expectStdErrEqual("workspace-packages: cannot open 'missing-root': directory does not exist\n");
    check.dependOn(&missing.step);
}
