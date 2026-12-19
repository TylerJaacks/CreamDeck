import assert from "node:assert/strict";
import test from "node:test";
import fs from "node:fs";
import { withVersion } from "../../scripts/sync-version.mjs";

test("the plugin version is replaced and nothing else", () => {
  const toml = '[plugin]\nid = "x"\nversion = "1.0.0"\n\n[other]\nversion = "5"\n';
  assert.equal(withVersion(toml, "2.3.4"), '[plugin]\nid = "x"\nversion = "2.3.4"\n\n[other]\nversion = "5"\n');
  assert.throws(() => withVersion('[other]\nversion = "5"\n', "1.0.0"));
});

test("millennium.toml and package.json agree", () => {
  const version = JSON.parse(fs.readFileSync(new URL("../../package.json", import.meta.url), "utf8")).version;
  const toml = fs.readFileSync(new URL("../../millennium.toml", import.meta.url), "utf8");
  assert.equal(withVersion(toml, version), toml);
});
