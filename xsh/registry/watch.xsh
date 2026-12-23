##! Reads one object from each public registry hostname and has the owner told when one stops answering.
##!
##!     sh fleet/xsh xsh/registry/watch_cli.xsh -- STATE_FILE
##!
##! A scheduler runs it every two minutes. Addresses come from public resolvers, never from the
##! host's own, because fleet hosts resolve these names to the tailnet. A hostname fails when it
##! fails every attempt of one run. The alert is Stats' outside-watch workflow: this program
##! starts it, and it checks again from GitHub, opens one issue, and closes it on recovery.
##!
##! Exit status: 0 when every hostname answers, 1 when one does not, 3 when GitHub cannot be
##! reached or refuses, so nobody was told. See docs/registry-failover.md#alert-on-failed-reads.

use fleet.github
use fleet.intent

const domain = "17166969.xyz"
const resolvers = ["1.1.1.1", "8.8.8.8"]
const attempts = 3
const alerts = "repos/joshuarli/stats"
const retry_after_ms = 600000

## One hostname, the object to read there and what its first bytes must be.
export type Target = {name: Str, path: Str, body: Regex}

const targets: List[Target] = [
  {
    name: "stuff",
    path: "/llms.txt",
    body: rx"^# stuff registries\n",
  },
  {
    name: "crates",
    path: "/current/catalog.json",
    body: rx"^\{\s*\x22schema_version\x22: \d+,\s*\x22registry\x22: \x22cargo\x22",
  },
  {
    name: "npm",
    path: "/current/catalog.json",
    body: rx"^\{\s*\x22schema_version\x22: \d+,\s*\x22registry\x22: \x22npm\x22",
  },
  {
    name: "pypi",
    path: "/current/catalog.json",
    body: rx"^\{\s*\x22schema_version\x22: \d+,\s*\x22registry\x22: \x22pypi\x22",
  },
  {
    name: "oci",
    path: "/v2/",
    body: rx"^\{\}\s*$",
  },
  {
    name: "mirror",
    path: "/current/SHA256SUMS",
    body: rx"^[0-9a-f]{64}  \S",
  },
]

## How to reach the hostnames at their looked-up addresses, and how long one answer may take.
export type Edge = {scheme: Str, port: Int, limit_s: Int}

## The public edge.
export const public_edge: Edge = Edge(scheme: "https", port: 443, limit_s: 10)

## A hostname that failed every attempt, and why the last one failed.
export type Failure = {target: Target, reason: Str}

# The alert this program last asked for: whether it was for an outage or a recovery, and when.
type Asked = {down: Bool, at: Int}

proc addresses(host: Str) [net, error] -> Result[List[Str], Error] {
  var reason = ""
  for server in resolvers {
    match dns.lookup(host, record: "A", server:, timeout: 3s) {
      Ok(rows) => {
        let found = [row.value for row in rows if row.record == "A"]
        return Ok(found) when ! found.is_empty()
        reason = "no A record"
      }
      Err(problem) => reason = problem.message
    }
  }

  fail f"DNS: {reason}"
}

# Why this hostname does not answer reads, or null when it does.
proc failure(target: Target, edge: Edge) -> Result[Str?, Error] {
  let host = f"{target.name}.{domain}"
  guard let found = addresses(host) else { |problem| return Ok(problem.message) }

  let pin = f"{host}:{edge.port}:{found.join(",")}"
  let url = f"{edge.scheme}://{host}:{edge.port}{target.path}"
  let trailer = "\n%{http_code}|%header{cf-ray}|%header{x-stuff-served-by}"
  let answer = run.capture --text --timeout=15s curl -q --silent --show-error --noproxy "*" --max-time ${edge.limit_s} \
    --range 0-1023 --resolve $pin --write-out $trailer $url
  return Ok(answer.stderr.trim()) unless answer.status.ok

  let lines = answer.stdout.split("\n")
  let facts = lines[-1].split("|")
  let body = lines[..-1].join("\n")
  return Ok(f"HTTP {facts[0]}") when facts[0] not in ["200", "206"]
  return Ok("answered outside Cloudflare, so this was not the public path") when facts[1] == ""
  return Ok("the failover replica answered because the origin did not") when facts[2] == "replica"
  return Ok("unexpected body") unless target.body.matches(body)
  Ok(null)
}

## The hostnames that fail every attempt.
export proc failures(edge: Edge, pause: Duration) [net, process, time, error] -> Result[List[Failure], Error] {
  var failed: List[Failure] = [{target, reason: ""} for target in targets]
  for attempt in range(attempts) {
    if attempt > 0 {
      time.sleep(pause)
    }

    let reasons = failed |> par-map(jobs: 6) failure(.target, edge)? |> collect()
    failed = collect {
      for index, reason in reasons {
        yield {target: failed[index].target, reason} when reason != null
      }
    }
    break when failed.is_empty()
  }

  Ok(failed)
}

proc read_asked(state: Path) -> Result[Asked?, Error] {
  return Ok(null) unless state.exists()
  # An unreadable record only costs a repeated request, so it must not stop the watch.
  guard let asked = codec.decode("json", state.read_text()?) else { return Ok(null) }
  guard let known = asked.require(Asked) else { return Ok(null) }
  Ok(known)
}

proc issue_is_open(connection: github.Client) -> Result[Bool, Error] {
  let reply = github.send(connection, "GET", f"{alerts}/issues?labels=outside-watch&state=open&per_page=1")?
  fail reply.problem when reply.problem != null
  Ok(! reply.value.require(List[intent.Object])?.is_empty())
}

# Bring the alert issue in line with what was observed, asking again when an earlier request had no effect.
proc settle(down: Bool, state: Path, connection: github.Client) -> Result[Str, Error] {
  let asked = read_asked(state)?
  return Ok("") when ! down and asked == null
  if issue_is_open(connection)? == down {
    if down {
      state.write_atomic(json.encode(Asked(down:, at: time.now()))?)
      return Ok("the alert issue is open")
    }

    state.remove()
    return Ok("the alert issue is closed")
  }

  if asked != null and asked.down == down and time.now() - asked.at < retry_after_ms {
    return Ok("the outside watch was started and has not answered yet")
  }

  let body: intent.Object = {ref: "master"}
  let reply = github.send(connection, "POST", f"{alerts}/actions/workflows/outside-watch.yml/dispatches", body)?
  fail reply.problem when reply.problem != null
  state.write_atomic(json.encode(Asked(down:, at: time.now()))?)
  Ok("started the outside watch")
}

## Probe every hostname, settle the alert, and return the exit status.
export proc watch(
  state: Path,
  edge: Edge,
  connection: github.Client,
  pause: Duration,
) [fs, net, process, time, error, io] -> Result[Int, Error] {
  let failed = failures(edge, pause)?
  let at = time.format(time.now() * 1000000, "%Y-%m-%dT%H:%M:%SZ", utc: true)?
  let summary = [f"{row.target.name}: {row.reason}" for row in failed].join("; ")
  match settle(! failed.is_empty(), state, connection) {
    Ok(alert) => {
      if failed.is_empty() {
        print f"{at} every hostname answers"
        eprint f"{at} recovered; {alert}" when alert != ""
        return Ok(0)
      }

      eprint f"{at} {summary}; {alert}"
      Ok(1)
    }
    Err(problem) => {
      let seen = if failed.is_empty() {
        "every hostname answers again"
      } else if failed.len() == targets.len() {
        f"nothing answers, which is an outage or this host's own network: {summary}"
      } else {
        summary
      }
      eprint f"{at} {seen}; nobody was told: {problem.message}"
      Ok(3)
    }
  }
}
