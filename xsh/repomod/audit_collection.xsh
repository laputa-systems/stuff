##! Collect audit dependency candidates and report vulnerability findings.
use audit_cache as cache
use audit_cargo as cargo
use audit_latest as latest
use audit_manifests as manifests
use audit_vulns as vulns
use casefold
use finding
use fleet.intent

## Locked direct dependencies and operational problems from their collection.
export type Collection = {locked: List[latest.LockedDependency], findings: List[finding.Finding]}

pure earlier(a: latest.LockedDependency, b: latest.LockedDependency) -> Bool {
  return a.ecosystem < b.ecosystem when a.ecosystem != b.ecosystem
  let left = casefold.fold(a.name)
  let right = casefold.fold(b.name)
  return left < right when left != right
  a.locked < b.locked
}

pure ordered(rows: List[latest.LockedDependency]) -> List[latest.LockedDependency] {
  var sorted: List[latest.LockedDependency] = []
  for row in rows {
    var index = 0
    while index < sorted.len() and ! earlier(row, sorted[index]) { index += 1 }
    sorted = [@sorted[..index], row, @sorted[index..]]
  }

  sorted
}

## Convert resolved advisories to ordered policy findings.
export pure vulnerability_findings(
  repository: Str,
  candidates: List[latest.LockedDependency],
  results: List[vulns.Row],
) -> List[finding.Finding] {
  var seen: Set[Str] = set.from([])
  let sorted = ordered(candidates)
  collect {
    for item in sorted {
      var advisories = []
      for result in results {
        if result.candidate.ecosystem == item.ecosystem and result.candidate.name == item.name and result.candidate.locked == item.locked {
          advisories = result.advisories
        }
      }

      for advisory in advisories {
        let identifier = intent.field(advisory, "id").require(Str) ?? "unknown"
        var name = item.name
        if item.ecosystem == "crates" and identifier != "" and identifier != "unknown" {
          let normalized = manifests.normalize_rust(item.name)
          let key = f"{normalized}\0{item.locked}\0{identifier}"
          continue when key in seen
          seen = seen.add(key)
          for candidate in sorted {
            if candidate.ecosystem == "crates" and candidate.direct and candidate.locked == item.locked and manifests.normalize_rust(candidate.name) == normalized {
              name = candidate.name
              break
            }
          }
        }
        let summary = intent.field(advisory, "summary").require(Str) ?? ""
        let detail = if summary == "" { "" } else { " " + summary }
        let message = f"{item.ecosystem}:{name} {item.locked} has {identifier}{detail}"
        yield finding.finding(repository, "audit-vuln", null, message)
      }
    }
  }
}

## Resolve candidates with an audit-cache session; observations inject offline test replies.
export proc check_candidates(
  repository: Str,
  collection: Collection,
  candidates: List[latest.LockedDependency],
  cache_path: Path,
  now: Float,
  observations: List[Any]? = null,
) [fs, net, error] -> Result[List[finding.Finding], Error] {
  return Ok([{...item, rule: "audit-vuln"} for item in collection.findings]) unless collection.findings.is_empty()
  return Ok([]) when candidates.is_empty()
  let requests = [
    vulns.Candidate(ecosystem: item.ecosystem, name: item.name, locked: item.locked)
    for item in candidates
  ]
  let session = cache.begin(cache_path)
  let queried = vulns.resolve(requests, false, false, session.working, now, observations)
  var problems: List[finding.Finding] = []
  let resolved = if let Ok(value) = queried {
    value
  } else {
    if let Err(problem) = queried {
      problems += [finding.finding(repository, "audit-vuln", null, problem.message, "operational")]
    }

    vulns.resolve(requests, true, false, session.working, now, null)?
  }
  # The Python audit cache treats cache write failures as best effort.
  let _ = cache.commit(cache_path, session.original, resolved.cache)
  Ok(problems + vulnerability_findings(repository, candidates, resolved.results))
}

proc has_ecosystem(root: Path, tags: List[Str], manifest: Str, names: List[Str]) -> Result[Bool, Error] {
  Ok(! [name for name in names if name in tags].is_empty() or (root / manifest).kind()? == "file")
}

pure locked(
  ecosystem: Str,
  name: Str,
  version: Str,
  direct: Bool,
  policy: latest.ReleasePolicy? = null,
) -> latest.LockedDependency {
  {ecosystem, name, locked: version, direct, release_policy: policy}
}

## Collect direct lock entries and manifest or lockfile errors.
export proc collect_locked(root: Path, repository: Str, tags: List[Str]) [fs, error] -> Result[Collection, Error] {
  var rows: List[latest.LockedDependency] = []
  var findings: List[finding.Finding] = []
  if has_ecosystem(root, tags, "pyproject.toml", ["python"]) {
    let direct = manifests.python_direct(root)?
    if let problem = direct.error {
      findings += [
        finding.finding(
          repository,
          "audit-lock",
          "pyproject.toml",
          f"pyproject.toml is invalid TOML: {problem}",
          "operational",
        ),
      ]
    } else {
      var names: Set[Str] = set.from([])
      for spec in direct.specs { if let name = manifests.pep508_name(spec) { names = names.add(name) } }
      let versions = manifests.read_locked(root / "uv.lock", "pypi")?
      if let problem = versions.error {
        findings += [
          finding.finding(repository, "audit-lock", "uv.lock", f"uv.lock is invalid TOML: {problem}", "operational"),
        ]
      }

      for name in intent.sorted(names.to_list()) {
        if let Ok(values) = versions.versions.get(name) {
          if ! values.is_empty() { rows += [locked("pypi", name, values[0], true)] }
        }
      }
    }
  }

  if has_ecosystem(root, tags, "package.json", ["typescript", "javascript"]) {
    var seen: Set[Str] = set.from([])
    for project in manifests.js_project_roots(root)? {
      let dependencies = manifests.js_direct(project)?
      let all_versions = manifests.pnpm_all(project)?
      if let problem = all_versions.error {
        let path = project / "pnpm-lock.yaml"
        let file = f"{path.relative_to(root)}"
        findings += [
          finding.finding(repository, "audit-lock", file, f"pnpm lockfile is unreadable: {problem}", "operational"),
        ]
      }

      let versions = manifests.pnpm_locked(project)?
      for name in intent.sorted(dependencies.keys()) {
        let key = casefold.fold(name)
        continue when key in seen
        seen = seen.add(key)
        var version = null
        if let Ok(value) = versions.get(name) { version = value }
        if version == null {
          let raw = dependencies[name].trim()
          let spec = if raw.starts_with("v") { raw[1..] } else { raw }
          if ! rx"^[0-9]+\.[0-9]+\.[0-9]+[^ ]*$".find(spec).is_empty() { version = spec }
        }

        if let value = version {
          rows += [locked("npm", name, value, true, manifests.js_release_policy(root, project)?)]
        }
      }
    }
  }

  if has_ecosystem(root, tags, "Cargo.toml", ["rust"]) {
    let direct = cargo.direct(root)?
    for problem in direct.problems {
      findings += [
        finding.finding(
          repository,
          "audit-lock",
          problem.split(":")[0],
          f"Cargo manifest is unreadable: {problem}",
          "operational",
        ),
      ]
    }

    let versions = manifests.read_locked(root / "Cargo.lock", "cargo")?
    if let problem = versions.error {
      findings += [
        finding.finding(repository, "audit-lock", "Cargo.lock", f"Cargo.lock is invalid TOML: {problem}", "operational"),
      ]
    }

    var seen: Set[Str] = set.from([])
    for dep in direct.dependencies {
      continue when dep.has_path and cargo.relative_crate(root, dep.manifest, dep.path_value)
      let key = manifests.normalize_rust(dep.name)
      continue when key in seen
      seen = seen.add(key)
      let candidates = versions.versions.get(key) ?? []
      continue when candidates.is_empty()
      var version = candidates[0]
      if candidates.len() > 1 {
        for value in candidates {
          if cargo.req_satisfies(dep.version_req, value) {
            version = value
            break
          }
        }
      }

      rows += [locked("crates", dep.name, version, true)]
    }
  }

  if has_ecosystem(root, tags, "go.mod", ["go"]) {
    let req = manifests.go_requirements(root)?
    for name in intent.sorted(req.versions.keys()) {
      rows += [locked("go", name, req.versions[name], req.direct.get(name) ?? true)]
    }
  }

  Ok({locked: rows, findings})
}

pure add_candidates(
  rows: List[latest.LockedDependency],
  ecosystem: Str,
  names: List[Str],
  versions: Map[Str, List[Str]],
  excluded: Set[Str],
) -> List[latest.LockedDependency] {
  var result = rows
  var seen = set.from([f"{item.ecosystem}\0{casefold.fold(item.name)}\0{item.locked}" for item in rows])
  for name in names {
    continue when manifests.normalize_rust(name) in excluded
    for version in versions.get(name) ?? [] {
      let key = f"{ecosystem}\0{casefold.fold(name)}\0{version}"
      continue when key in seen
      seen = seen.add(key)
      result += [locked(ecosystem, name, version, false)]
    }
  }

  result
}

## Include transitive lock entries in source order, deduplicated by ecosystem, name and version.
export proc collect_vuln_candidates(
  root: Path,
  tags: List[Str],
  direct_locked: List[latest.LockedDependency],
) [fs, error] -> Result[List[latest.LockedDependency], Error] {
  var rows = direct_locked
  let none: Set[Str] = set.from([])
  if has_ecosystem(root, tags, "uv.lock", ["python"]) {
    let versions = manifests.read_locked(root / "uv.lock", "pypi")?
    rows = add_candidates(rows, "pypi", versions.order, versions.versions, none)
  }

  if has_ecosystem(root, tags, "Cargo.lock", ["rust"]) {
    let versions = manifests.read_locked(root / "Cargo.lock", "cargo")?
    rows = add_candidates(rows, "crates", versions.order, versions.versions, cargo.local_package_names(root)?)
  }

  if has_ecosystem(root, tags, "go.mod", ["go"]) {
    let req = manifests.go_requirements(root)?
    var versions: Map[Str, List[Str]] = {}
    for name in req.order { versions = versions.set(name, [req.versions[name]]) }
    rows = add_candidates(rows, "go", req.order, versions, none)
  }

  if has_ecosystem(root, tags, "package.json", ["typescript", "javascript"]) {
    for project in manifests.js_project_roots(root)? {
      let versions = manifests.pnpm_all(project)?
      rows = add_candidates(rows, "npm", versions.order, versions.versions, none)
    }
  }

  Ok(rows)
}

## Check the complete vulnerability surface, optionally injecting offline lookup results.
export proc vuln_check(
  root: Path,
  repository: Str,
  tags: List[Str],
  cache_path: Path,
  now: Float,
  observations: List[Any]? = null,
) [fs, net, error] -> Result[List[finding.Finding], Error] {
  let collection = collect_locked(root, repository, tags)?
  return Ok([{...item, rule: "audit-vuln"} for item in collection.findings]) unless collection.findings.is_empty()
  let candidates = collect_vuln_candidates(root, tags, collection.locked)?
  check_candidates(repository, collection, candidates, cache_path, now, observations)
}
