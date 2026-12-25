import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import test from "node:test";

const offline = fileURLToPath(new URL("offline.sh", import.meta.url));
const run = (...command) => spawnSync("sh", [offline, ...command], { encoding: "utf8", timeout: 30_000 });
const darwin = process.platform === "darwin";
const inner = darwin
  ? ["/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)"]
  : ["bwrap", "--unshare-user", "--dev-bind", "/", "/"];

const outside = `
  const socket = require("node:net").connect(9, "192.0.2.1");
  socket.setTimeout(5000, () => { console.log("no answer"); socket.destroy(); });
  socket.on("connect", () => { console.log("connected"); socket.destroy(); });
  socket.on("error", (error) => console.log(error.code));
`;

const loopback = `
  const net = require("node:net");
  const server = net.createServer((peer) => peer.end("answer")).listen(0, "127.0.0.1", () => {
    net.connect(server.address().port, "127.0.0.1").on("data", (data) => {
      console.log(String(data));
      server.close();
    });
  });
`;

const lookup = `
  require("node:dns").lookup("example.com", (error) => console.log(error ? "unresolved" : "resolved"));
`;

test("a command cannot reach another machine", () => {
  const reached = run(process.execPath, "-e", outside);
  assert.equal(reached.stdout.trim(), darwin ? "EPERM" : "ENETUNREACH", reached.stderr);
});

test("a command cannot resolve a name through the macOS resolver", { skip: !darwin }, () => {
  const resolved = run(process.execPath, "-e", lookup);
  assert.equal(resolved.stdout.trim(), "unresolved", resolved.stderr);
});

test("a command reaches its own loopback servers", () => {
  const result = run(process.execPath, "-e", loopback);
  assert.equal(result.stdout.trim(), "answer", result.stderr);
});

test("a command can start a sandbox of its own", () => {
  const result = run(...inner, process.execPath, "-e", 'console.log("inside")');
  assert.equal(result.stdout.trim(), "inside", result.stderr);
});

test("the command's exit status and arguments are kept", () => {
  const result = run("sh", "-c", 'printf "%s|" "$@"; exit 7', "sh", "two words", "");
  assert.equal(result.stdout, "two words||");
  assert.equal(result.status, 7);
  assert.equal(run().status, 2);
});
