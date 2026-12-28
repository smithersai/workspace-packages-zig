# workspace-packages-zig

Read an existing pnpm workspace and list each package's relative directory and npm name. This opt-in Zig adapter calls [Smithers WorkspaceSources.discover](https://github.com/smithersai/smithers-zig/blob/a959e82161f04976e54b37ba25de0664daed12ca/src/repo_targets/workspace.zig) with a filesystem implementation of its `Files` callbacks. It makes no changes to Smithers or to the workspace.

## Try the CLI

Use Zig 0.17.1 on Linux x86-64 with libc and ICU development files (`libicu-dev` on Ubuntu). The first build needs network access to fetch pinned Zig dependencies. The executable needs read and directory traversal permissions. It does not invoke Node, install dependencies or run package scripts.

```sh
git clone https://github.com/smithersai/workspace-packages-zig.git
cd workspace-packages-zig
zig build run -- test/fixture
```

Expected output is one JSON object per line, sorted by directory.

```json
{"dir":"packages/core","name":"@sample/core"}
```

Run `zig build` to install `zig-out/bin/workspace-packages` and pass a workspace root as the only argument. A declared root package prints as `.`. An empty match set prints nothing. Invalid input exits nonzero before listing any members.

A [full Smithers checkout](https://github.com/smithersai/smithers/tree/fbfae46bc048582d3caa3fc1a64fe136d746cb3b) contains three linked design assets. The default scan stops with `Filesystem` and empty standard output. To omit those assets on a trusted checkout, run the following command. It lists 88 members at that revision.

```sh
zig-out/bin/workspace-packages --skip-symlinks ../smithers
```

## Use the Zig module

In a separate project's directory, add a pinned dependency using a reviewed commit from the clone above.

```sh
revision=$(git -C ../workspace-packages-zig rev-parse HEAD)
zig fetch --save=workspace_packages "https://github.com/smithersai/workspace-packages-zig/archive/$revision.tar.gz"
```

In `build.zig`, attach the dependency to your executable.

```zig
const pkg = b.dependency("workspace_packages", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("workspace_packages", pkg.module("workspace_packages"));
```

Pass an open, trusted directory to `discover`. The snapshot owns its member directories, names and parsed JSON manifests. Call `deinit` once when finished.

```zig
const std = @import("std");
const workspace = @import("workspace_packages");

pub fn main(init: std.process.Init) !void {
    var snapshot = try workspace.discover(init.gpa, init.io, .cwd(), .{});
    defer snapshot.deinit();
    for (snapshot.members) |member| {
        std.debug.print("{s}\n", .{member.name});
    }
}
```

## Input and limits

- Use a stable POSIX tree. The CLI trusts the parent path leading to the root. The walker rejects symlinks it encounters by default, even outside selected packages. For a trusted checkout with unrelated links, use `workspace-packages --skip-symlinks ROOT` or `.{ .skip_symlinks = true }`. This omits linked entries, so linked packages will be absent. YAML and manifest reads open each component below the root with symlink following disabled. A linked workspace YAML file fails in both modes.
- Supply a single `pnpm-workspace.yaml` document with one top-level `packages` list of nonempty strings. YAML merge keys are disabled. Discovery caps YAML at 2 MiB by default, nesting at 64 and alias expansion at 4,096 nodes. Smithers defaults to 1,024 patterns, 4,096 manifests and 2 MiB per manifest. Set `Options.max_yaml_bytes` or `Options.limits` to adjust byte and membership budgets.
- [tinyglobby-zig](https://github.com/smithersai/tinyglobby-zig) matches regular files using its supported POSIX glob subset. Discovery ignores dependency trees named `node_modules` or `bower_components`. The adapter targets the Smithers inventory contract. Smithers rejects traversal, malformed manifests, missing or invalid names, and duplicate package names. It does not implement pnpm installation or reproduce all JavaScript YAML and glob behavior.
- For `Filesystem`, check that the YAML file exists, the tree is readable and there are no unexpected links. For `InvalidWorkspace`, check the YAML syntax and list entries. For `DuplicateMember`, give each selected package a unique name.

## Verify and upgrade

Run `zig build test` for the unit suite and CLI smoke test. Run `./test/check.sh` with Bash, Node 24, Git, curl, tar and OpenSSL for the full CI check. This compares all 88 ordered directory and name pairs with the [pinned JavaScript script](https://github.com/smithersai/smithers/blob/06e285b480ca83dd0942ffb7751d559010656e69/packages/repo-targets/scripts/workspace-packages.mjs) on the same Git-tracked manifests. The same check compares 18 synthetic selections and confirms both implementations reject 15 invalid YAML declarations. Reference dependencies are checksum-verified and removed with the temporary checkout.

This is the initial version. To upgrade, update the pinned revision and hash together with `zig fetch --save=workspace_packages`, then rerun your inventory check. Restore the previous dependency pin to roll back. No workspace state needs migration. Remove `.zig-cache/`, `zig-pkg/` and `zig-out/` in this clone to clean local build output.

MIT license.
