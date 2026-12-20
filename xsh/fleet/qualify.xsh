##! Qualify the read-only fleet commands from one XSH runtime. Run it from a frozen checkout
##! root, with REPOMOD_ROOT naming a frozen workspace and without network access. It checks the
##! conformance fixture, then `brief`, `show` and `ready` with empty and known observation
##! caches, cold and warm. It writes only below `--output`.

use intent

type Format = {suffix: Str, flags: List[Str]}

const fixture_path = p"tests/repomod/fleet-conformance.json"
const known_repository = "laputa-systems/stuff"
const known_head = "0123456789abcdef0123456789abcdef01234567"
const seeded_at = 1767225600
const formats: List[Format] = [{suffix: "text", flags: []}, {suffix: "json", flags: ["--json"]}]
const timestamp = rx"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([.][0-9]+)?(Z|[+]00:00)"
const observations = rx"\x22observations\x22:\[[^\]]*\]"
const age = rx"age_seconds\x22: ?[0-9]+"
const cached_age = rx"cached [0-9]+[smhd] "
const snapshot = rx"\x22snapshot_id\x22:\x22sha256:[0-9a-f]+\x22"

pure stable(output: Str) -> Str {
  let dated = timestamp.replace(output, with: "TIME")
  let listed = observations.replace(dated, with: "\"observations\":[]")
  let aged = cached_age.replace(age.replace(listed, with: "age_seconds\":0"), with: "cached AGE ")
  snapshot.replace(aged, with: "\"snapshot_id\":\"ID\"")
}

proc projection(runtime: Path, fixture: intent.Object, scratch: Path) -> Result[Str] {
  scratch.write_atomic(codec.encode("json", fixture)?)
  let driver = run.capture --text --timeout=60s $runtime xsh/fleet/conformance_driver.xsh < $scratch
  fail f"conformance driver failed: {driver.stderr}" unless driver.status.ok
  let results = intent.object_at(codec.decode("json", driver.stdout)?.require()?, "results")?
  let ready = intent.field(intent.object_at(results, "ready")?, "items").require(List[intent.Object])?
  let blockers = intent.field(intent.object_at(results, "blockers")?, "items").require(List[intent.Object])?
  var reasons: intent.Object = {}
  for row in blockers {
    reasons = reasons.set(intent.field(row, "id").require()?, intent.field(row, "reasons"))
  }

  let brief = intent.object_at(results, "brief")?
  let ids = [intent.field(row, "id").require(Str)? for row in ready]
  let projected: intent.Object = {brief, ready: ids, blockers: reasons}
  Ok(codec.encode("json", projected)?)
}

## Compare the fixture's expected brief, ready IDs and blockers, and require that one changed
## blocker reference, with every count unchanged, is reported as a difference.
proc conformance(runtime: Path, output: Path) {
  let fixture = codec.decode("json", fixture_path.read_text()?)?.require(intent.Object)?
  let expected = codec.encode("json", intent.object_at(fixture, "expected")?)?
  let scratch = fp"{output}/fixture.json"
  let observed = projection(runtime, fixture, scratch)?
  fail "conformance projection differs from the fixture" unless observed == expected
  print "conformance: brief, ready IDs and blocker codes and references match"

  let desired = intent.object_at(fixture, "intent")?
  let campaigns = intent.object_at(desired, "campaigns")?
  let changed = intent.object_at(campaigns, "accept")?.set("environment", "other-device")
  let mutated = fixture.set("intent", desired.set("campaigns", campaigns.set("accept", changed)))
  let drifted = projection(runtime, mutated, scratch)?
  fail "a changed blocker reference was not detected" when drifted == expected
  print "negative control: a changed blocker reference differs"
}

proc seed(cache: Path) {
  let directory = fp"{cache}/repomod"
  directory.mkdir()
  let remote: intent.Object = {
    repository: known_repository,
    default_branch: "main",
    sha: known_head,
    archived: false,
    error: null,
    parent: null,
    parent_branch: null,
    parent_sha: null,
    private: false,
    committed_at: "2026-01-01T00:00:00Z",
  }
  let metadata: intent.Object = {[known_repository]: {fetched_at: seeded_at, remote}}
  let checks: intent.Object = {
    [f"{known_repository}@{known_head}"]: {
      default_branch: "main",
      sha: known_head,
      state: "passed",
      checks: [],
      fetched_at: seeded_at,
    },
  }
  fp"{directory}/fleet-metadata-v1.json".write_atomic(codec.encode("json", {version: 1, entries: metadata})?)
  fp"{directory}/ci.json".write_atomic(codec.encode("json", {version: 1, entries: checks})?)
}

proc digests(directory: Path) -> Result[Map[Str, Str]] {
  var found: Map[Str, Str] = {}
  for file in fs.children(fp"{directory}/repomod")? {
    found = found.set(file.name, hash.sha256(file.path.read_bytes()?).hex())
  }

  Ok(found)
}

proc fleet(runtime: Path, cache: Path, args: List[Str]) -> Result[Str] {
  let result = run.capture --text --timeout=120s XDG_CACHE_HOME=$cache GITHUB_API_URL="" $runtime xsh/fleet/cli.xsh \
    @args
  fail f"fleet {args.join(" ")} failed: {result.stderr}" unless result.status.exited_with(0)
  Ok(result.stdout)
}

proc reported_head(shown: Path) -> Result[Str?] {
  let body = codec.decode("json", shown.read_text()?)?.require(intent.Object)?
  let repositories = intent.object_at(intent.object_at(body, "results")?, "repositories")?
  for row in intent.field(repositories, "items").require(List[intent.Object])? {
    if intent.field(row, "id").require(Str)? == known_repository {
      return Ok(intent.field(row, "head").require()?)
    }
  }

  fail f"{shown.name} does not list {known_repository}"
}

proc reads(runtime: Path, output: Path) {
  let empty = fp"{output}/cache-empty"
  let known = fp"{output}/cache-known"
  fp"{empty}/repomod".mkdir()
  seed(known)
  let seeded = digests(known)?
  for {name, cache} in [{name: "empty", cache: empty}, {name: "known", cache: known}] {
    for command in ["brief", "show", "ready"] {
      for {suffix, flags} in formats {
        let args = [command, "--freshness", "offline", @flags]
        let cold = fleet(runtime, cache, args)?
        let warm = fleet(runtime, cache, args)?
        let label = f"{name}-{command}.{suffix}"
        fail f"{label}: the warm repeat differs" unless stable(warm) == stable(cold)
        fp"{output}/{label}".write_atomic(cold)
        let digest = hash.sha256(bytes.from_text(stable(cold))).hex()
        print f"{label}: exit 0, warm repeat identical, sha256 {digest}"
      }
    }
  }

  fail "the known cache was not observed" unless reported_head(fp"{output}/known-show.json")? == known_head
  fail "the empty cache reported a head" unless reported_head(fp"{output}/empty-show.json")? == null
  fail "a read changed the known observation cache" unless digests(known)? == seeded
  fail "a read wrote into the empty observation cache" unless digests(empty)?.keys().is_empty()
  print "observation caches: known head observed, neither cache changed"
}

cli main(runtime: Path, output: Path) [fs, process, env, time, error, io] with {
  name: "qualify",
  help: "Qualify read-only fleet commands from one XSH runtime.",
} {
  output.mkdir()
  conformance(runtime, output)
  reads(runtime, output)
  print "qualification: passed"
}
