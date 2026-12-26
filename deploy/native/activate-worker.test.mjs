import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { chmodSync, copyFileSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, readlinkSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import test from "node:test";
import { promisify } from "node:util";

const source = import.meta.dirname;
const scratch = join(source, "../../.work/tmp");
const names = ["reader-a", "reader-b", "publisher"];
const previous = "0123456789ab";
const commit = "c".repeat(40);
const sha256 = bytes => createHash("sha256").update(bytes).digest("hex");
const config = (release, sourceCommit) => `stuff_release=${release}\nstuff_source_commit=${sourceCommit}\nstuff_role=reader\n`;

const wget = `#!${process.execPath}
const { writeSync } = require("node:fs");
const args = process.argv.slice(2);
const method = args.some(arg => arg.startsWith("--post-data=")) ? "POST" : "GET";
fetch(args.at(-1), { method }).then(async response => {
  if (!response.ok) process.exit(1);
  const body = await response.text();
  if (args[args.indexOf("-O") + 1] === "-") writeSync(1, body);
});
`;

function script(path, body) {
  writeFileSync(path, body);
  chmodSync(path, 0o755);
}

function systemMounts() {
  return ["/bin", "/lib", "/lib64"].flatMap(path => {
    if (!existsSync(path)) return [];
    return lstatSync(path).isSymbolicLink() ? ["--symlink", readlinkSync(path), path] : ["--ro-bind", path, path];
  });
}

async function activate(t, scenario) {
  mkdirSync(scratch, { recursive: true });
  const root = mkdtempSync(join(scratch, "activate-worker-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const stage = join(root, "opt/stuff-native/.deploy.test");
  for (const path of ["conf.d", "sbin", "run/stuff-native", "opt/stuff-native/releases", "opt/stuff-native/.deploy.test/native"])
    mkdirSync(join(root, path), { recursive: true });
  for (const name of names) writeFileSync(join(root, "conf.d", `stuff-native.${name}`), config(previous, "a".repeat(40)));
  script(join(root, "sbin/wget"), wget);
  script(join(root, "sbin/rc-service"), '#!/bin/sh\nexec wget -q -O /dev/null "http://127.0.0.1:9000/$1/$2"\n');
  script(join(root, "sbin/sleep"), "#!/bin/sh\nexit 0\n");

  const main = "export {};\n";
  const manifest = JSON.stringify({
    schemaVersion: 1, sourceCommit: commit, sourceDirty: false,
    files: [{ path: "native/main.mjs", sha256: sha256(main) }]
  });
  writeFileSync(join(stage, "native/main.mjs"), main);
  writeFileSync(join(stage, "native/artifact.json"), manifest);
  for (const name of ["activate-worker.mjs", "rollout-reader.sh"]) copyFileSync(join(source, name), join(stage, name));

  const node = dirname(dirname(process.execPath));
  const { stdout } = await promisify(execFile)("bwrap", [
    "--unshare-user", "--uid", "0", "--gid", "0", "--unshare-net", "--unshare-pid", "--die-with-parent",
    "--ro-bind", "/usr", "/usr", ...systemMounts(), "--proc", "/proc", "--dev", "/dev",
    "--bind", join(root, "opt"), "/opt", "--bind", join(root, "run"), "/run",
    "--bind", join(root, "conf.d"), "/etc/conf.d", "--ro-bind", join(root, "sbin"), "/sbin",
    "--ro-bind", node, node, "--ro-bind", source, "/test",
    "--clearenv", "--setenv", "PATH", "/sbin:/usr/bin:/bin", "--chdir", "/opt/stuff-native/.deploy.test",
    process.execPath, "/test/activate-worker-guest.mjs", scenario, commit, sha256(manifest)
  ], { timeout: 90_000 });
  return { ...JSON.parse(stdout), root, stage, release: sha256(manifest).slice(0, 12) };
}

const selections = root => names.map(name => readFileSync(join(root, "conf.d", `stuff-native.${name}`), "utf8"));

function assertRolledBack({ root, live, restarts, release }) {
  assert.deepEqual(selections(root), names.map(() => config(previous, "a".repeat(40))));
  assert.deepEqual(live, Object.fromEntries(names.map(name => [name, previous])));
  assert.deepEqual(restarts, [`reader-a ${release}`, `reader-b ${release}`, `reader-b ${previous}`, `reader-a ${previous}`]);
  assert.equal(existsSync(join(root, "run/stuff-native/deploy.lock")), false);
}

const options = { concurrency: true, skip: process.platform !== "linux" && "the activation script runs only on the Linux host" };

test("worker activation", options, async t => {
  await Promise.all([
    t.test("selects and restarts every instance on a healthy release", async t => {
      const result = await activate(t, "healthy");
      assert.equal(result.code, 0, result.output);
      assert.deepEqual(selections(result.root), names.map(() => config(result.release, commit)));
      assert.deepEqual(result.live, Object.fromEntries(names.map(name => [name, result.release])));
      assert.deepEqual(result.restarts, names.map(name => `${name} ${result.release}`));
      assert.deepEqual(readdirSync(join(result.root, "opt/stuff-native/releases")), [result.release]);
      assert.deepEqual(names.map(name => readFileSync(join(result.stage, "previous-config", name), "utf8")), names.map(() => config(previous, "a".repeat(40))));
      assert.equal(existsSync(join(result.root, "run/stuff-native/deploy.lock")), false);
    }),
    t.test("restores the previous release when a reader fails its health check", async t => {
      const result = await activate(t, "unhealthy");
      assert.equal(result.code, 1, result.output);
      assert.match(result.output, /^reader-b did not become ready on [a-f0-9]{12}$/mu);
      assertRolledBack(result);
    }),
    t.test("restores the previous release when interrupted during activation", async t => {
      const result = await activate(t, "interrupted");
      assert.equal(result.signal, "SIGTERM", result.output);
      assertRolledBack(result);
    })
  ]);
});

test("two readers rolled out together are never both withdrawn during a restart", { timeout: 60_000 }, async t => {
  mkdirSync(scratch, { recursive: true });
  const root = mkdtempSync(join(scratch, "rollout-reader-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  // The first readiness check of each rollout waits for the other one's, so neither has withdrawn its reader yet.
  script(join(root, "wget"), `#!/bin/sh
cd ${root}
for url do :; done
path=\${url#http://}; port=\${path%%/*}; port=\${port##*:}
case "\${path#*/}" in
ready)
	[ ! -e "withdrawn.$port" ] || exit 1
	if mkdir "asked.$port" 2>/dev/null; then
		tries=0
		until [ -d asked.8091 ] && [ -d asked.8093 ] || [ "$tries" -ge 100 ]; do /bin/sleep 0.05; tries=$((tries + 1)); done
	fi ;;
withdraw) : > "withdrawn.$port" ;;
restore) rm -f "withdrawn.$port" ;;
metrics) echo '{"activeRequests":0,}' ;;
esac
`);
  script(join(root, "rc-service"), `#!/bin/sh
cd ${root}
if [ -e withdrawn.8091 ] && [ -e withdrawn.8093 ]; then echo "$1" >> restarted-with-no-reader; fi
/bin/sleep 0.2
`);
  script(join(root, "sleep"), "#!/bin/sh\nexec /bin/sleep 0.2\n");
  const roll = reader => promisify(execFile)("/bin/sh", [join(source, "rollout-reader.sh"), reader], { env: { PATH: `${root}:/usr/bin:/bin` } });
  const results = await Promise.allSettled([roll("a"), roll("b")]);

  assert.equal(existsSync(join(root, "restarted-with-no-reader")), false);
  assert.deepEqual(readdirSync(root).filter(name => name.startsWith("withdrawn.")), []);
  for (const { reason } of results.filter(({ status }) => status === "rejected"))
    assert.match(reason.stderr, /^rollout-reader: the other reader is withdrawn too; restoring reader-[ab]$/mu);
  await roll("a");
});
