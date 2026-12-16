import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";

const worker = resolve(import.meta.dirname, "..");

function invoke(script, args) {
  execFileSync("xsh", [resolve(worker, "scripts", script), ...args], { cwd: worker, stdio: "pipe" });
}

export function generate(destination, release) {
  invoke("orange.xsh", [resolve(destination), release]);
  return JSON.parse(readFileSync(destination, "utf8"));
}

export function stage(destination, release) {
  invoke("stage-orange.xsh", [resolve(destination), release]);
}
