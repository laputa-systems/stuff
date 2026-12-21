import assert from "node:assert/strict";
import { createServer } from "node:http";
import test from "node:test";
import { recordOperation, recordSample, requestOperation, flushOperations, NATIVE_PRODUCER_OPTIONS, nativeProducerOptions } from "../src/telemetry.ts";

test("registry telemetry uses integer wall time, redacts errors and survives Stats failure", async () => {
  const requests=[];
  let status=200;
  const server=createServer((req,res)=>{const chunks=[];req.on("data",chunk=>chunks.push(chunk));req.on("end",()=>{requests.push({headers:req.headers,body:Buffer.concat(chunks).toString()});res.writeHead(status,{"content-type":"application/json"});res.end(JSON.stringify({accepted:1,duplicate:0}));});});
  await new Promise(ok=>server.listen(0,"127.0.0.1",ok));
  try {
    const config={APPLICATION_EVENTS_ENDPOINT:`http://127.0.0.1:${server.address().port}`,APPLICATION_EVENTS_SERVICE:"stuff",APPLICATION_EVENTS_TOKEN:"private-auth",STUFF_RELEASE:"test-release"};
    const error=new Error("private-auth\nprivate-auth");
    recordOperation(config,"registry.request",12.7,error);await flushOperations();
    assert.equal(requests.length,1);
    assert.equal(requests[0].headers.authorization,"Bearer private-auth");
    assert.equal(requests[0].body.includes("private-auth"),false);
    const body=JSON.parse(requests[0].body);
    assert.equal(body.events[0].durationMs,13);
    assert.equal(body.events[0].outcome,"error");
    assert.equal(body.events[0].cpuMs,undefined);
    status=503;recordOperation({...config,APPLICATION_EVENTS_TOKEN:"rotated-auth"},"registry.publication.attempt.npm",0.4,undefined);
    await assert.doesNotReject(flushOperations());
    assert.equal(requests.length,4);
    assert.equal(requests[1].headers.authorization,"Bearer rotated-auth");
    assert.equal(JSON.parse(requests[1].body).events[0].operation,"registry.publication.attempt.npm");
  }finally{server.closeAllConnections();await new Promise(ok=>server.close(ok));}
});

test("publication telemetry has bounded operation names and counts receipt retries as attempts", () => {
  for (const registry of ["cargo", "npm", "pypi", "oci", "mirror"]) {
    for (const operation of ["activate", "rollback"]) {
      assert.equal(requestOperation(new Request(`https://registry/_publication/${registry}/${operation}`, {method:"POST"})), `registry.publication.attempt.${registry}`);
    }
  }
  assert.equal(requestOperation(new Request("https://registry/v2/private/repository/manifests/latest", {method:"PUT"})), "registry.publication.attempt.oci");
  for (const path of ["/_publication/untrusted/activate", "/_publication/npm/renew", "/_s3/private/path"]) {
    assert.equal(requestOperation(new Request(`https://registry${path}`, {method:"POST"})), "registry.request");
  }
});

async function statsCapture(t) {
  const batches = [];
  const server = createServer((req, res) => {
    const chunks = [];
    req.on("data", chunk => chunks.push(chunk));
    req.on("end", () => {
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      batches.push(body);
      res.writeHead(200, { "content-type": "application/json" });
      res.end(JSON.stringify({ accepted: (body.events ?? []).length, duplicate: 0 }));
    });
  });
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  t.after(() => { server.closeAllConnections(); return new Promise(resolve => server.close(resolve)); });
  return { batches, endpoint: `http://127.0.0.1:${server.address().port}` };
}

test("native producers enable frames and keep 1% of successful registry.request details", async (t) => {
  const { batches, endpoint } = await statsCapture(t);
  assert.deepEqual(nativeProducerOptions, { frames: true, sample: { "registry.request": 0.01 } });
  const config = { APPLICATION_EVENTS_ENDPOINT: endpoint, APPLICATION_EVENTS_SERVICE: "stuff", APPLICATION_EVENTS_TOKEN: "token", STUFF_RELEASE: "native-test", [NATIVE_PRODUCER_OPTIONS]: nativeProducerOptions };
  for (let index = 0; index < 100; index += 1) recordOperation(config, "registry.request", 10, undefined);
  const work = { cpu_user_us: 1, cpu_system_us: 2, requests: 3, errors_5xx: 4, bytes_out_kib: 5, s3_requests: 6, gc_pause_us: 7, coordinator_ops: 8, coordinator_wait_ms: 9, loop_p99_us: 10, loop_max_us: 11, loop_utilization_permille: 12, rss_max_kib: 13, heap_used_max_kib: 14, active_requests_max: 15, active_streams_max: 16 };
  recordSample(config, "stuff.native.runtime", 300000, "native-reader", work);
  await flushOperations();
  const kept = batches.flatMap(batch => batch.events ?? []);
  const requests = kept.filter(event => event.operation === "registry.request");
  assert.equal(requests.length, 1);
  assert.equal(requests[0].delivery.sampledOut, 99);
  assert.deepEqual(kept.find(event => event.operation === "stuff.native.runtime").work, work);
  // A new producer key shuts the native producer down, which flushes its final interval frame.
  recordOperation({ ...config, STUFF_RELEASE: "native-test-next" }, "registry.request", 1, undefined);
  const deadline = Date.now() + 2000;
  while (!batches.some(batch => batch.intervals?.length) && Date.now() < deadline) await new Promise(resolve => setTimeout(resolve, 10));
  await flushOperations();
  const frames = batches.flatMap(batch => batch.intervals ?? []);
  assert.ok(frames.some(frame => frame.final === true));
  const series = new Map();
  for (const frame of frames) {
    for (const item of frame.series) {
      const current = series.get(item.operation) ?? { count: 0, kept: 0 };
      current.count += item.count;
      current.kept += item.kept;
      series.set(item.operation, current);
    }
  }
  assert.deepEqual(series.get("registry.request"), { count: 100, kept: 1 });
  assert.deepEqual(series.get("stuff.native.runtime"), { count: 1, kept: 1 });
});

test("Worker producers send no interval frames, sampling, or sampledOut", async (t) => {
  const { batches, endpoint } = await statsCapture(t);
  const config = { APPLICATION_EVENTS_ENDPOINT: endpoint, APPLICATION_EVENTS_SERVICE: "stuff", APPLICATION_EVENTS_TOKEN: "token", STUFF_RELEASE: "worker-test" };
  for (let index = 0; index < 100; index += 1) recordOperation(config, "registry.request", 1, undefined);
  await flushOperations();
  recordOperation({ ...config, STUFF_RELEASE: "worker-test-next" }, "registry.request", 1, undefined);
  await flushOperations();
  await new Promise(resolve => setTimeout(resolve, 50));
  assert.equal(batches.some(batch => "intervals" in batch), false);
  const events = batches.flatMap(batch => batch.events ?? []);
  assert.equal(events.filter(event => event.release === "worker-test").length, 100);
  for (const event of events) assert.equal("sampledOut" in event.delivery, false);
});
