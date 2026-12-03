import assert from "node:assert/strict";
import { execFile, execFileSync } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer, request } from "node:http";
import { join, resolve } from "node:path";
import { promisify } from "node:util";
import test from "node:test";
import { nativeHarness } from "./native-harness.mjs";

const exec = promisify(execFile);
async function runProcess(signal, command, args, options = {}) {
  const pending = exec(command, args, { ...options, detached: true });
  const stop = () => {
    if (pending.child.pid === undefined) return;
    try { process.kill(-pending.child.pid, "SIGKILL"); } catch (error) { if (error.code !== "ESRCH") throw error; }
  };
  const timer = setTimeout(stop, 120000);
  signal.addEventListener("abort", stop, { once: true });
  if (signal.aborted) stop();
  try { return await pending; } finally { clearTimeout(timer); signal.removeEventListener("abort", stop); }
}
const root = resolve(import.meta.dirname, "../../..");
const app = join(root, "crates/stuff-worker/build/native/app");
const hash = bytes => createHash("sha256").update(bytes).digest("hex");

async function proxy(port, host, ingress = false) {
  const calls = [];
  const server = createServer((incoming, outgoing) => {
    const headers = { ...incoming.headers, ...(host ? { host } : {}), ...(ingress ? { "x-stuff-ingress": "tailnet" } : {}) };
    const upstream = request({ host: "127.0.0.1", port, method: incoming.method, path: incoming.url, headers }, response => {
      calls.push({ method: incoming.method, path: incoming.url, status: response.statusCode });
      outgoing.writeHead(response.statusCode, response.headers);
      response.pipe(outgoing);
    });
    upstream.on("error", error => outgoing.destroy(error));
    incoming.pipe(upstream);
  });
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  return { calls, url: `http://127.0.0.1:${server.address().port}`, close: () => new Promise(resolve => { server.closeAllConnections(); server.close(resolve); }) };
}

test("Cargo and prepared wheel publish through the native gateway and install from fresh caches", { timeout: 300000 }, async t => {
  const run = (command, args, options) => runProcess(t.signal, command, args, options);
  const binary = process.env.STUFF_BIN;
  assert.ok(binary, "set STUFF_BIN to the built stuff binary");
  mkdirSync(join(root, ".work/tmp"), { recursive: true });
  const work = mkdtempSync(join(root, ".work/tmp/publication-roundtrip-"));
  const servers = [];
  let native;
  t.after(async () => {
    try {
      const results = await Promise.allSettled(servers.reverse().map(server => server.close()));
      try {
        if (native) await native.close();
      } finally {
        for (const result of results) if (result.status === "rejected") throw result.reason;
      }
    } finally {
      rmSync(work, { recursive: true, force: true });
    }
  });
  const state = join(work, "native/state");
  execFileSync(process.execPath, [join(app, "native/authority-init.mjs"), state, "native"]);
  native = nativeHarness({}, { role: "publisher", directory: join(work, "native"), env: { STUFF_PUBLISH_HOST: "127.0.0.1", ...(process.env.LD_LIBRARY_PATH ? { LD_LIBRARY_PATH: process.env.LD_LIBRARY_PATH } : {}) } });
  await native.listen();
  const gateway = await proxy(native.ports.listen.port, null, true);
  servers.push(gateway);
  const cargo = await proxy(native.ports.listen.port, "crates.test");
  servers.push(cargo);
  const pypi = await proxy(native.ports.listen.port, "pypi.test");
  servers.push(pypi);
  const config = join(work, "config");
  mkdirSync(config);
  writeFileSync(join(config, "config.json"), JSON.stringify({ cargo: { bucket: "mycrates", public_base_url: cargo.url }, pypi: { bucket: "pypi", public_base_url: pypi.url } }));
  const env = Object.fromEntries(["PATH", "RUSTUP_HOME", "RUSTUP_TOOLCHAIN", "RUSTC_WRAPPER", "RUSTFLAGS", "LD_LIBRARY_PATH", "LIBRARY_PATH", "CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER", "CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER"].flatMap(key => process.env[key] === undefined ? [] : [[key, process.env[key]]]));
  Object.assign(env, { HOME: work, RUSTUP_HOME: env.RUSTUP_HOME ?? join(process.env.HOME, ".rustup"), STUFF_CONFIG_HOME: config, STUFF_CACHE_HOME: join(work, "cache"), STUFF_STATE_HOME: join(work, "state"), STUFF_COORDINATOR_URL: gateway.url, STUFF_COORDINATOR_TOKEN: "coordinator", STUFF_S3_ACCESS_KEY_ID: "service", STUFF_S3_SECRET_ACCESS_KEY: "service-secret", STUFF_S3_REGION: "auto", CARGO_BUILD_JOBS: "1", NO_PROXY: "127.0.0.1,localhost" });
  for (const operation of ["publish-cargo", "publish-pypi-wheel"]) {
    const report = JSON.parse((await run(binary, ["preflight", operation, "--json"], { env, cwd: root })).stdout);
    assert.equal(report.ready, true, JSON.stringify(report));
    assert.equal(report.evidence.write, "unverified");
    assert.equal(report.evidence.roundtrip, "unverified");
  }
  const suffix = randomBytes(6).toString("hex");
  const name = `stuff-roundtrip-${suffix}`;
  const fixture = join(work, "fixture");
  mkdirSync(join(fixture, "src"), { recursive: true });
  writeFileSync(join(fixture, "Cargo.toml"), `[package]\nname = "${name}"\nversion = "0.1.0"\nedition = "2021"\ndescription = "local publication fixture"\nlicense = "Apache-2.0"\n\n[workspace]\n`);
  writeFileSync(join(fixture, "src/lib.rs"), 'pub const MARKER: &str = "publication-roundtrip";\n');
  const cargoResult = await run(binary, ["publish", "cargo", "-p", name, "--manifest-path", join(fixture, "Cargo.toml"), "--json"], { env, cwd: root });
  const cargoOutcome = JSON.parse(cargoResult.stdout);
  assert.equal(cargoOutcome.status, "published");
  const module = `stuff_roundtrip_${suffix}`;
  const wheel = join(work, `${module}-1.0-py3-none-any.whl`);
  const wheelBuilder = `import base64, hashlib, sys, zipfile
path, module, name = sys.argv[1:]
dist = f"{module}-1.0.dist-info"
files = {
    f"{module}.py": b'value = "publication-roundtrip"\\n',
    f"{dist}/METADATA": f"Metadata-Version: 2.4\\nName: {name}\\nVersion: 1.0\\n\\n".encode(),
    f"{dist}/WHEEL": b"Wheel-Version: 1.0\\nGenerator: test\\nRoot-Is-Purelib: true\\nTag: py3-none-any\\n",
}
def record(data):
    return base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode()
rows = "".join(f"{key},sha256={record(data)},{len(data)}\\n" for key, data in files.items())
files[f"{dist}/RECORD"] = (rows + f"{dist}/RECORD,,\\n").encode()
with zipfile.ZipFile(path, "w") as archive:
    for key, data in files.items():
        archive.writestr(key, data)
`;
  await run("python3", ["-c", wheelBuilder, wheel, module, name], { env });
  const pypiResult = await run(binary, ["publish", "pypi", "--wheel", wheel, "--json"], { env, cwd: root });
  const pypiOutcome = JSON.parse(pypiResult.stdout);
  assert.equal(pypiOutcome.status, "published");
  for (const [registry, bucket, publicUrl, outcome] of [["cargo", "mycrates", cargo.url, cargoOutcome], ["pypi", "pypi", pypi.url, pypiOutcome]]) {
    const response = await native.control(`/coordinators/${registry}/dump`);
    assert.equal(response.status, 200);
    const coordinator = await response.json();
    assert.equal(coordinator.current.generation, outcome.generation);
    assert.equal(coordinator.current.revision, 1);
    assert.equal(coordinator.receipts.length, 1);
    for (const op of ["begin", "activate"]) assert.ok(gateway.calls.some(call => call.method === "POST" && call.path === `/_publication/${registry}/${op}` && call.status === 200), `${registry} ${op}`);
    assert.ok(gateway.calls.some(call => call.method === "PUT" && call.path.startsWith(`/_s3/${bucket}/generations/${outcome.generation}/`) && call.status === 200), `${registry} generation upload`);
    const publicResponse = await fetch(`${publicUrl}/current/catalog.json`);
    assert.equal(publicResponse.status, 200);
    assert.equal((await publicResponse.json()).generation, outcome.generation);
  }
  const consumer = join(work, "consumer");
  mkdirSync(join(consumer, "src"), { recursive: true });
  const cargoHome = join(work, "cargo-home");
  mkdirSync(cargoHome);
  writeFileSync(join(cargoHome, "config.toml"), `[registries.local]\nindex = "sparse+${cargo.url}/current/registry/"\n`);
  writeFileSync(join(consumer, "Cargo.toml"), `[package]\nname = "consumer"\nversion = "0.1.0"\nedition = "2021"\n[dependencies]\n${name} = { version = "=0.1.0", registry = "local" }\n[workspace]\n`);
  writeFileSync(join(consumer, "src/main.rs"), `fn main() { assert_eq!(${name.replaceAll("-", "_")}::MARKER, "publication-roundtrip"); }\n`);
  await run("cargo", ["run", "--quiet"], { cwd: consumer, env: { ...env, CARGO_HOME: cargoHome } });
  const archivePath = join(cargoHome, "registry/cache");
  const { stdout: installed } = await run("python3", ["-c", "import pathlib,sys; print(next(pathlib.Path(sys.argv[1]).glob('*/*.crate')))", archivePath]);
  const archive = readFileSync(installed.trim());
  assert.ok(native.s3.log.some(entry => entry.method === "PUT" && entry.bucket === "mycrates" && entry.key === `blobs/${hash(archive)}.crate`), "installed crate must match the published archive");
  const venv = join(work, "venv");
  await run("uv", ["venv", "--python", "python3", "--no-python-downloads", venv], { env: { ...env, UV_CACHE_DIR: join(work, "uv-cache") } });
  const python = join(venv, "bin/python");
  await run("uv", ["pip", "install", "--python", python, "--index-url", `${pypi.url}/current/simple/`, "--only-binary", ":all:", `${name}==1.0`], { env: { ...env, UV_CACHE_DIR: join(work, "uv-cache") } });
  await run(python, ["-c", `import ${module}; assert ${module}.value == 'publication-roundtrip'`], { env });
  const page = await (await fetch(`${pypi.url}/current/simple/${name}/`)).text();
  const href = page.match(/href="([^"]+\.whl[^\"]*)"/)?.[1];
  assert.ok(href, page);
  const downloaded = Buffer.from(await (await fetch(new URL(href.replaceAll("&amp;", "&"), `${pypi.url}/current/simple/${name}/`))).arrayBuffer());
  assert.equal(hash(downloaded), hash(readFileSync(wheel)));
  console.log(JSON.stringify({ target: { gateway: gateway.url, cargo: cargo.url, pypi: pypi.url, storage: "isolated fake S3" }, cargo: { name, generation: cargoOutcome.generation, archive_sha256: hash(archive) }, pypi: { name, generation: pypiOutcome.generation, wheel_sha256: hash(downloaded) } }));
});
