// package.json holds the plugin's version; millennium.toml must say the same.
// Runs before every build. With --check it only reports a mismatch.
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = dirname(dirname(fileURLToPath(import.meta.url)));

/** `toml` with the [plugin] version set to `version`. */
export function withVersion(toml, version) {
  const pattern = /^(\[plugin\][^[]*?^version\s*=\s*)"[^"]*"/ms;
  if (!pattern.test(toml)) throw new Error("millennium.toml has no [plugin] version");
  return toml.replace(pattern, `$1"${version}"`);
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const version = JSON.parse(readFileSync(join(root, "package.json"), "utf8")).version;
  const path = join(root, "millennium.toml");
  const current = readFileSync(path, "utf8");
  const next = withVersion(current, version);
  if (next !== current) {
    if (process.argv.includes("--check")) {
      console.error(`millennium.toml does not say version ${version}; run "pnpm run sync-version".`);
      process.exit(1);
    }
    writeFileSync(path, next);
    console.log(`millennium.toml -> ${version}`);
  }
}
