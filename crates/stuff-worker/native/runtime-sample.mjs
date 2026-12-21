export const RUNTIME_SAMPLE_MS = 60_000;
export const RUNTIME_EVENT_MINUTES = 5;
export const RUNTIME_EVENT_MS = RUNTIME_EVENT_MINUTES * RUNTIME_SAMPLE_MS;

const sum = (values) => Object.values(values ?? {}).reduce((total, value) => total + value, 0);
const delta = (now, before) => Math.max(0, Math.round(now - before));
const errors5xx = (requests) => Object.entries(requests ?? {}).filter(([key]) => key.endsWith(":5xx")).reduce((total, [, value]) => total + value, 0);

function emptyCounters() {
  return {
    cpu_user_us: 0,
    cpu_system_us: 0,
    requests: 0,
    errors_5xx: 0,
    bytes_out_kib: 0,
    s3_requests: 0,
    gc_pause_us: 0,
    coordinator_ops: 0,
    coordinator_wait_ms: 0,
  };
}

function emptyGauges() {
  return { rss_max_kib: 0, heap_used_max_kib: 0, active_requests_max: 0, active_streams_max: 0 };
}

export function createRuntimeInterval() {
  let totals = emptyCounters();
  let peaks = emptyGauges();
  let readings = 0;
  return {
    add(snapshot, previous) {
      totals.cpu_user_us += delta(snapshot.process.userCpuUs, previous.process.userCpuUs);
      totals.cpu_system_us += delta(snapshot.process.systemCpuUs, previous.process.systemCpuUs);
      totals.requests += delta(sum(snapshot.http.requests), sum(previous.http.requests));
      totals.errors_5xx += delta(errors5xx(snapshot.http.requests), errors5xx(previous.http.requests));
      totals.bytes_out_kib += delta(snapshot.http.bytesOut / 1024, previous.http.bytesOut / 1024);
      totals.s3_requests += delta(sum(snapshot.s3.requests), sum(previous.s3.requests));
      totals.gc_pause_us += delta(sum(snapshot.gc.pauseMs) * 1000, sum(previous.gc.pauseMs) * 1000);
      totals.coordinator_ops += delta(snapshot.coordinator.operationMs.count, previous.coordinator.operationMs.count);
      totals.coordinator_wait_ms += delta(snapshot.coordinator.admissionWaitMs.sumMs, previous.coordinator.admissionWaitMs.sumMs);
      peaks.rss_max_kib = Math.max(peaks.rss_max_kib, Math.round(snapshot.process.rssBytes / 1024));
      peaks.heap_used_max_kib = Math.max(peaks.heap_used_max_kib, Math.round(snapshot.process.heapUsedBytes / 1024));
      peaks.active_requests_max = Math.max(peaks.active_requests_max, snapshot.http.activeRequests);
      peaks.active_streams_max = Math.max(peaks.active_streams_max, snapshot.http.activeStreams);
      readings += 1;
    },
    take(eventLoop) {
      if (readings === 0) throw new RangeError("no runtime readings");
      const work = {
        ...totals,
        loop_p99_us: Math.round(eventLoop.delayP99Ms * 1000),
        loop_max_us: Math.round(eventLoop.delayMaxMs * 1000),
        loop_utilization_permille: Math.round(eventLoop.utilizationSinceLastSnapshot * 1000),
        ...peaks,
      };
      const durationMs = readings * RUNTIME_SAMPLE_MS;
      totals = emptyCounters();
      peaks = emptyGauges();
      readings = 0;
      return { durationMs, work };
    },
  };
}
