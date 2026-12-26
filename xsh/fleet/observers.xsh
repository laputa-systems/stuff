##! Local environment and campaign source observations.

use checkout
use github
use intent

const sha = rx"^[0-9a-f]{7,40}$"
const digits = rx"^[0-9]+$"
const repo_part = rx"^[A-Za-z0-9_.-]+$"

## Observations and coverage errors from the environment probes.
export type Environments = {observed: Map[Str, Bool], errors: Map[Str, Str]}

proc render_device() -> Bool {
  guard let entries = fs.children(p"/dev/dri") else { return false }
  for entry in entries {
    if entry.name.starts_with("renderD") {
      if let Ok(node) = fs.stat(entry.path, follow_symlinks: true) {
        return true when node.kind == "char" and (fs.access(entry.path, read: true, write: true) ?? false)
      }
    }
  }

  false
}

proc android(adb: Path) -> Result[Bool] {
  let result = run.capture --text --timeout=3s $adb devices -l
  fail "environment probe failed" unless result.status.ok
  for line in result.stdout.split("\n")[1..] {
    let fields = [word for word in line.replace("\t", with: " ").split(" ") if word != ""]
    return Ok(true) when fields.len() >= 3 and fields[1] == "device" and ! fields[0].starts_with("emulator-")
  }

  Ok(false)
}

proc environment(name: Str, platform: Str) -> Result[Bool] {
  return Ok(render_device()) when name == "dev-dri"

  if name == "linux-br-netfilter" {
    let file = p"/proc/sys/net/bridge/bridge-nf-call-iptables"
    return Ok(false) when platform != "Linux" or ! (file.is_file() ?? false)
    return Ok(file.read_text()?.trim() == "1")
  }

  if name == "native-desktop" {
    if platform == "Linux" {
      let session = e"XDG_SESSION_TYPE" ?? ""
      let wayland = e"WAYLAND_DISPLAY" ?? ""
      let display = e"DISPLAY" ?? ""
      return Ok(session in ["wayland", "x11"] and (wayland != "" or display.starts_with(":")))
    }

    if platform == "Darwin" {
      let owner = fs.stat(p"/dev/console")?.uid
      return Ok(owner != 0 and applet.current_euid() == owner)
    }

    fail "no desktop observer for this platform"
  }

  if name == "android-device" {
    guard let adb = process.which("adb") else { fail "adb not installed" }
    return android(adb)
  }

  fail "no environment observer"
}

## Observe the host environments requested by relevant campaigns.
export proc environments(campaigns: Map[Str, intent.Object]) [fs, process, env, error] -> Result[Environments, Error] {
  let platform = system.uname()?.sysname
  let names = {
    name: true
    for entry in campaigns
    for name in [intent.field(entry.value, "environment").require(Str) ?? ""]
    if name != ""
  }
  var observed: Map[Str, Bool] = {}
  var errors: Map[Str, Str] = {}
  for name in names.keys() {
    let result = environment(name, platform)
    if let Ok(present) = result {
      observed = observed.set(name, present)
    } else if let Err(problem) = result {
      let message = if problem.message in [
        "adb not installed",
        "no environment observer",
        "no desktop observer for this platform",
      ] {
        problem.message
      } else {
        "environment probe failed"
      }
      errors = errors.set(name, message)
    }
  }

  Ok({observed, errors})
}

type Reference = {ref: Str, revision: Str}

pure references(campaign: intent.Object) -> Result[Map[Str, Reference]] {
  let empty: List[intent.Object] = []
  let review = intent.object_at(campaign, "reconciliation")?
  let refs = (review.get("sources") ?? empty).require(List[intent.Object])?
  let evidence = (campaign.get("evidence") ?? empty).require(List[intent.Object])?
  var sources: Map[Str, Reference] = {}
  for row in refs + evidence {
    let ref = if "ref" in row { row.get("ref")?.require(Str)? } else { row.get("source")?.require(Str)? }
    let revision = intent.field(row, "revision").require(Str)?
    sources = sources.set(f"{ref}\0{revision}", {ref, revision})
  }

  Ok(sources)
}

pure quoted(value: Str, slash: Bool) -> Result[Str] {
  let bytes_value = bytes.from_text(value)
  let hex = "0123456789ABCDEF"
  var result = ""
  var index = 0
  while index < bytes_value.len() {
    let current = bytes.unpack_be(bytes_value[index..index + 1], 1)?
    if current in [45, 46, 95, 126] or (slash and current == 47) or (current >= 48 and current <= 57)
      or (current >= 65 and current <= 90) or (current >= 97 and current <= 122) {
      result = result + bytes_value[index..index + 1] as Str
    } else {
      let first = current / 16
      let last = current % 16
      result = result + "%" + hex[first..first + 1] + hex[last..last + 1]
    }

    index = index + 1
  }

  Ok(result)
}

type Probe = {before: Str?, after: Str, field: Str}

pure probe(reference: Reference) -> Result[Probe?] {
  let prefix = "https://github.com/"
  let address = reference.ref.split("#")[0]
  return Ok(null) unless address.starts_with(prefix) and ! ("?" in address) and sha.matches(reference.revision)
  let parts = address[prefix.count_chars()..].split("/")
  let fields = [part for part in parts if part != ""]
  return Ok(null) when fields.len() < 4 or ! repo_part.matches(fields[0]) or ! repo_part.matches(fields[1])
    or fields[0] in [".", ".."] or fields[1] in [".", ".."]
  let base = f"repos/{fields[0]}/{fields[1]}"
  let kind = fields[2]
  let target = fields[3..]
  let first = target[0]
  if kind == "blob" and target.len() >= 2 and [part for part in target if part in [".", ".."]].is_empty() {
    let route = base + "/contents/" + quoted(target[1..].join("/"), true)?
    return Ok({
      before: route + "?ref=" + reference.revision,
      after: route + "?ref=" + quoted(first, false)?,
      field: "sha",
    })
  }

  if kind == "pull" and target.len() == 1 and digits.matches(first) {
    return Ok({before: null, after: f"{base}/pulls/{first}", field: "merge_commit_sha"})
  }

  if kind == "actions" and target.len() == 2 and first == "runs" and digits.matches(target[1]) {
    return Ok({before: null, after: f"{base}/actions/runs/{target[1]}", field: "head_sha"})
  }

  if kind == "releases" and target.len() == 2 and first == "tag" {
    return Ok({before: null, after: base + "/commits/" + quoted("tags/" + target[1], false)?, field: "sha"})
  }

  Ok(null)
}

pure resolved_revision(documents: Map[Str, Any], route: Str, key: Str) -> Str {
  let raw = intent.field(documents, route).require(intent.Object) ?? {}
  intent.field(raw, key).require(Str) ?? ""
}

## Reviewed sources, changed revisions, and independent observer coverage.
export type SourceReview = {rows: List[intent.Object], errors: Map[Str, Str], drift: intent.Object}

## Compare reviewed source revisions using only bounded read-only GitHub observations.
export proc source_review(
  campaigns: Map[Str, intent.Object],
  offline: Bool,
) [net, process, env, error] -> Result[SourceReview, Error] {
  let message = if offline { "source revision not checked offline" } else { "reviewed source revision unavailable" }
  var sources: Map[Str, Reference] = {}
  var by_campaign: Map[Str, List[Str]] = {}
  var probes: Map[Str, Probe] = {}
  var routes: Set[Str] = set.empty()
  for entry in campaigns {
    let refs = references(entry.value)?
    by_campaign = by_campaign.set(entry.key, refs.keys())
    for item in refs {
      if ! (item.key in sources) {
        sources = sources.set(item.key, item.value)
        if ! offline {
          let observer = probe(item.value)?
          if observer != null {
            probes = probes.set(item.key, observer)
            routes = routes.add(observer.after)
            let before = observer.before
            if before != null {
              routes = routes.add(before)
            }
          }
        }
      }
    }
  }

  let documents = github.get(github.client(), routes.to_list())?
  var resolved: Map[Str, List[Str]] = {}
  var rows: List[intent.Object] = []
  for item in sources {
    let {value: {ref, revision: reviewed, ..}, ..} = item
    var result: Any = message
    if let Ok(observer) = probes.get(item.key) {
      let before = observer.before
      let old = if before == null { reviewed } else { resolved_revision(documents, before, observer.field) }
      let new = resolved_revision(documents, observer.after, observer.field)
      if sha.matches(old) and sha.matches(new) {
        result = [old, new]
        resolved = resolved.set(item.key, [old, new])
      }
    }

    rows = [@rows, {ref, revision: reviewed, result}]
  }

  var errors: Map[Str, Str] = {}
  var drift: intent.Object = {}
  for entry in by_campaign {
    var changed: List[intent.Object] = []
    for key in entry.value {
      let source_ref = sources.get(key)?
      let {ref, revision: reviewed, ..} = source_ref
      if let Ok(pair) = resolved.get(key) {
        if ! (pair[0].starts_with(pair[1]) or pair[1].starts_with(pair[0])) {
          changed = [@changed, {ref, reviewed: pair[0], observed: pair[1]}]
        }
      } else {
        errors = errors.set(f"{entry.key}: {ref}@{reviewed}", message)
      }
    }

    if ! changed.is_empty() {
      drift = drift.set(entry.key, changed)
    }
  }

  Ok({rows, errors, drift})
}

## Active campaign IDs and repositories whose bridge observation failed.
export type Work = {active: List[Str], errors: Map[Str, Str]}

## Extract the coordination tickets from campaign or work descriptions.
export pure tickets(value: Str) -> Result[List[Str], Error] {
  let text = bytes.from_text(value)
  let ticket = rx"^[A-Z][A-Z0-9]+-[0-9]+$"
  let matches = regex.find_bytes("[A-Za-z0-9_]*[A-Z][A-Z0-9]+-[0-9]+[A-Za-z0-9_]*", text, extended: true)?
  Ok([text[found.start..found.end] as Str for found in matches if ticket.matches(text[found.start..found.end] as Str)])
}

pure campaign_tickets(campaign: intent.Object) -> Result[List[Str]] {
  tickets([intent.field(campaign, key).require(Str) ?? "" for key in ["scope", "objective", "next"]].join(" "))
}

pure overlaps(items: List[Str], wanted: List[Str]) -> Bool {
  for id in items {
    return true when id in wanted
  }
  false
}

## Find overlapping pull requests by their reviewed link or campaign ticket.
export pure campaign_pulls(
  campaigns: Map[Str, intent.Object],
  pulls: Map[Str, List[intent.Object]],
) -> Result[intent.Object, Error] {
  var matched: intent.Object = {}
  let empty: List[intent.Object] = []
  for entry in campaigns {
    let campaign = entry.value
    let linked = [@[item.value.ref for item in references(campaign)?], intent.field(campaign, "plan").require(Str)?]
    let wanted = campaign_tickets(campaign)?
    let repositories = intent.field(campaign, "repositories").require(List[Str])?
    var urls: Set[Str] = set.empty()
    for name in repositories {
      for pull in pulls.get(name) ?? empty {
        let url = intent.field(pull, "url").require(Str)?
        let title = intent.field(pull, "title").require(Str)?
        if url in linked or overlaps(tickets(title)?, wanted) {
          urls = urls.add(url)
        }
      }
    }

    if ! urls.is_empty() {
      matched = matched.set(entry.key, urls.to_list())
    }
  }

  Ok(matched)
}

proc work_tickets(bridge: Path, directory: Path) -> Result[List[Str]] {
  let report = run.capture --text --timeout=3s $bridge campaign list --json $directory
  fail "local agent observations unavailable" unless report.status.ok
  let rows = codec.decode("json", report.stdout)?.require(List[intent.Object])?
  Ok(
    [
      ticket
      for row in rows
      if intent.field(row, "owner_active") is true
      if (intent.field(row, "execution_state").require(Str) ?? "") in ["running", "queued", "idle_or_queued"]
      if intent.field(row, "title") is Str
      for ticket in tickets(intent.field(row, "title").require()?)?
    ],
  )
}

## Observe local bridge activity only for verified checkouts.
export proc agent_work(
  data: intent.Object,
  names: List[Str],
  campaigns: Map[Str, intent.Object],
  now: Int,
) [fs, process, env, error] -> Result[Work, Error] {
  let bridge = process.which("pi-subagent-bridge")
  var active: Map[Str, Bool] = {}
  var errors: Map[Str, Str] = {}
  for name in names {
    let failed = "local agent observations unavailable"
    guard let local = checkout.read(data, name, null, now) else {
      errors = errors.set(name, failed)
      continue
    }
    if ! local.valid_origin {
      errors = errors.set(name, failed)
      continue
    }

    guard let tool = bridge else {
      errors = errors.set(name, "pi-subagent-bridge not installed")
      continue
    }
    guard let found = work_tickets(tool, local.directory) else {
      errors = errors.set(name, failed)
      continue
    }
    for campaign in campaigns {
      let repositories = intent.field(campaign.value, "repositories").require(List[Str])?
      if name in repositories and overlaps(campaign_tickets(campaign.value)?, found) {
        active = active.set(campaign.key, true)
      }
    }
  }

  Ok({active: active.keys(), errors})
}
