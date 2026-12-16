import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { appendFileSync, copyFileSync, cpSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, symlinkSync, watch as watchDirectory, writeFileSync } from "node:fs";
import { join, relative, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import test from "node:test";

const root = resolve(import.meta.dirname, "../../..");
const scratch = join(root, ".work/tmp");
mkdirSync(scratch, { recursive: true });

const defaultBuildScript = `#!/usr/bin/env xsh
##! Build a fixture bundle.
let worker_directory = path.absolute(Path(args[0]))?
let bundle = fp"{worker_directory}/bundle"
bundle.mkdir()?
fp"{bundle}/entry.js".write("export default {};\\n")?
`;

const slowBuildScript = `#!/usr/bin/env xsh
##! Record a slow builder pid and wait for cancellation.
let worker_directory = path.absolute(Path(args[0]))?
let started = Path(env.get("TEST_BUILD_STARTED")?)
fp"{started}/{process.current_pid()?}".write("started\\n")
time.sleep(15s)?
let bundle = fp"{worker_directory}/bundle"
bundle.mkdir()?
fp"{bundle}/entry.js".write("export default {};\\n")?
`;

const fakeOrange = `import http from "node:http";
const argv = process.argv.slice(2);
const option = name => { const index = argv.indexOf(name); return index < 0 ? undefined : argv[index + 1]; };
const server = http.createServer((req, res) => {
  if (req.url === "/__stuff_dev_seed") { req.resume(); res.writeHead(204); res.end(); return; }
  res.writeHead(200, { "content-type": "text/html" });
  res.end("<html>stuff dev</html>");
});
server.listen(Number(option("--port")), "127.0.0.1");
const stop = () => { server.close(() => process.exit(0)); setTimeout(() => process.exit(0), 200).unref(); };
process.on("SIGTERM", stop);
process.on("SIGINT", stop);
`;

function lightweightFixture(t, buildScript = defaultBuildScript) {
  const repository = resolve(import.meta.dirname, "../../..");
  const scratchRoot = join(repository, ".work/tmp");
  mkdirSync(scratchRoot, { recursive: true });
  const fixture = mkdtempSync(join(scratchRoot, "dev-fixture-"));
  t.after(() => rmSync(fixture, { recursive: true, force: true }));
  const worker = join(fixture, "crates/stuff-worker");
  const scripts = join(worker, "scripts");
  mkdirSync(scripts, { recursive: true });
  for (const name of ["dev.xsh", "dev_support.xsh", "fixtures_seed.xsh", "orange_config.xsh", "ordered_json.xsh", "stage_orange_runtime.xsh"]) {
    copyFileSync(join(repository, "crates/stuff-worker/scripts", name), join(scripts, name));
  }
  writeFileSync(join(scripts, "build.xsh"), buildScript, { mode: 0o755 });
  copyFileSync(join(repository, "crates/stuff-worker/orange.jsonc"), join(worker, "orange.jsonc"));
  writeFileSync(join(worker, "entry.ts"), "export default {};\n");
  writeFileSync(join(worker, "tsconfig.json"), "{}\n");
  mkdirSync(join(fixture, "crates/othercrate/src"), { recursive: true });
  mkdirSync(join(fixture, "crates/othercrate/assets"), { recursive: true });
  writeFileSync(join(fixture, "crates/othercrate/src/main.rs"), "fn main() {}\n");
  writeFileSync(join(fixture, "crates/othercrate/Cargo.toml"), "[package]\nname = \"othercrate\"\n");
  writeFileSync(join(fixture, "Cargo.toml"), "[workspace]\n");
  writeFileSync(join(fixture, "Cargo.lock"), "# lock\n");
  cpSync(join(repository, "tests/fixtures/oci"), join(fixture, "tests/fixtures/oci"), { recursive: true });
  const bin = join(worker, "orange/node_modules/open-orange/dist/bin.js");
  mkdirSync(join(worker, "orange/node_modules/open-orange/dist"), { recursive: true });
  writeFileSync(bin, fakeOrange);
  const scratch = join(fixture, ".work/tmp");
  mkdirSync(scratch, { recursive: true });
  return { fixture, worker, scratch };
}

async function startLightweightDev(t, fixture, worker, extraEnv = {}) {
  const child = spawn("xsh", [join(worker, "scripts/dev.xsh")], {
    cwd: worker,
    env: { ...process.env, PORT: "0", HOST: "127.0.0.1", TMPDIR: fixture, ...extraEnv },
    stdio: ["ignore", "pipe", "pipe"],
  });
  let stdout = "";
  let stderr = "";
  child.stdout.on("data", chunk => { stdout += chunk; });
  child.stderr.on("data", chunk => { stderr += chunk; });
  const closed = new Promise(ok => child.once("close", (code, signal) => ok({ code, signal })));
  t.after(async () => {
    if (child.exitCode === null && child.signalCode === null) {
      child.kill("SIGKILL");
      await closed;
    }
  });
  const state = {
    child,
    get stdout() { return stdout; },
    get stderr() { return stderr; },
    async waitFor(predicate, timeout = 15000) {
      const deadline = Date.now() + timeout;
      while (Date.now() < deadline) {
        if (predicate()) return true;
        if (child.exitCode !== null || child.signalCode !== null) return predicate();
        await delay(25);
      }
      return false;
    },
    async stop(signal = "SIGINT", timeout = 12000) {
      if (child.exitCode === null && child.signalCode === null) child.kill(signal);
      let timer;
      const expired = new Promise(ok => {
        timer = setTimeout(() => ok({ timeout: true }), timeout);
        timer.unref();
      });
      try {
        return await Promise.race([closed, expired]);
      } finally {
        clearTimeout(timer);
      }
    },
  };
  return state;
}

function watchScratch(scratch, onRoot) {
  const seen = new Set(readdirSync(scratch));
  const scan = () => {
    for (const entry of readdirSync(scratch, { withFileTypes: true })) {
      if (entry.isDirectory() && !seen.has(entry.name)) {
        seen.add(entry.name);
        onRoot(join(scratch, entry.name));
      }
    }
  };
  const watcher = watchDirectory(scratch, scan);
  const timer = setInterval(scan, 1);
  scan();
  return () => { watcher.close(); clearInterval(timer); };
}

test("normal dev serves local data, rebuilds Rust, retains the last good build and shuts down", { timeout: 240000 }, async t => {
  const fixture = mkdtempSync(join(scratch, "dev-proof-"));
  cpSync(join(root, "crates"), join(fixture, "crates"), { recursive: true, filter: path => !relative(join(root, "crates"), path).split("/").some(name => ["node_modules", "target", ".work", ".cloudflare", ".git"].includes(name)) });
  for (const name of ["Cargo.toml", "Cargo.lock", "rust-toolchain.toml"]) cpSync(join(root, name), join(fixture, name));
  cpSync(join(root, "tests/fixtures"), join(fixture, "tests/fixtures"), { recursive: true });
  const worker = join(fixture, "crates/stuff-worker");
  symlinkSync(join(root, "crates/stuff-worker/node_modules"), join(worker, "node_modules"), "dir");
  symlinkSync(join(root, "crates/stuff-worker/orange/node_modules"), join(worker, "orange/node_modules"), "dir");
  const child = spawn("pnpm", ["run", "dev"], { cwd: worker, detached: true, stdio: ["ignore", "pipe", "pipe"], env: { ...process.env, PORT: "0", HOST: "127.0.0.1", TMPDIR: scratch, CARGO_TARGET_DIR: join(fixture, "target"), RUSTC_WRAPPER: "kache", APPLICATION_EVENTS_ENDPOINT: "http://production.invalid", RIVET_ENDPOINT: "http://production.invalid", R2_S3_ENDPOINT: "https://production.invalid", R2_S3_ACCESS_KEY_ID: "must-not-leak", R2_S3_SECRET_ACCESS_KEY: "must-not-leak" } });
  let logs = "";
  child.stdout.on("data", chunk => { logs = (logs + chunk).slice(-65536); });
  child.stderr.on("data", chunk => { logs = (logs + chunk).slice(-65536); });
  const closed = new Promise(ok => child.once("close", ok));
  t.after(async () => {
    if (child.exitCode === null && child.signalCode === null) {
      process.kill(-child.pid, "SIGTERM");
      const timer = setTimeout(() => { try { process.kill(-child.pid, "SIGKILL"); } catch { } }, 10000);
      await closed;
      clearTimeout(timer);
    }
  });
  async function until(predicate) {
    const deadline = Date.now() + 180000;
    while (Date.now() < deadline) {
      if (await predicate()) return;
      if (child.exitCode !== null || child.signalCode !== null) throw new Error(`dev exited: ${logs}`);
      await delay(100);
    }
    throw new Error(`development proof timed out: ${logs}`);
  }
  await until(() => logs.includes("[stuff dev] ready "));
  const origin = /\[stuff dev\] ready (http:\/\/127\.0\.0\.1:\d+)/.exec(logs)[1];
  const page = await fetch(origin);
  assert.equal(page.status, 200);
  const html = await page.text();
  assert.match(html, /crate/);
  assert.match(html, /\/cargo/);
  const ping = await fetch(origin + "/v2/");
  assert.equal(ping.status, 200);
  assert.equal(ping.headers.get("docker-distribution-api-version"), "registry/2.0");
  const source = join(fixture, "crates/stuff-oci/src/response.rs");
  const original = readFileSync(source, "utf8");
  writeFileSync(source, original.replace('"registry/2.0"', '"registry/2.0-dev-proof"'));
  await until(async () => {
    try { return (await fetch(origin + "/v2/")).headers.get("docker-distribution-api-version") === "registry/2.0-dev-proof"; } catch { return false; }
  });
  writeFileSync(source, original + "\nthis is deliberately invalid Rust\n");
  await until(() => logs.includes("build failed; the last successful build is still serving"));
  const retained = await fetch(origin + "/v2/");
  assert.equal(retained.status, 200);
  assert.equal(retained.headers.get("docker-distribution-api-version"), "registry/2.0-dev-proof");
  writeFileSync(source, original);
  await until(async () => {
    try { return (await fetch(origin + "/v2/")).headers.get("docker-distribution-api-version") === "registry/2.0"; } catch { return false; }
  });
  process.kill(-child.pid, "SIGTERM");
  await closed;
  assert.equal(child.signalCode, "SIGTERM");
  await assert.rejects(fetch(origin, { signal: AbortSignal.timeout(2000) }));
});

test("watch loss reopens targets and resumes rebuilding after the tree returns", { timeout: 60000 }, async t => {
  const { fixture, worker } = lightweightFixture(t);
  const dev = await startLightweightDev(t, fixture, worker);
  assert.ok(await dev.waitFor(() => dev.stdout.includes("[stuff dev] ready ")), `no initial ready: ${dev.stderr}\n${dev.stdout}`);
  const readyCount = () => (dev.stdout.match(/\[stuff dev\] ready /g) || []).length;
  const beforeBreak = readyCount();
  const source = join(fixture, "crates/othercrate/src");
  const moved = join(fixture, "crates/othercrate/src-moved");
  renameSync(source, moved);
  assert.ok(await dev.waitFor(() => dev.stderr.includes("[stuff dev] watcher failed:"), 10000), `watch failure not reported: ${dev.stderr}`);
  assert.ok(await dev.waitFor(() => readyCount() > beforeBreak, 15000), `rebuild after watch gap did not happen: ${dev.stderr}`);
  renameSync(moved, source);
  const beforeEdit = readyCount();
  appendFileSync(join(worker, "entry.ts"), "\n// watched edit\n");
  const settled = await dev.waitFor(() => readyCount() > beforeEdit || dev.child.exitCode !== null || dev.child.signalCode !== null, 15000);
  assert.ok(settled, `later edit was neither rebuilt nor failed: ${dev.stderr}`);
  if (dev.child.exitCode === null && dev.child.signalCode === null) {
    assert.ok(readyCount() > beforeEdit, `later edit did not rebuild: ${dev.stdout}`);
  } else {
    assert.notEqual(dev.child.exitCode, 0, `dev exited ${dev.child.exitCode}: ${dev.stderr}`);
  }
  assert.deepEqual(await dev.stop(), { code: 0, signal: null });
});

test("builder bookkeeping failure cancels the slow builder and reaps it", { timeout: 60000 }, async t => {
  const { fixture, worker, scratch } = lightweightFixture(t, slowBuildScript);
  const started = join(fixture, "build-started");
  mkdirSync(started);
  const stopScan = watchScratch(scratch, root => {
    mkdirSync(join(root, "builder.pid"));
  });
  t.after(stopScan);
  const dev = await startLightweightDev(t, fixture, worker, { TEST_BUILD_STARTED: started });
  assert.ok(await dev.waitFor(() => dev.stderr.includes("[stuff dev] "), 15000), `bookkeeping failure not reported: ${dev.stderr}\n${dev.stdout}`);
  await delay(200);
  assert.deepEqual(execFileSync("ps", ["-eo", "pid,args"], { encoding: "utf8" }).split("\n").filter(line => line.includes(join(worker, "scripts", "build.xsh"))), []);
  const failureLines = () => dev.stderr.split("\n").filter(line => line.includes("[stuff dev]") && line.includes("builder.pid")).length;
  const beforeFailures = failureLines();
  appendFileSync(join(worker, "entry.ts"), "\n// next build\n");
  assert.ok(await dev.waitFor(() => failureLines() > beforeFailures, 10000), `later edit did not attempt another build: ${dev.stderr}`);
  assert.deepEqual(execFileSync("ps", ["-eo", "pid,args"], { encoding: "utf8" }).split("\n").filter(line => line.includes(join(worker, "scripts", "build.xsh"))), []);
  assert.deepEqual(await dev.stop("SIGINT"), { code: 0, signal: null });
  await delay(100);
  assert.deepEqual(execFileSync("ps", ["-eo", "pid,args"], { encoding: "utf8" }).split("\n").filter(line => line.includes(join(worker, "scripts", "build.xsh"))), []);
  for (const name of readdirSync(started)) {
    assert.throws(() => process.kill(Number(name), 0), /ESRCH/);
  }
});

test("shutdown hook refuses to signal a PID whose identity it cannot confirm", { timeout: 60000 }, async t => {
  const { fixture, worker, scratch } = lightweightFixture(t);
  const roots = [];
  const stopScan = watchScratch(scratch, root => roots.push(root));
  t.after(stopScan);
  const dev = await startLightweightDev(t, fixture, worker);
  assert.ok(await dev.waitFor(() => dev.stdout.includes("[stuff dev] ready ")), `no ready: ${dev.stderr}\n${dev.stdout}`);
  assert.ok(roots.length > 0, "did not observe the development root");
  const other = spawn("sleep", ["30"], { detached: true, stdio: "ignore" });
  t.after(() => { try { process.kill(-other.pid, "SIGKILL"); } catch {} });
  await delay(100);
  writeFileSync(join(roots[0], "builder.pid"), `${other.pid}\n`);
  assert.deepEqual(await dev.stop("SIGINT"), { code: 0, signal: null });
  assert.equal(other.exitCode, null);
  assert.doesNotThrow(() => process.kill(-other.pid, 0));
});
