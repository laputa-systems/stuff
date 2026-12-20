// Cloudflare entrypoint for the read replica of the registries.
//
// Every registry hostname is attached to this Worker as a route, so a request
// arrives here before the tunnel. `fetch(request)` for a route's own hostname
// is a subrequest that reaches the tunnel origin (Caddy on the origin host)
// rather than this Worker again. The origin answers when it is healthy.
// Only a 5xx, a network error or a header timeout is served from the R2
// replica by the existing entry handler, which reads each bucket's `current`
// pointer because the coordinator is disabled for this Worker.
//
// The replica Worker runs with STUFF_COORDINATOR_ENABLED unset and declares no
// Durable Object, so no publication state exists on this side.
import { createFailoverWorker } from "./src/failover-worker.js";

export default createFailoverWorker();
