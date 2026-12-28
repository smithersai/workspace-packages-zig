import assert from "node:assert/strict"
import { execFileSync, spawnSync } from "node:child_process"
import { mkdirSync, symlinkSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { pathToFileURL } from "node:url"

const [repo, cli, scratch] = process.argv.slice(2)
const script = join(repo, "packages/repo-targets/scripts/workspace-packages.mjs")
const { workspacePackages } = await import(pathToFileURL(script))

function compare(root, count) {
  const expected = workspacePackages(root).map(({ dir, name }) => ({ dir, name }))
  if (count !== undefined) assert.equal(expected.length, count)
  const lines = execFileSync(cli, [root], { encoding: "utf8" }).trimEnd()
  const actual = lines === "" ? [] : lines.split("\n").map(line => JSON.parse(line))
  assert.deepEqual(actual, expected)
}

compare(repo, 88)
compare(join(import.meta.dirname, "fixture"), 1)
console.log("Matched 88 ordered Smithers workspace members and the starter fixture")

for (const [index, dir] of [
  ".", "packages/one", "packages/two", "packages/two/demo", "packages/test/unit",
  "packages/two-extra", "!apps/member", "!!apps/member", "packages/it's",
  "packages/one/node_modules/dep", "packages/one/bower_components/dep",
].entries()) {
  mkdirSync(join(scratch, dir), { recursive: true })
  writeFileSync(join(scratch, dir, "package.json"), JSON.stringify({ name: `member-${index}` }))
}

const cases = [
  ["."], ["packages/**", "!packages/two"], ["!packages/two", "packages/**"],
  ["packages/**", "!packages/two/**"], ["packages/**", "!packages/two/*"],
  ["packages/**", "!**/test/**"], ["!packages/two", "packages/*", "packages/two"],
  ["!packages/two"], ["!(outside)/*"], ["packages/*", "!!packages/two"],
  ["{packages,!apps,!!apps}/**", "!!apps/member"],
  ["{packages,!apps,!!apps}/**", "!!!apps/member"],
  ["{packages,!apps,!!apps}/**", "!\\!apps/member"],
  ["packages/*", "!packages/{one,two}"], ["packages/*/", "!packages/two/"],
  ["./packages/**", "packages/two/demo", "!./packages/two"],
  ["\\!apps/*"], ["packages/it's"],
]
const yaml = join(scratch, "pnpm-workspace.yaml")
for (const patterns of cases) {
  writeFileSync(yaml, `packages: ${JSON.stringify(patterns)}\n`)
  compare(scratch)
}
console.log(`Matched ${cases.length} synthetic workspace selections`)

const malformed = [
  "", "null", "[]", "packages: null", "packages: {}", "packages: a", "packages: []",
  "packages: ['']", "packages: [a, null]", "packages: [true]", "packages: [1]",
  "packages: [{}]", "packages: [[]]", "packages: [a", "packages: [a]\npackages: [b]",
]
for (const input of malformed) {
  writeFileSync(yaml, input)
  assert.throws(() => workspacePackages(scratch))
  const result = spawnSync(cli, [scratch], { encoding: "utf8" })
  assert.equal(result.status, 1, input)
  assert.equal(result.stdout, "")
  assert.match(result.stderr, /InvalidWorkspace/)
}
console.log(`Rejected ${malformed.length} malformed workspace declarations`)

writeFileSync(yaml, "packages: ['packages/one']\n")
symlinkSync("packages/one", join(scratch, "link"))
const strict = spawnSync(cli, [scratch], { encoding: "utf8" })
assert.equal(strict.status, 1)
assert.equal(strict.stdout, "")
assert.match(strict.stderr, /Filesystem/)
assert.match(strict.stderr, /readable/)
assert.match(strict.stderr, /--skip-symlinks/)
const skipped = execFileSync(cli, ["--skip-symlinks", scratch], { encoding: "utf8" })
assert.deepEqual(JSON.parse(skipped), { dir: "packages/one", name: "member-1" })
console.log("Verified strict and opt-in symlink behavior")
