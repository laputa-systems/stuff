import { spawn } from "node:child_process";
import { once } from "node:events";
import { readFileSync } from "node:fs";
import { createServer } from "node:http";

const [scenario, commit, digest] = process.argv.slice(2);
const control = 9000;
const restarts = [];
let deployment;

function selectedRelease(name) {
  return /^stuff_release=([a-f0-9]{12})$/mu.exec(readFileSync(`/etc/conf.d/stuff-native.${name}`, "utf8"))[1];
}

const instances = [["reader-a", 8091], ["reader-b", 8093], ["publisher", 8095]]
  .map(([name, port]) => ({ name, port, release: selectedRelease(name), withdrawn: false }));

function ready(instance) {
  if (instance.withdrawn) return false;
  if (instance.name !== "reader-b" || instance.release !== digest.slice(0, 12)) return true;
  if (scenario === "interrupted") deployment.kill("SIGTERM");
  return scenario === "healthy";
}

function serve(port, routes) {
  const server = createServer((request, response) => {
    const [status, body] = routes(request.url);
    response.writeHead(status).end(body);
  });
  server.listen(port, "127.0.0.1");
  return once(server, "listening");
}

for (const instance of instances) {
  await serve(instance.port, url => {
    switch (url) {
      case "/identity": return [200, JSON.stringify({ release: `native-${instance.release}` })];
      case "/ready": return [ready(instance) ? 200 : 503];
      case "/metrics": return [200, '{"activeRequests":0,"requests":1}'];
      case "/withdraw": instance.withdrawn = true; return [200];
      case "/restore": instance.withdrawn = false; return [200];
      default: return [404];
    }
  });
}
await serve(control, url => {
  const instance = instances.find(({ name }) => url === `/stuff-native.${name}/restart`);
  if (instance === undefined) return [404];
  instance.release = selectedRelease(instance.name);
  instance.withdrawn = false;
  restarts.push(`${instance.name} ${instance.release}`);
  return [200];
});

deployment = spawn(process.execPath, ["activate-worker.mjs", commit, digest], { stdio: ["ignore", "pipe", "pipe"] });
let output = "";
for (const stream of [deployment.stdout, deployment.stderr]) stream.setEncoding("utf8").on("data", text => { output += text; });
const [code, signal] = await once(deployment, "close");
console.log(JSON.stringify({
  code, signal, output, restarts,
  live: Object.fromEntries(instances.map(({ name, release, withdrawn }) => [name, withdrawn ? "withdrawn" : release]))
}));
process.exit();
