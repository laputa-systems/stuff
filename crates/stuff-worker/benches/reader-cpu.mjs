#!/usr/bin/env node
// Paired, interleaved CPU comparison of native reader builds (STUF-231); see USAGE.
import { spawn } from "node:child_process";
import { createServer as createHttpServer, request as httpRequest, Agent } from "node:http";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join, dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { fakeS3 } from "../test/native-s3.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const scratchRoot = join(here, "../../../.work/tmp");
let scratch;

const USAGE = `usage: node benches/reader-cpu.mjs --variant NAME=APP_DIR --variant NAME=APP_DIR [...] [options]

Starts one native reader per variant against a local fake store and telemetry sink,
interleaved over rounds (order alternates), and prints process CPU (utime+stime from
/proc) per 1,000 requests and RssAnon. The first variant is the base of the ratios.
APP_DIR is a \`pnpm run build:native\` output (build/native/app).

options:
  --mode reads|probes|mix|idle  reads: sparse index, tarball and simple-page GETs (default)
                                probes: readiness probes at --rate
                                mix: reads plus readiness probes at --probe-rate
                                idle: no requests for --idle-seconds
  --rounds N       interleaved rounds (default 5)
  --requests N     measured requests per run (default 1000)
  --warmup N       unmeasured requests before each run (default 200)
  --rate N         requests per second (default 10)
  --probe-rate N   readiness probes per second in mix mode (default 2, as Caddy sends)
  --idle-seconds N idle window (default 60)
  -h, --help       print this text
env: WIDE=1 replaces the read mix with llms.txt, pages, 404, HEAD, conditional and range reads

example: node benches/reader-cpu.mjs --mode probes --variant before=/path/app-a --variant after=build/native/app
`;

const BINDINGS = { MYCRATES: "mycrates", MYNPM: "mynpm", PYPI: "pypi", OCI: "oci", OCI_BLOBS: "oci-blobs", MIRROR: "mirror" };
const ROUTES = JSON.stringify([
  { host: "crates.test", bucket_binding: "MYCRATES", key_prefix: "" },
  { host: "npm.test", bucket_binding: "MYNPM", key_prefix: "" },
  { host: "pypi.test", bucket_binding: "PYPI", key_prefix: "" },
  { host: "oci.test", bucket_binding: "OCI", key_prefix: "" },
  { host: "mirror.test", bucket_binding: "MIRROR", key_prefix: "" },
]);

const digest = (n) => `${n.toString(16).padStart(2, "0")}`.repeat(32).slice(0, 64);
const tarballs = Array.from({ length: 6 }, (_, i) => digest(0xa1 + i));
const crates = [
  "config.json",
  "se/rd/serde",
  "to/ki/tokio",
  "ax/um/axum",
  "hy/pe/hyper",
  "ra/nd/rand",
  "ur/l/url",
  "cl/ap/clap",
];

const urls = [
  ...crates.slice(0, 3).map((path) => `https://crates.test/current/registry/${path}`),
  ...tarballs.slice(0, 2).map((hex) => `https://npm.test/current/-/tarballs/${hex}.tgz`),
  "https://pypi.test/current/simple/proj/",
  ...crates.slice(3, 6).map((path) => `https://crates.test/current/registry/${path}`),
  ...tarballs.slice(2, 4).map((hex) => `https://npm.test/current/-/tarballs/${hex}.tgz`),
  "https://pypi.test/current/simple/other/",
  ...crates.slice(6).map((path) => `https://crates.test/current/registry/${path}`),
  ...tarballs.slice(4).map((hex) => `https://npm.test/current/-/tarballs/${hex}.tgz`),
  "https://crates.test/current/registry/se/rd/serde",
  "https://npm.test/current/-/tarballs/" + tarballs[0] + ".tgz",
  "https://pypi.test/current/simple/proj/",
  "https://crates.test/current/registry/to/ki/tokio",
];

function seedStore(s3) {
  const catalog = (registry) => JSON.stringify({ schema_version: 1, registry, generation: "g1", packages: [] });
  // Cargo sparse index
  s3.put("mycrates", "current", "g1");
  s3.put("mycrates", "generations/g1/catalog.json", catalog("cargo"));
  s3.put("mycrates", "generations/g1/index.html", "<html>cargo</html>");
  s3.put("mycrates", "generations/g1/llms.txt", "# cargo\n");
  for (const path of crates) {
    s3.put("mycrates", `generations/g1/registry/${path}`, path === "config.json" ? '{"dl":"https://crates.test/current/dl"}' : JSON.stringify({ name: path.split("/").at(-1), vers: "1.0.0" }));
  }
  // npm packuments and tarballs
  s3.put("mynpm", "current", "g1");
  s3.put("mynpm", "generations/g1/catalog.json", catalog("npm"));
  s3.put("mynpm", "generations/g1/index.html", "<html>npm</html>");
  s3.put("mynpm", "generations/g1/llms.txt", "# npm\n");
  s3.put("mynpm", "generations/g1/package", JSON.stringify({ name: "package", versions: { "1.0.0": { dist: { tarball: `/current/-/tarballs/${tarballs[0]}.tgz` } } } }));
  for (const hex of tarballs) s3.put("mynpm", `tarballs/${hex}.tgz`, Buffer.alloc(32 * 1024, 0x5a));
  // PyPI simple indexes
  s3.put("pypi", "current", "g1");
  s3.put("pypi", "generations/g1/catalog.json", catalog("pypi"));
  s3.put("pypi", "generations/g1/index.html", "<html>pypi</html>");
  s3.put("pypi", "generations/g1/llms.txt", "# pypi\n");
  s3.put("pypi", "generations/g1/simple/proj/index.html", '<a href="../../wheels/proj-1.0-py3-none-any.whl">proj</a>');
  s3.put("pypi", "generations/g1/simple/other/index.html", '<a href="../../wheels/other-1.0-py3-none-any.whl">other</a>');
  s3.put("pypi", "wheels/proj-1.0-py3-none-any.whl", "wheel-bytes");
  // OCI/mirror pointers so the store looks like production even though we do not hit them.
  for (const [bucket, registry] of [["oci", "oci"], ["mirror", "mirror"]]) {
    s3.put(bucket, "current", "g1");
    s3.put(bucket, "generations/g1/catalog.json", catalog(registry));
    s3.put(bucket, "generations/g1/index.html", `<html>${registry}</html>`);
    s3.put(bucket, "generations/g1/llms.txt", `# ${registry}\n`);
  }
}

function procCpu(pid) {
  const text = readFileSync(`/proc/${pid}/stat`, "utf8");
  const rest = text.slice(text.lastIndexOf(")") + 2).split(" ");
  const utime = Number(rest[11]);
  const stime = Number(rest[12]); // CLK_TCK is 100 on Linux
  return { utime, stime, ticks: utime + stime };
}

function procRssAnonKib(pid) {
  try {
    const text = readFileSync(`/proc/${pid}/smaps_rollup`, "utf8");
    const m = /^RssAnon:\s+(\d+)\s+kB$/m.exec(text);
    if (m) return Number(m[1]);
  } catch {}
  const status = readFileSync(`/proc/${pid}/status`, "utf8");
  const m = /^VmRSS:\s+(\d+)\s+kB$/m.exec(status);
  return m ? Number(m[1]) : 0;
}

async function startSink() {
  const state = { posts: 0, bytes: 0, events: 0, intervals: 0 };
  const server = createHttpServer((req, res) => {
    const chunks = [];
    req.on("data", (chunk) => chunks.push(chunk));
    req.on("end", () => {
      const body = Buffer.concat(chunks);
      state.posts += 1;
      state.bytes += body.length;
      try {
        const parsed = JSON.parse(body.toString("utf8"));
        state.events += parsed.events?.length ?? 0;
        state.intervals += parsed.intervals?.length ?? 0;
      } catch {}
      res.writeHead(200, { "content-type": "application/json" });
      res.end(JSON.stringify({ accepted: 1, duplicate: 0 }));
    });
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const port = server.address().port;
  return {
    state,
    endpoint: `http://127.0.0.1:${port}`,
    close: () => { server.closeAllConnections(); return new Promise((resolve) => server.close(resolve)); },
  };
}

async function startReader(appDir, s3Endpoint, eventsEndpoint, directory) {
  const childEnv = {
    PATH: process.env.PATH,
    S3_ENDPOINT: s3Endpoint,
    S3_REGION: "us-east-1",
    S3_ACCESS_KEY_ID: "test",
    S3_SECRET_ACCESS_KEY: "test",
    STUFF_NATIVE_ROLE: "reader",
    STUFF_RELEASE: "bench",
    STUFF_NATIVE_VARS_FILE: join(directory, "vars.json"),
    STUFF_NATIVE_LISTEN: "127.0.0.1:0",
    STUFF_NATIVE_CONTROL: "127.0.0.1:0",
    STUFF_NATIVE_DRAIN_S: "5",
    STUFF_NATIVE_RUNTIME_DIR: directory,
    STUFF_NATIVE_NAME: "reader",
    APPLICATION_EVENTS_ENDPOINT: eventsEndpoint,
    APPLICATION_EVENTS_SERVICE: "stuff",
    APPLICATION_EVENTS_TOKEN: "bench-token",
  };
  const child = spawn(process.execPath, [join(appDir, "native/main.mjs")], { env: childEnv, stdio: ["ignore", "pipe", "pipe"] });
  let output = "";
  const ports = await new Promise((resolve, reject) => {
    let buffered = "";
    child.stdout.on("data", (chunk) => {
      output += chunk;
      buffered += chunk;
      for (const line of buffered.split("\n")) {
        if (!line.startsWith("{")) continue;
        try {
          const event = JSON.parse(line);
          if (event.event === "listening") resolve(event);
        } catch {}
      }
    });
    child.stderr.on("data", (chunk) => { output += chunk; });
    child.once("exit", (code) => reject(new Error(`reader exited ${code}: ${output}`)));
  });
  return {
    child,
    ports,
    output: () => output,
    async stop() {
      if (child.exitCode === null && child.signalCode === null) child.kill("SIGTERM");
      await new Promise((resolve) => child.exitCode !== null || child.signalCode !== null ? resolve() : child.once("exit", resolve));
    },
  };
}


function sendRequest(port, agent, spec, host) {
  const { url, method = "GET", headers = {} } = typeof spec === "string" ? { url: spec } : spec;
  const target = new URL(url);
  return new Promise((resolve, reject) => {
    const req = httpRequest({ host: "127.0.0.1", port, method, path: `${target.pathname}${target.search}`, headers: { host: host ?? target.host, ...headers }, agent }, (res) => {
      let bytes = 0;
      res.on("data", (chunk) => { bytes += chunk.length; });
      res.on("end", () => resolve({ status: res.statusCode, bytes }));
      res.on("error", reject);
    });
    req.on("error", reject);
    req.end();
  });
}

if (process.env.WIDE === "1") {
  urls.length = 0;
  urls.push(
    "https://stuff.test/", "https://stuff.test/llms.txt", "https://crates.test/", "https://crates.test/llms.txt",
    "https://crates.test/current/registry/se/rd/serde", "https://crates.test/current/registry/zz/zz/missing",
    { url: "https://crates.test/current/registry/to/ki/tokio", method: "HEAD" },
    { url: "https://crates.test/current/registry/se/rd/serde", headers: { "if-none-match": '"x"' } },
    `https://npm.test/current/-/tarballs/${tarballs[0]}.tgz`,
    { url: `https://npm.test/current/-/tarballs/${tarballs[1]}.tgz`, headers: { range: "bytes=0-1023" } },
    "https://npm.test/package", "https://pypi.test/current/simple/proj/", "https://pypi.test/", "https://oci.test/v2/",
  );
}

const READY = "http://127.0.0.1/.well-known/stuff-native/ready";

async function paced(count, rate, fn, stop) {
  const started = Date.now();
  const pending = [];
  for (let i = 0; i < count && !(stop && stop.done); i += 1) {
    const wait = started + Math.round((i * 1000) / rate) - Date.now();
    if (wait > 0) await new Promise((resolve) => setTimeout(resolve, wait));
    pending.push(fn(i));
    if (pending.length >= 16) await pending.shift();
  }
  await Promise.all(pending);
}

async function runLoad(reader, agent, mode, count, o, state) {
  const port = reader.ports.listen.port;
  const tally = (result) => { state.statuses[result.status] = (state.statuses[result.status] ?? 0) + 1; };
  const reads = (n) => paced(n, o.rate, async (i) => tally(await sendRequest(port, agent, urls[(state.offset + i) % urls.length])));
  const probes = (n, rate, stop) => paced(n, rate, async () => tally(await sendRequest(port, agent, READY, `127.0.0.1:${port}`)), stop);
  if (mode === "idle") { await new Promise((resolve) => setTimeout(resolve, count * 100)); return; }
  if (mode === "reads") await reads(count);
  else if (mode === "probes") await probes(count, o.rate);
  else if (mode === "mix") {
    const stop = { done: false };
    const p = probes(1e9, o.probeRate, stop);
    await reads(count);
    stop.done = true;
    await p;
  } else throw new Error("mode " + mode);
  state.offset = (state.offset + count) % urls.length;
}

async function snapshotRequests(reader) {
  const body = await new Promise((resolve, reject) => {
    httpRequest({ host: "127.0.0.1", port: reader.ports.control.port, path: "/metrics" }, (res) => { let b = ""; res.setEncoding("utf8"); res.on("data", (c) => { b += c; }); res.on("end", () => resolve(b)); }).on("error", reject).end();
  });
  const m = JSON.parse(body);
  const sum = (v) => Object.values(v ?? {}).reduce((a, b) => a + b, 0);
  return { requests: sum(m.http.requests), s3: sum(m.s3.requests) };
}

async function runOne(appDir, sink, o) {
  const directory = mkdtempSync(join(scratch, "run-"));
  writeFileSync(join(directory, "vars.json"), JSON.stringify({
    STUFF_ROUTES: ROUTES, STUFF_UNIFIED_HOST: "stuff.test", STUFF_OCI_HOST: "oci.test",
    STUFF_S3_BUCKET_BINDINGS: JSON.stringify(BINDINGS),
  }));
  const reader = await startReader(appDir, o.s3Endpoint, sink.endpoint, directory);
  const agent = new Agent({ keepAlive: true, maxSockets: 4 });
  const state = { offset: 0, statuses: {} };
  try {
    if (o.mode !== "idle") await runLoad(reader, agent, o.mode, o.warmup, o, state);
    await new Promise((resolve) => setTimeout(resolve, 500));
    const cpuBefore = procCpu(reader.child.pid);
    const before = await snapshotRequests(reader);
    const sinkBefore = { ...sink.state };
    const t0 = Date.now();
    state.statuses = {};
    await runLoad(reader, agent, o.mode, o.mode === "idle" ? o.idleSeconds * 10 : o.requests, o, state);
    await new Promise((resolve) => setTimeout(resolve, 1000));
    const elapsedMs = Date.now() - t0;
    const cpuAfter = procCpu(reader.child.pid);
    const after = await snapshotRequests(reader);
    const requests = after.requests - before.requests;
    const ms = (cpuAfter.ticks - cpuBefore.ticks) * 10;
    return {
      requests, s3: after.s3 - before.s3, cpuMs: ms, elapsedMs,
      cpuMsPer1000: requests > 0 ? (ms * 1000) / requests : null,
      cpuMsPerMin: (ms * 60000) / elapsedMs,
      userMs: (cpuAfter.utime - cpuBefore.utime) * 10, systemMs: (cpuAfter.stime - cpuBefore.stime) * 10,
      rssAnonKib: procRssAnonKib(reader.child.pid),
      statuses: state.statuses, sinkPosts: sink.state.posts - sinkBefore.posts, sinkEvents: sink.state.events - sinkBefore.events,
    };
  } finally {
    agent.destroy();
    await reader.stop();
    rmSync(directory, { recursive: true, force: true });
  }
}

function median(values) {
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
}

function parseArgs(argv) {
  const o = { rounds: 5, requests: 1000, warmup: 200, rate: 10, probeRate: 2, mode: "reads", idleSeconds: 60, variants: [] };
  for (let i = 0; i < argv.length; i += 1) {
    const a = argv[i];
    if (a === "--rounds") o.rounds = Number(argv[++i]);
    else if (a === "--requests") o.requests = Number(argv[++i]);
    else if (a === "--warmup") o.warmup = Number(argv[++i]);
    else if (a === "--rate") o.rate = Number(argv[++i]);
    else if (a === "--probe-rate") o.probeRate = Number(argv[++i]);
    else if (a === "--mode") o.mode = argv[++i];
    else if (a === "--idle-seconds") o.idleSeconds = Number(argv[++i]);
    else if (a === "-h" || a === "--help") { o.help = true; }
    else if (a === "--variant") { const [name, dir] = argv[++i].split("="); o.variants.push({ name, dir: resolve(dir) }); }
    else throw new Error("unknown argument " + a);
  }
  if (!o.help && o.variants.length < 2) throw new Error("need at least two --variant NAME=APPDIR");
  return o;
}

async function main() {
  if (process.argv.length <= 2) { process.stdout.write(USAGE); return; }
  const o = parseArgs(process.argv.slice(2));
  if (o.help) { process.stdout.write(USAGE); return; }
  scratch = join(scratchRoot, `reader-cpu-${process.pid}`);
  mkdirSync(scratch, { recursive: true });
  const s3 = fakeS3();
  o.s3Endpoint = await s3.listen();
  seedStore(s3);
  const sink = await startSink();
  const rounds = [];
  try {
    for (let round = 1; round <= o.rounds; round += 1) {
      const order = o.variants.map((v) => v.name);
      if (round % 2 === 0) order.reverse();
      const row = {};
      for (const name of order) {
        row[name] = await runOne(o.variants.find((v) => v.name === name).dir, sink, o);
        console.log(JSON.stringify({ mode: o.mode, round, variant: name, ...row[name] }));
      }
      rounds.push(row);
    }
    const names = o.variants.map((v) => v.name);
    const base = names[0];
    console.log("SUMMARY mode=" + o.mode + " rounds=" + o.rounds);
    for (const name of names) {
      const r = rounds.map((x) => x[name]);
      const per = r.map((x) => x.cpuMsPer1000).filter((x) => x !== null);
      console.log(JSON.stringify({ variant: name, cpuMsPer1000_median: per.length ? Number(median(per).toFixed(1)) : null, cpuMsPer1000_all: per.map((x) => Number(x.toFixed(1))), cpuMsPerMin_median: Number(median(r.map((x) => x.cpuMsPerMin)).toFixed(1)), rssAnonKib_median: median(r.map((x) => x.rssAnonKib)), requests_median: median(r.map((x) => x.requests)), s3_median: median(r.map((x) => x.s3)), sinkEvents_median: median(r.map((x) => x.sinkEvents)) }));
      if (name !== base) {
        const ratios = rounds.map((x) => x[name].cpuMs / x[base].cpuMs);
        console.log(JSON.stringify({ pair: name + "/" + base, ratios: ratios.map((x) => Number(x.toFixed(2))), median: Number(median(ratios).toFixed(2)) }));
      }
    }
  } finally {
    await sink.close();
    await s3.close();
    rmSync(scratch, { recursive: true, force: true });
  }
}

main().catch((error) => { console.error(error instanceof Error ? error.message : error); process.exitCode = 1; });
