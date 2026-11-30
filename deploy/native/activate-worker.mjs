import { execFileSync, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { copyFileSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, rmdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { setTimeout as wait } from "node:timers/promises";

const instances = [["reader-a", 8091], ["reader-b", 8093], ["publisher", 8095]];
const home = "/opt/stuff-native";
const lock = "/run/stuff-native/deploy.lock";
const stage = process.cwd();
const stopping = new AbortController();
let interrupted;
const signals = new Map(["SIGHUP", "SIGINT", "SIGTERM"].map(signal => [signal, () => {
  if (interrupted !== undefined) return;
  interrupted = signal;
  stopping.abort(new Error(`Interrupted by ${signal}`));
}]));
for (const [signal, handler] of signals) process.on(signal, handler);
const digestOf = bytes => createHash("sha256").update(bytes).digest("hex");

function verifyArtifact(directory, commit, digest) {
  const bytes = readFileSync(join(directory, "native/artifact.json"));
  if (digestOf(bytes) !== digest) throw new Error("Native artifact digest differs");
  const manifest = JSON.parse(bytes);
  if (manifest.schemaVersion !== 1 || manifest.sourceCommit !== commit || manifest.sourceDirty || !Array.isArray(manifest.files))
    throw new Error("Native artifact provenance differs");
  for (const file of manifest.files) {
    if (!file.path.split("/").every(part => /^[A-Za-z0-9_.-]+$/u.test(part) && part !== "." && part !== ".."))
      throw new Error("Invalid artifact path");
    const path = join(directory, file.path);
    if (!lstatSync(path).isFile() || digestOf(readFileSync(path)) !== file.sha256) throw new Error(`Artifact differs: ${file.path}`);
  }
  if (!manifest.files.some(file => file.path === "native/main.mjs")) throw new Error("Native worker entrypoint is missing");
  return manifest;
}

function installArtifact(manifest, release, commit, digest) {
  const target = join(home, "releases", release);
  try { verifyArtifact(target, commit, digest); return; }
  catch (error) { if (error.code !== "ENOENT") throw error; }
  const scratch = mkdtempSync(join(home, "releases", ".deploy."));
  try {
    for (const file of [...manifest.files, { path: "native/artifact.json" }]) {
      const to = join(scratch, file.path);
      mkdirSync(dirname(to), { recursive: true });
      copyFileSync(join(stage, file.path), to);
    }
    verifyArtifact(scratch, commit, digest);
    execFileSync("chmod", ["0755", scratch]);
    renameSync(scratch, target);
  } finally { rmSync(scratch, { recursive: true, force: true }); }
}

function loadInstance(name, port, commit, release) {
  const file = `/etc/conf.d/stuff-native.${name}`;
  const before = readFileSync(file, "utf8");
  const fields = {
    stuff_release: release,
    stuff_source_commit: commit
  };
  let after = before;
  for (const [key, value] of Object.entries(fields)) {
    const expression = new RegExp(`^${key}=([a-f0-9]+)$`, "gmu");
    if ([...after.matchAll(expression)].length !== 1) throw new Error(`Unexpected ${key} in ${file}`);
    after = after.replace(expression, `${key}=${value}`);
  }
  const previousRelease = /^stuff_release=([a-f0-9]{12})$/mu.exec(before)?.[1];
  if (!previousRelease) throw new Error(`Missing previous release in ${file}`);
  const info = lstatSync(file);
  if (!info.isFile() || info.uid !== 0 || info.gid !== 0) throw new Error(`Unexpected owner for ${file}`);
  return { name, port, file, before, after, mode: info.mode & 0o777, previousRelease };
}

function selectRelease(instance, contents) {
  const temporary = `${instance.file}.new.${process.pid}`;
  writeFileSync(temporary, contents, { mode: instance.mode, flag: "wx" });
  try { renameSync(temporary, instance.file); }
  finally { rmSync(temporary, { force: true }); }
}

async function ready(instance, release, signal) {
  const origin = `http://127.0.0.1:${instance.port}`;
  const deadline = performance.now() + 20_000;
  while (performance.now() < deadline) {
    signal?.throwIfAborted();
    try {
      const deadlineSignal = AbortSignal.timeout(2000);
      const request = { signal: signal === undefined ? deadlineSignal : AbortSignal.any([signal, deadlineSignal]) };
      const response = await fetch(`${origin}/identity`, request);
      const identity = await response.json();
      if (response.ok && identity.release === `native-${release}` &&
          (await fetch(`${origin}/ready`, request)).ok) return;
    } catch { signal?.throwIfAborted(); }
    await wait(250, undefined, { signal });
  }
  throw new Error(`${instance.name} did not become ready on ${release}`);
}

async function checkReady(port) {
  try { return (await fetch(`http://127.0.0.1:${port}/ready`, { signal: AbortSignal.timeout(2000) })).ok; }
  catch { return false; }
}

function run(command, args) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, { stdio: "inherit" });
    child.once("error", reject);
    child.once("exit", (code, signal) => {
      if (code === 0) resolve();
      else reject(new Error(`${command} failed with ${signal ?? code}`));
    });
  });
}

async function restart(instance, release, restoring = false) {
  if (instance.name === "publisher") {
    await run("/sbin/rc-service", ["stuff-native.publisher", "restart"]);
  } else if (restoring && !(await checkReady(instance.port))) {
    const other = instance.port === 8091 ? 8093 : 8091;
    if (!await checkReady(other)) throw new Error("Neither reader is ready; restore the previous service configuration first");
    await run("/sbin/rc-service", [`stuff-native.${instance.name}`, "restart"]);
  } else {
    await run("/bin/sh", [join(stage, "rollout-reader.sh"), instance.name.at(-1)]);
  }
  await ready(instance, release, restoring ? undefined : stopping.signal);
}

async function main() {
  const [commit, digest, check, ...extra] = process.argv.slice(2);
  if (!/^[a-f0-9]{40}$/u.test(commit) || !/^[a-f0-9]{64}$/u.test(digest) || extra.length || (check !== undefined && check !== "--check"))
    throw new Error("Invalid worker deployment arguments");
  const release = digest.slice(0, 12);
  const manifest = verifyArtifact(stage, commit, digest);
  const checkOnly = check === "--check";
  let ownsLock = false;
  const selected = [];
  try {
    if (!checkOnly) {
      try { mkdirSync(lock); ownsLock = true; }
      catch (error) {
        if (error.code === "EEXIST") throw new Error("A native registry deployment already holds the guest lock", { cause: error });
        throw error;
      }
    }
    const available = instances.map(([name, port]) => loadInstance(name, port, commit, release));
    for (const instance of available) await ready(instance, instance.previousRelease, stopping.signal);
    if (checkOnly) {
      console.log(`verified native release ${release} and all three active instances`);
      return;
    }
    installArtifact(manifest, release, commit, digest);
    const backups = join(stage, "previous-config");
    mkdirSync(backups, { mode: 0o700 });
    for (const instance of available) {
      writeFileSync(join(backups, instance.name), instance.before, { mode: 0o600, flag: "wx" });
    }
    for (const instance of available) {
      stopping.signal.throwIfAborted();
      if (instance.before === instance.after) continue;
      selectRelease(instance, instance.after);
      selected.push(instance);
      await restart(instance, release);
    }
    stopping.signal.throwIfAborted();
    console.log(`deployed native release ${release}`);
  } catch (error) {
    const rollback = [];
    for (const instance of selected.reverse()) {
      try {
        selectRelease(instance, instance.before);
        await restart(instance, instance.previousRelease, true);
      } catch (failure) { rollback.push(`${instance.name}: ${failure.message}`); }
    }
    if (rollback.length) throw new Error(`${error.message}\nRollback failed: ${rollback.join("; ")}`);
    throw error;
  } finally {
    if (ownsLock) {
      try { rmdirSync(lock); }
      catch (error) { console.error("Could not release guest deployment lock:", error.message); process.exitCode = 1; }
    }
  }
}

try { await main(); }
catch (error) { console.error(error.message); process.exitCode = 1; }
finally {
  for (const [signal, handler] of signals) process.off(signal, handler);
  if (interrupted !== undefined) process.kill(process.pid, interrupted);
}
