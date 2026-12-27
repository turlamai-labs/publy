import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const get = (p) => fs.readFileSync(path.join(root, p), "utf8");
const cli = JSON.parse(get("packages/cli/package.json"));
assert.equal(cli.private, true, "CLI must not be published to npm Registry");
assert.ok(!fs.existsSync(path.join(root, "scripts/release.mjs")), "remove legacy npm publishing script");
assert.ok(fs.existsSync(path.join(root, "docs/distribution.md")), "document no-registry distribution");
console.log("PASS — npm Registry publishing retired; distribution docs present");
