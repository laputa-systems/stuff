import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";

const worker = resolve(import.meta.dirname, "..");

/** Run an XSH script on the release pinned in fleet/xsh-runtime.toml, whatever is on PATH. */
export function runXsh(script, args, options = {}) {
  return execFileSync("sh", [resolve(worker, "../../fleet/xsh"), script, ...args], { cwd: worker, stdio: "pipe", ...options });
}

export function generate(destination, release) {
  runXsh(resolve(worker, "scripts/orange.xsh"), [resolve(destination), release]);
  return JSON.parse(readFileSync(destination, "utf8"));
}

export function stage(destination, release) {
  runXsh(resolve(worker, "scripts/stage-orange.xsh"), [resolve(destination), release]);
}
