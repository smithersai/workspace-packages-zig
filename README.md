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

Start in the clone from the CLI example. Create a separate consumer next to it.
`zig fetch --save` needs both `build.zig` and `build.zig.zon`, which `zig init`
creates. If your project already has both files, skip initialization.

```sh
cd ..
mkdir inventory
cd inventory
zig init
```

For a published revision, pin the commit you reviewed in the sibling clone.
Commit the generated URL and hash together.

```sh
revision=$(git -C ../workspace-packages-zig rev-parse HEAD)
zig fetch --save=workspace_packages "https://github.com/smithersai/workspace-packages-zig/archive/$revision.tar.gz"
```

For an unpublished checkout, use the sibling source directly. Add this
entry inside `.dependencies` in `build.zig.zon` instead of fetching an archive.

```zig
.workspace_packages = .{ .path = "../workspace-packages-zig" },
```

In `build.zig`, insert these lines just after the statement that creates
`exe`.

```zig
const pkg = b.dependency("workspace_packages", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("workspace_packages", pkg.module("workspace_packages"));
```

Replace `src/main.zig` with this program. Pass an open, trusted directory to `discover`. The snapshot owns its member directories, names and parsed JSON manifests. Call `deinit` once when finished.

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

Build in `inventory` and run from the sample workspace. Expect exactly
`@sample/core` on standard error. Running the program from the consumer
directory instead makes it look for a workspace there.

```sh
zig build
binary="$PWD/zig-out/bin/inventory"
(cd ../workspace-packages-zig/test/fixture && "$binary")
```

## Input and limits

- Use a stable POSIX tree. The CLI trusts the parent path leading to the root. The walker rejects symlinks it encounters by default, even outside selected packages. For a trusted checkout with unrelated links, use `workspace-packages --skip-symlinks ROOT` or `.{ .skip_symlinks = true }`. This omits linked entries, so linked packages will be absent. YAML and manifest reads open each component below the root with symlink following disabled. A linked workspace YAML file fails in both modes.
- Supply a single `pnpm-workspace.yaml` document with one top-level `packages` list of nonempty strings. YAML merge keys are disabled. Discovery caps YAML at 2 MiB by default, nesting at 64 and alias expansion at 4,096 nodes. Smithers defaults to 1,024 patterns, 4,096 manifests and 2 MiB per manifest. Set `Options.max_yaml_bytes` or `Options.limits` to adjust byte and membership budgets.
- [tinyglobby-zig](https://github.com/smithersai/tinyglobby-zig) matches regular files using its supported POSIX glob subset. Discovery ignores dependency trees named `node_modules` or `bower_components`. The adapter targets the Smithers inventory contract. Smithers rejects traversal, malformed manifests, missing or invalid names, and duplicate package names. It does not implement pnpm installation or reproduce all JavaScript YAML and glob behavior.
- For `Filesystem`, check that the YAML file exists, the tree is readable and there are no unexpected links. For `InvalidWorkspace`, check the YAML syntax and list entries. For `DuplicateMember`, give each selected package a unique name.

### Require complete workspace membership

Pass `.strict_brace_limits = .{}` to `discover` when a partial expansion
would omit a package or an exclusion. The optional bounds apply to each
selector. For example, `packages: ['packages/{a,b}']` selects both member
manifests with `.strict_brace_limits = .{ .max_results = 2 }`. Reducing
the limit to one returns `error.LimitExceeded` without a snapshot.
Byte, depth and work limits return the same error. The CLI and callers
using the default `null` retain bounded expansion. The depth and work errors
now report `LimitExceeded` even with the default setting.

### Compare selected directories

[Smithers path validation](https://github.com/smithersai/smithers-zig/blob/a959e82161f04976e54b37ba25de0664daed12ca/src/repo_targets/model.zig#L80-L88)
rejects colons, even in a named class. Both `packages/[[:alpha:]]` and
its exclusion return `error.InvalidPath`. To select a directory named
by one ASCII letter, use `packages/[a-zA-Z]`. That includes `packages/a`
and excludes `packages/é`. Compare both the
manifest list and its exclusions on upgrade. Check hidden directories
separately when you use a wildcard inside a brace list. See the
[matcher compatibility notes](https://github.com/smithersai/picomatch-zig#compatibility-and-limits).

## Verify and upgrade

Run `zig build test` for the unit suite and CLI smoke test. Run `./test/check.sh` with Bash, Node 24, Git, curl, tar and OpenSSL for the full CI check. This compares all 88 ordered directory and name pairs with the [pinned JavaScript script](https://github.com/smithersai/smithers/blob/06e285b480ca83dd0942ffb7751d559010656e69/packages/repo-targets/scripts/workspace-packages.mjs) on the same Git-tracked manifests. The same check compares 18 synthetic selections and confirms both implementations reject 15 invalid YAML declarations. Reference dependencies are checksum-verified and removed with the temporary checkout.

When upgrading from [fd37f06](https://github.com/smithersai/workspace-packages-zig/commit/fd37f0607c9cdf5755e3fd4c18af35469573854f), check error handling for deeply nested selectors. Remove the new option before rolling back. To upgrade, update the pinned revision and hash together with `zig fetch --save=workspace_packages`, then rerun your inventory check. Restore the previous dependency pin to roll back. No workspace state needs migration. Remove `.zig-cache/`, `zig-pkg/` and `zig-out/` in this clone to clean local build output.

MIT license.
