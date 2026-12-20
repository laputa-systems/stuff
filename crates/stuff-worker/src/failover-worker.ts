import handler from "../entry.ts";
import type { ExecutionContext } from "./runtime-types.js";
import { ORIGIN_HEADER_TIMEOUT_MS, planOriginAttempt, shouldServeReplica, type OriginOutcome } from "./failover.js";

const SERVED_BY_HEADER = "x-stuff-served-by";
const REPLICA_MISS_RETRY_AFTER_SECONDS = 5;

type Env = Parameters<typeof handler.fetch>[1];

export interface FailoverOptions {
  origin?: (request: Request) => Promise<Response>;
  headerTimeoutMs?: number;
}

type OriginAttempt =
  | { readonly kind: "response"; readonly response: Response }
  | { readonly kind: "error" }
  | { readonly kind: "timeout" };

function outcomeOf(attempt: OriginAttempt): OriginOutcome {
  return attempt.kind === "response"
    ? { kind: "response", status: attempt.response.status }
    : attempt;
}

function attemptOrigin(
  request: Request,
  origin: (request: Request) => Promise<Response>,
  headerTimeoutMs: number,
): Promise<OriginAttempt> {
  const pending = Promise.resolve().then(() => origin(request));
  return new Promise((resolve) => {
    const timer = setTimeout(() => {
      pending.then((response) => response.body?.cancel().catch(() => undefined)).catch(() => undefined);
      resolve({ kind: "timeout" });
    }, headerTimeoutMs);
    const settle = (result: OriginAttempt): void => {
      clearTimeout(timer);
      resolve(result);
    };
    pending.then(
      (response) => settle({ kind: "response", response }),
      () => settle({ kind: "error" }),
    );
  });
}

function unavailable(): Response {
  return new Response("origin unavailable and the replica could not answer\n", {
    status: 503,
    headers: {
      "retry-after": String(REPLICA_MISS_RETRY_AFTER_SECONDS),
      "cache-control": "no-store",
    },
  });
}

export function createFailoverWorker(options: FailoverOptions = {}) {
  const origin = options.origin ?? ((request: Request) => fetch(request));
  const headerTimeoutMs = options.headerTimeoutMs ?? ORIGIN_HEADER_TIMEOUT_MS;
  return {
    async fetch(request: Request, env: Env, context: ExecutionContext): Promise<Response> {
      try {
        if (planOriginAttempt(request.method).kind === "pass_through") {
          return await origin(request);
        }
        const attempt = await attemptOrigin(request, origin, headerTimeoutMs);
        const decision = shouldServeReplica(outcomeOf(attempt));
        if (decision.kind === "origin" && attempt.kind === "response") {
          return attempt.response;
        }
        if (attempt.kind === "response") {
          await attempt.response.body?.cancel().catch(() => undefined);
        }
        const replica = await handler.fetch(request, env, context);
        const headers = new Headers(replica.headers);
        headers.set(SERVED_BY_HEADER, "replica");
        if (replica.status === 404) {
          await replica.body?.cancel().catch(() => undefined);
          headers.set("retry-after", String(REPLICA_MISS_RETRY_AFTER_SECONDS));
          headers.set("cache-control", "no-store");
          return new Response("origin unavailable and the replica does not hold this object\n", { status: 503, headers });
        }
        return new Response(replica.body, { status: replica.status, statusText: replica.statusText, headers });
      } catch {
        return unavailable();
      }
    },
  };
}
