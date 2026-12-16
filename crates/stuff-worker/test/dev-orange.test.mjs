import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { appendFileSync, copyFileSync, cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, symlinkSync, watch as watchDirectory, writeFileSync } from "node:fs";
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

function fakeOrangeScript({ prefix = "", term = "stop", int = "stop" } = {}) {
  return `${prefix}import http from "node:http";
const argv = process.argv.slice(2);
const option = name => { const index = argv.indexOf(name); return index < 0 ? undefined : argv[index + 1]; };
const server = http.createServer((req, res) => {
  if (req.url === "/__stuff_dev_seed") { req.resume(); res.writeHead(204); res.end(); return; }
  res.writeHead(200, { "content-type": "text/html" });
  res.end("<html>stuff dev</html>");
});
server.listen(Number(option("--port")), "127.0.0.1");
const stop = () => { server.close(() => process.exit(0)); setTimeout(() => process.exit(0), 200).unref(); };
process.on("SIGTERM", ${term});
process.on("SIGINT", ${int});
`;
}

const fakeOrange = fakeOrangeScript();

function withDeadline(promise, ms) {
  let timer;
  const expired = new Promise(resolve => {
    timer = setTimeout(() => resolve({ timedOut: true }), ms);
  });
  return Promise.race([
    promise.then(value => ({ timedOut: false, value })),
    expired,
  ]).finally(() => clearTimeout(timer));
}

async function waitUntil(predicate, timeout = 5000, interval = 50) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    if (await predicate()) return true;
    await delay(interval);
  }
  return await predicate();
}

const processListHelper = join(scratch, "process-list-helper.xsh");
writeFileSync(processListHelper, `for entry in process.list()? {
  if let pgrp = entry.pgrp {
    if let session = entry.session {
      if let start_ticks = entry.start_ticks {
        print f"{entry.pid}\\t{entry.parent_pid}\\t{pgrp}\\t{session}\\t{start_ticks}\\t{entry.status}\\t{entry.command}\\t{entry.argv}"
      }
    }
  }
}
`);

function psRows() {
  return execFileSync("xsh", ["--", processListHelper], { encoding: "utf8" })
    .split("\n")
    .filter(Boolean)
    .map(line => {
      const [pid, ppid, pgid, session, startTicks, stat, command, ...argv] = line.split("\t");
      return { pid: Number(pid), ppid: Number(ppid), pgid: Number(pgid), session: Number(session), startTicks: Number(startTicks), stat, command, args: argv.join("\t") };
    });
}

function processAlive(pid) {
  const row = psRows().find(entry => entry.pid === pid);
  return row !== undefined && !row.stat.startsWith("Z") && !row.stat.startsWith("X");
}

function childRecordLine(pid, fixture) {
  const helper = join(fixture, "child-record-helper.xsh");
  writeFileSync(helper, `let target = args[0].parse_uint() ?? 0
for entry in process.list()? {
  if entry.pid == target {
    if let pgrp = entry.pgrp {
      if let session = entry.session {
        if let start_ticks = entry.start_ticks {
          print f"{entry.pid} {entry.parent_pid} {pgrp} {session} {start_ticks}"
        }
      }
    }
  }
}
`);
  const line = execFileSync("xsh", ["--", helper, String(pid)], { encoding: "utf8" }).trim();
  assert.match(line, /^\d+ \d+ \d+ \d+ \d+$/);
  return `${line}\n`;
}

async function cleanupFixtureProcesses(fixture, termMs = 3000, killMs = 3000) {
  const collect = () => {
    const rows = psRows();
    const selected = new Set();
    for (const row of rows) {
      if (row.pid === process.pid) continue;
      if (row.args.includes(fixture)) selected.add(row.pid);
    }
    let added = true;
    while (added) {
      added = false;
      for (const row of rows) {
        if (selected.has(row.ppid) && !selected.has(row.pid) && row.pid !== process.pid) {
          selected.add(row.pid);
          added = true;
        }
      }
    }
    return [...selected].filter(pid => processAlive(pid));
  };
  let remaining = collect();
  if (remaining.length === 0) return;
  for (const pid of remaining) {
    try { process.kill(pid, "SIGTERM"); } catch {}
  }
  await waitUntil(() => collect().length === 0, termMs);
  remaining = collect();
  for (const pid of remaining) {
    try { process.kill(pid, "SIGKILL"); } catch {}
  }
  await waitUntil(() => collect().length === 0, killMs);
  remaining = collect();
  assert.deepEqual(remaining, [], `fixture processes survived cleanup: ${remaining.join(",")}`);
}

function lightweightFixture(t, buildScript = defaultBuildScript, orangeScript = fakeOrange) {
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
  writeFileSync(bin, orangeScript);
  const fixtureScratch = join(fixture, ".work/tmp");
  mkdirSync(fixtureScratch, { recursive: true });
  return { fixture, worker, scratch: fixtureScratch };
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
      child.kill("SIGTERM");
      await withDeadline(closed, 9000);
    }
    if (child.exitCode === null && child.signalCode === null) {
      child.kill("SIGKILL");
      await withDeadline(closed, 2000);
    }
    await cleanupFixtureProcesses(fixture);
  });
  const state = {
    child,
    closed,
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
      const ended = await withDeadline(closed, timeout);
      return ended.timedOut ? { timeout: true } : ended.value;
    },
  };
  return state;
}

function watchScratch(fixtureScratch, onRoot) {
  const seen = new Set(readdirSync(fixtureScratch));
  const scan = () => {
    for (const entry of readdirSync(fixtureScratch, { withFileTypes: true })) {
      if (entry.isDirectory() && !seen.has(entry.name)) {
        seen.add(entry.name);
        onRoot(join(fixtureScratch, entry.name));
      }
    }
  };
  const watcher = watchDirectory(fixtureScratch, scan);
  const timer = setInterval(scan, 1);
  scan();
  return () => { watcher.close(); clearInterval(timer); };
}

function recordPid(path) {
  const [pid] = readFileSync(path, "utf8").trim().split(/\s+/);
  return Number(pid);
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
      try { process.kill(-child.pid, "SIGTERM"); } catch {}
      await withDeadline(closed, 12000);
    }
    if (child.exitCode === null && child.signalCode === null) {
      try { process.kill(-child.pid, "SIGKILL"); } catch {}
      await withDeadline(closed, 2000);
    }
    await cleanupFixtureProcesses(fixture);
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
  const ended = await withDeadline(closed, 15000);
  assert.equal(ended.timedOut, false, `dev did not close: ${logs}`);
  assert.equal(child.signalCode, "SIGTERM");
  await assert.rejects(fetch(origin, { signal: AbortSignal.timeout(2000) }));
});

test("watch loss preserves roots and rebuilds edits in the restored tree", { timeout: 60000 }, async t => {
  const { fixture, worker } = lightweightFixture(t);
  const dev = await startLightweightDev(t, fixture, worker);
  assert.ok(await dev.waitFor(() => dev.stdout.includes("[stuff dev] ready ")), `no initial ready: ${dev.stderr}\n${dev.stdout}`);
  const readyCount = () => (dev.stdout.match(/\[stuff dev\] ready /g) || []).length;
  const beforeBreak = readyCount();
  const source = join(fixture, "crates/othercrate/src");
  const moved = join(fixture, "crates/othercrate/src-moved");
  renameSync(source, moved);
  assert.ok(await dev.waitFor(() => dev.stderr.includes("[stuff dev] watcher failed:"), 10000), `watch failure not reported: ${dev.stderr}`);
  renameSync(moved, source);
  assert.ok(await dev.waitFor(() => readyCount() > beforeBreak || dev.child.exitCode !== null, 15000), `rearm after restore did not happen: ${dev.stderr}`);
  assert.equal(dev.child.exitCode, null, `dev exited while recovering: ${dev.stderr}`);
  const beforeRestoredEdit = readyCount();
  appendFileSync(join(fixture, "crates/othercrate/src/main.rs"), "\n// restored tree edit\n");
  assert.ok(await dev.waitFor(() => readyCount() > beforeRestoredEdit, 15000), `restored tree edit did not rebuild: ${dev.stderr}\n${dev.stdout}`);
  const beforeUnrelatedEdit = readyCount();
  appendFileSync(join(worker, "entry.ts"), "\n// unrelated edit\n");
  assert.ok(await dev.waitFor(() => readyCount() > beforeUnrelatedEdit, 15000), `unrelated edit did not rebuild: ${dev.stderr}\n${dev.stdout}`);
  assert.deepEqual(await dev.stop("SIGINT"), { code: 0, signal: null });
});

test("watch recovery fails visibly and cleans up when a root does not return", { timeout: 60000 }, async t => {
  const { fixture, worker, scratch: fixtureScratch } = lightweightFixture(t);
  const roots = [];
  const stopScan = watchScratch(fixtureScratch, root => roots.push(root));
  t.after(stopScan);
  const dev = await startLightweightDev(t, fixture, worker);
  assert.ok(await dev.waitFor(() => dev.stdout.includes("[stuff dev] ready ")), `no ready: ${dev.stderr}\n${dev.stdout}`);
  assert.ok(roots.length > 0, "did not observe the development root");
  const serverPid = recordPid(join(roots[0], "server.pid"));
  const source = join(fixture, "crates/othercrate/src");
  renameSync(source, join(fixture, "crates/othercrate/src-moved"));
  assert.ok(await dev.waitFor(() => dev.stderr.includes("[stuff dev] watcher failed:"), 10000), `watch failure not reported: ${dev.stderr}`);
  const ended = await withDeadline(dev.closed, 12000);
  assert.equal(ended.timedOut, false, `dev did not exit after the missing tree deadline: ${dev.stderr}`);
  assert.equal(ended.value.code, 1, `expected nonzero exit: ${ended.value.code} ${dev.stderr}`);
  assert.equal(ended.value.signal, null);
  assert.match(dev.stderr, /watched source trees did not return/);
  assert.ok(await waitUntil(() => !processAlive(serverPid), 3000), "server survived failed recovery");
});

test("INT and TERM both shut down the owned server cleanly", { timeout: 90000 }, async t => {
  for (const signal of ["SIGINT", "SIGTERM"]) {
    const { fixture, worker, scratch: fixtureScratch } = lightweightFixture(t);
    const roots = [];
    const stopScan = watchScratch(fixtureScratch, root => roots.push(root));
    t.after(stopScan);
    const dev = await startLightweightDev(t, fixture, worker);
    assert.ok(await dev.waitFor(() => dev.stdout.includes("[stuff dev] ready ")), `${signal}: no ready: ${dev.stderr}\n${dev.stdout}`);
    assert.ok(roots.length > 0, `${signal}: did not observe the development root`);
    const serverPid = recordPid(join(roots[0], "server.pid"));
    assert.deepEqual(await dev.stop(signal), { code: 0, signal: null });
    assert.ok(await waitUntil(() => !processAlive(serverPid), 3000), `${signal}: server survived shutdown`);
    await cleanupFixtureProcesses(fixture);
  }
});

test("shutdown waits the five second grace and escalates stubborn groups", { timeout: 60000 }, async t => {
  const stubborn = fakeOrangeScript({ term: "() => {}", int: "() => {}" });
  const { fixture, worker, scratch: fixtureScratch } = lightweightFixture(t, defaultBuildScript, stubborn);
  const roots = [];
  const stopScan = watchScratch(fixtureScratch, root => roots.push(root));
  t.after(stopScan);
  const dev = await startLightweightDev(t, fixture, worker);
  assert.ok(await dev.waitFor(() => dev.stdout.includes("[stuff dev] ready ")), `no ready: ${dev.stderr}\n${dev.stdout}`);
  assert.ok(roots.length > 0, "did not observe the development root");
  const serverPid = recordPid(join(roots[0], "server.pid"));
  const started = Date.now();
  const result = await dev.stop("SIGTERM");
  const elapsed = Date.now() - started;
  assert.deepEqual(result, { code: 0, signal: null });
  assert.ok(elapsed >= 4500, `escalated before the five second grace: ${elapsed}ms`);
  assert.ok(elapsed < 12000, `shutdown exceeded deadline: ${elapsed}ms`);
  assert.ok(await waitUntil(() => !processAlive(serverPid), 2000), "stubborn server survived escalation");
});

test("shutdown lets a child exit cooperatively within the grace period", { timeout: 60000 }, async t => {
  const source = fakeOrangeScript({
    prefix: `import { writeFileSync } from "node:fs";\n`,
    term: `() => { setTimeout(() => { writeFileSync(process.env.TEST_GRACE_MARKER, "graceful\\n"); process.exit(0); }, 1000); }`,
  });
  const { fixture, worker } = lightweightFixture(t, defaultBuildScript, source);
  const marker = join(fixture, "graceful-exit");
  const dev = await startLightweightDev(t, fixture, worker, { TEST_GRACE_MARKER: marker });
  assert.ok(await dev.waitFor(() => dev.stdout.includes("[stuff dev] ready ")), `no ready: ${dev.stderr}\n${dev.stdout}`);
  const started = Date.now();
  assert.deepEqual(await dev.stop("SIGTERM"), { code: 0, signal: null });
  const elapsed = Date.now() - started;
  assert.ok(existsSync(marker), `graceful handler did not finish: ${elapsed}ms`);
  assert.ok(elapsed >= 900, `shutdown killed before the cooperative exit: ${elapsed}ms`);
  assert.ok(elapsed < 5000, `shutdown waited past the grace period: ${elapsed}ms`);
});

test("shutdown escalates and kills descendants of a leader that exits early", { timeout: 60000 }, async t => {
  const source = fakeOrangeScript({
    prefix: `import { spawn } from "node:child_process";\nspawn("sh", ["-c", "trap '' TERM; trap '' INT; echo $$ > \\"$1\\"; sleep 60", "sh", process.env.TEST_DESCENDANT_MARKER], { stdio: "ignore" });\n`,
    term: "() => { process.exit(0); }",
    int: "() => { process.exit(0); }",
  });
  const { fixture, worker, scratch: fixtureScratch } = lightweightFixture(t, defaultBuildScript, source);
  const marker = join(fixture, "descendant.pid");
  const roots = [];
  const stopScan = watchScratch(fixtureScratch, root => roots.push(root));
  t.after(stopScan);
  const dev = await startLightweightDev(t, fixture, worker, { TEST_DESCENDANT_MARKER: marker });
  assert.ok(await dev.waitFor(() => dev.stdout.includes("[stuff dev] ready ")), `no ready: ${dev.stderr}\n${dev.stdout}`);
  assert.ok(roots.length > 0, "did not observe the development root");
  const leaderPid = recordPid(join(roots[0], "server.pid"));
  assert.ok(await waitUntil(() => existsSync(marker), 3000), "descendant was not started");
  const result = await dev.stop("SIGTERM", 20000);
  assert.deepEqual(result, { code: 0, signal: null });
  assert.ok(await waitUntil(() => !psRows().some(row => row.pgid === leaderPid && !row.stat.startsWith("Z")), 3000), "descendant survived leader exit");
});

test("shutdown during a builder wait cancels the builder", { timeout: 60000 }, async t => {
  const { fixture, worker } = lightweightFixture(t, slowBuildScript);
  const started = join(fixture, "build-started");
  mkdirSync(started);
  const dev = await startLightweightDev(t, fixture, worker, { TEST_BUILD_STARTED: started });
  assert.ok(await waitUntil(() => existsSync(started) && readdirSync(started).length > 0, 15000), `slow builder did not start: ${dev.stderr}\n${dev.stdout}`);
  const builderPid = Number(readdirSync(started)[0]);
  assert.deepEqual(await dev.stop("SIGTERM"), { code: 0, signal: null });
  assert.ok(await waitUntil(() => !processAlive(builderPid), 3000), "builder survived shutdown");
});

test("two simultaneous dev sessions do not affect each other", { timeout: 90000 }, async t => {
  const { fixture, worker, scratch: fixtureScratch } = lightweightFixture(t);
  const roots = [];
  const stopScan = watchScratch(fixtureScratch, root => roots.push(root));
  t.after(stopScan);
  const first = await startLightweightDev(t, fixture, worker);
  assert.ok(await first.waitFor(() => first.stdout.includes("[stuff dev] ready ")), `first not ready: ${first.stderr}\n${first.stdout}`);
  assert.ok(roots.length >= 1, "did not observe first root");
  const firstRoot = roots[0];
  const firstServerPid = recordPid(join(firstRoot, "server.pid"));
  const second = await startLightweightDev(t, fixture, worker);
  assert.ok(await second.waitFor(() => second.stdout.includes("[stuff dev] ready ")), `second not ready: ${second.stderr}\n${second.stdout}`);
  assert.ok(roots.length >= 2, "did not observe second root");
  const secondRoot = roots.find(root => root !== firstRoot);
  const secondServerPid = recordPid(join(secondRoot, "server.pid"));
  const secondOrigin = /\[stuff dev\] ready (http:\/\/127\.0\.0\.1:\d+)/.exec(second.stdout)[1];
  assert.deepEqual(await first.stop("SIGINT"), { code: 0, signal: null });
  assert.ok(await waitUntil(() => !processAlive(firstServerPid), 3000), "first server survived");
  assert.equal(second.child.exitCode, null, `second dev exited: ${second.stderr}`);
  assert.equal(second.child.signalCode, null);
  assert.ok(processAlive(secondServerPid), "second server died with first session");
  const response = await fetch(secondOrigin);
  assert.equal(response.status, 200);
  assert.match(await response.text(), /stuff dev/);
  assert.deepEqual(await second.stop("SIGTERM"), { code: 0, signal: null });
  assert.ok(await waitUntil(() => !processAlive(secondServerPid), 3000), "second server survived");
});

test("builder bookkeeping failure cancels the slow builder and reaps it", { timeout: 60000 }, async t => {
  const { fixture, worker, scratch: fixtureScratch } = lightweightFixture(t, slowBuildScript);
  const started = join(fixture, "build-started");
  mkdirSync(started);
  const stopScan = watchScratch(fixtureScratch, root => {
    mkdirSync(join(root, "builder.pid"));
  });
  t.after(stopScan);
  const dev = await startLightweightDev(t, fixture, worker, { TEST_BUILD_STARTED: started });
  assert.ok(await dev.waitFor(() => dev.stderr.includes("[stuff dev] "), 15000), `bookkeeping failure not reported: ${dev.stderr}\n${dev.stdout}`);
  await delay(200);
  assert.deepEqual(psRows().filter(row => row.args.includes(join(worker, "scripts", "build.xsh"))), []);
  const failureLines = () => dev.stderr.split("\n").filter(line => line.includes("[stuff dev]") && line.includes("builder.pid")).length;
  const beforeFailures = failureLines();
  appendFileSync(join(worker, "entry.ts"), "\n// next build\n");
  assert.ok(await dev.waitFor(() => failureLines() > beforeFailures, 10000), `later edit did not attempt another build: ${dev.stderr}`);
  assert.deepEqual(psRows().filter(row => row.args.includes(join(worker, "scripts", "build.xsh"))), []);
  assert.deepEqual(await dev.stop("SIGINT"), { code: 0, signal: null });
  await delay(100);
  assert.deepEqual(psRows().filter(row => row.args.includes(join(worker, "scripts", "build.xsh"))), []);
  for (const name of readdirSync(started)) {
    assert.equal(processAlive(Number(name)), false);
  }
});

test("stale child record never signals an unrelated process and runtime owns shutdown", { timeout: 60000 }, async t => {
  const { fixture, worker, scratch: fixtureScratch } = lightweightFixture(t);
  const roots = [];
  const stopScan = watchScratch(fixtureScratch, root => roots.push(root));
  t.after(stopScan);
  const dev = await startLightweightDev(t, fixture, worker);
  assert.ok(await dev.waitFor(() => dev.stdout.includes("[stuff dev] ready ")), `no ready: ${dev.stderr}\n${dev.stdout}`);
  assert.ok(roots.length > 0, "did not observe the development root");
  const serverPid = recordPid(join(roots[0], "server.pid"));
  const other = spawn("sh", ["-c", "sleep 30", "sh", join(worker, "scripts", "build.xsh")], { detached: true, stdio: "ignore" });
  t.after(() => { try { process.kill(-other.pid, "SIGKILL"); } catch {} });
  await delay(100);
  writeFileSync(join(roots[0], "builder.pid"), childRecordLine(other.pid, fixture));
  rmSync(join(roots[0], "server.pid"));
  assert.deepEqual(await dev.stop("SIGTERM"), { code: 0, signal: null });
  assert.ok(processAlive(other.pid), "unrelated process was signaled");
  assert.ok(await waitUntil(() => !processAlive(serverPid), 3000), "owned server survived without its record");
  try { process.kill(-other.pid, "SIGKILL"); } catch {}
});
