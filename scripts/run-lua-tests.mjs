// Runs the Lua backend tests. Millennium's backend is LuaJIT, and Neovim ships
// the same interpreter plus the file-system calls the test shim needs, so the
// tests run with `nvim -l` (Neovim 0.9 or later).
import { spawnSync } from "node:child_process";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = dirname(dirname(fileURLToPath(import.meta.url)));
const result = spawnSync("nvim", ["-l", join(root, "tests", "lua", "run.lua"), ...process.argv.slice(2)],
  { stdio: "inherit", cwd: root });
if (result.error) {
  console.error("Neovim (nvim) is needed to run the backend tests:", result.error.message);
  process.exit(1);
}
process.exit(result.status ?? 1);
