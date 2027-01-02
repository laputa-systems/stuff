##! Replay recorded Python CLI scenarios against isolated native worlds.
##! Fixture recipes were captured from the retired scenario setup, separately from
##! tools-golden.json.
use fleet.api
use fleet.intent
use ownedpolicy
use tools
use which

const shards = 6

type Object = intent.Object

pure value(row: Object, key: Str) -> Any { intent.field(row, key) }

pure obj(raw: Any) -> Object { raw.require(Object) ?? {} }

type Recipe = {
  name: Str,
  args: List[Str],
  extra_path: List[Str],
  env: Map[Str, Str],
  dirs: Int,
  files: Int,
  links: Int,
  repos: Int,
}

type Tracked = {path: Str, text: Int, mode: Int}

type Repo = {path: Str, tracked: List[Tracked], origins: List[Str]}

type File = {path: Str, text: Int?, base64: Str?, mode: Int}

type Directory = {path: Str, mode: Int}

type Link = {path: Str, target: Str}

type Fixtures = {
  pool: List[Str],
  cases: List[Recipe],
  dirs: List[List[Directory]],
  repos: List[List[Repo]],
  files: List[List[File]],
  links: List[List[Link]],
}

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Expected = {exit: Int, stdout: Str, stderr: Str, loose: Bool}

type Actual = {exit: Int, stdout: Str, stderr: Str}

pure expanded(input: Str, root: Path) -> Str { input.replace("<ROOT>", with: f"{root}") }

proc git(directory: Path, arguments: List[Str]) {
  let ran = run.capture --text --timeout=30s git -C $directory @arguments
  fail f"fixture git failed: {ran.stderr}" unless ran.status.ok
  Ok(())
}

proc setup(root: Path, recipe: Recipe, document: Fixtures) {
  root.mkdir()
  let pool = document.pool
  for row in document.dirs[recipe.dirs] {
    let directory = root / row.path
    directory.mkdir()
    directory.chmod(row.mode)
  }

  (root / "gitconfig").write("[user]\n\tname = T\n\temail = t@example.invalid\n")
  env ({
    HOME: f"{root / "home"}",
    GIT_CONFIG_GLOBAL: f"{root / "gitconfig"}",
    GIT_CONFIG_NOSYSTEM: "1",
    GIT_AUTHOR_DATE: "2026-01-01T00:00:00Z",
    GIT_COMMITTER_DATE: "2026-01-01T00:00:00Z",
    GIT_TERMINAL_PROMPT: "0",
  }) {
    for repo in document.repos[recipe.repos] {
      let directory = root / repo.path
      git(directory, ["init", "--initial-branch=main"])
      for file in repo.tracked {
        let dest = directory / file.path
        dest.parent().mkdir()
        dest.write(expanded(pool[file.text], root), mode: file.mode)
      }

      git(directory, ["add", "-A"])
      git(directory, ["commit", "-m", "initial"])
      for position, origin in repo.origins {
        if position == 0 {
          git(directory, ["remote", "add", "origin", origin])
        } else {
          git(directory, ["remote", "set-url", "--add", "origin", origin])
        }
      }
    }
  }
  for item in document.files[recipe.files] {
    let dest = root / item.path
    dest.parent().mkdir()
    if let data = item.base64 {
      dest.write(data.base64_decode()?, mode: item.mode)
    } else {
      guard let id = item.text else { fail f"missing contents for {dest}" }
      dest.write(expanded(pool[id], root), mode: item.mode)
    }
  }

  for item in document.links[recipe.links] {
    let dest = root / item.path
    dest.parent().mkdir()
    dest.symlink(to: fp"{expanded(item.target, root)}")
    # The recorded fingerprints hold Linux's fixed link mode; macOS applies the umask to a new link.
    if fs.stat(dest)?.mode % 4096 != 0o777 { dest.chmod(0o777, follow_symlinks: false) }
  }

  # Symlink fingerprints include absolute target text, so restore them for this temp root.
  let manifest = root / "home/.local/state/sync/dl-owned.verified.json"
  if manifest.is_file() ?? false {
    let source = manifest.read_text()?
    if let Ok(decoded) = codec.decode("json", source) {
      let doc = obj(decoded)
      if let Ok(entries) = value(doc, "entries").require(Object) {
        var updated = entries
        var changed = false
        for entry in entries {
          let file = fp"{entry.key}"
          let record = obj(entry.value)
          if (file.is_symlink() ?? false) and value(record, "kind") == "F" and "fingerprint" in record {
            let target = file.readlink()?
            let digest = hash.sha256(bytes.from_text(f"L . 777 {target}\n")).hex()
            updated = updated.set(entry.key, record.set("fingerprint", digest))
            changed = true
          }
        }

        if changed { manifest.write(codec.encode("json", doc.set("entries", updated))?) }
      }
    }
  }

  Ok(())
}

pure loose_mask(input: Str) -> Str { rx"(cannot read [^\n]*?: ).*".replace(input, with: r"${1}<detail>") }

proc compare(golden: Map[Str, Expected], name: Str, actual: Actual) -> Result[Str?, Error] {
  let expected = golden.get(name)?
  let status = actual.exit == expected.exit
  let {stdout, stderr, ..} = actual
  let {stdout: want_out, stderr: want_err, loose, ..} = expected
  let out_ok = if loose { loose_mask(stdout) == loose_mask(want_out) } else { stdout == want_out }
  let err_ok = if loose {
    loose_mask(stderr) == loose_mask(want_err) or (stderr.starts_with("repomod:") and want_err.starts_with("repomod:"))
  } else {
    stderr == want_err
  }
  return Ok(null) when status and out_ok and err_ok
  Ok(
    f"{name}: expected exit {expected.exit}, stdout {codec.encode("json", want_out)?}, stderr {codec.encode("json", want_err)?}; got exit {actual.exit}, stdout {codec.encode("json", stdout)?}, stderr {codec.encode("json", stderr)?}",
  )
}

# Keep command boundaries for successful text/JSON paths and error streams.
pure command_scenario(name: Str) -> Bool {
  name in [
    "which-unknown", "which-manifest-valid", "coverage-base", "coverage-all-covered", "coverage-installer-absent",
    "policy-error-syntax-which", "policy-error-syntax-coverage", "catalog-error-absent-coverage", "catalog-error-absent-which",
    "which-uncatalogued", "which-shadowed", "which-unmanaged-only", "which-alt-launcher-dir", "which-noise-candidates", "which-xdg-state",
  ]
}

# The other scenarios exercise the same loaders, decisions and renderers in process.
# Exit and stream wiring is proven by the retained command scenarios, not by this adapter.
proc direct(root: Path, recipe: Recipe, machine: Bool) -> Result[Actual] {
  let catalog = root / "fleet/catalog.toml"
  let result = try {
    let data = api.load_catalog(catalog)?
    let policy = ownedpolicy.load(catalog.parent() / "policy/owned-tools.toml")?
    if recipe.args[1] == "which" {
      let report = which.resolve(data, policy, recipe.args[2])?
      let output = if machine { which.render_json(report) } else { which.render_text(report).join("\n") }
      Actual(exit: if report.status == "owned" { 0 } else { 1 }, stdout: output + "\n", stderr: "")
    } else {
      let found = tools.installed(data, policy)?
      let rows = tools.coverage(data, policy, found.repositories)?
      let output = if machine {
        tools.coverage_json(rows) + "\n"
      } else {
        var lines = [f"{row.repository}: {row.state}: {row.detail}" for row in rows]
        if let problem = found.problem { lines += [f"installer inventory unavailable: {problem}"] }
        if lines.is_empty() { "" } else { lines.join("\n") + "\n" }
      }
      Actual(exit: if found.problem == null and tools.all_covered(rows) { 0 } else { 1 }, stdout: output, stderr: "")
    }
  }
  match result {
    Ok(actual) => Ok(actual)
    Err(problem) => Ok(Actual(exit: 2, stdout: "", stderr: f"repomod: {problem.message}\n"))
  }
}

proc replay_shard(ctx: Ctx, shard: Int) {
  let {document, golden} = corpus(ctx)?
  let entry = ctx.core_dir / "repomod/cli.xsh"
  let failures: List[Str] = collect {
    for recipe in document.cases {
      # Recipes with the same files land in one shard, so identical read-only worlds
      # can be shared without concurrent tests or setup overwriting another world.
      continue unless recipe.files % shards == shard
      let name = recipe.name
      let root = ctx.temp_root / f"fixture-{recipe.dirs}-{recipe.files}-{recipe.links}-{recipe.repos}/w"
      if ! (root.exists() ?? false) { setup(root, recipe, document) }
      let home = root / "home"
      let work = root / "work"
      let bin = home / ".local/bin"
      let extra = [
        item.replace(r"{root}", with: f"{root}")
          .replace(r"{home}", with: f"{home}")
          .replace(r"{bin}", with: f"{bin}")
        for item in recipe.extra_path
      ]
      let path_value = [@extra, "/usr/bin", "/bin", "/usr/sbin", "/sbin", f"{ctx.xsh_bin.parent()}"].join(":")
      let vars: Map[Str, Str] = {
        HOME: f"{home}",
        PATH: path_value,
        REPOMOD_ROOT: f"{work}",
        REPOMOD_CATALOG: f"{root / "fleet/catalog.toml"}",
        GIT_CONFIG_GLOBAL: f"{root / "gitconfig"}",
        GIT_CONFIG_NOSYSTEM: "1",
        GIT_TERMINAL_PROMPT: "0",
        GIT_AUTHOR_DATE: "2026-01-01T00:00:00Z",
        GIT_COMMITTER_DATE: "2026-01-01T00:00:00Z",
        XDG_STATE_HOME: "",
        LANG: "C.UTF-8",
      }
      var overlay = vars
      for item in recipe.env { overlay = overlay.set(item.key, expanded(item.value, root)) }
      let base_args = recipe.args
      let names = if name + "-json" in golden { [name, name + "-json"] } else { [name] }
      for variant in names {
        let argv = if variant == name { base_args } else { [@base_args, "--json"] }
        let raw = if command_scenario(name) {
          let ran = env (overlay) { run.capture --text --timeout=120s ${ctx.xsh_bin} $entry @argv }?
          Actual(exit: ran.status.exit_code()?, stdout: ran.stdout, stderr: ran.stderr)
        } else {
          let machine = variant != name or "--json" in base_args
          env (overlay) { direct(root, recipe, machine)? }?
        }
        let actual: Actual = Actual(
          exit: raw.exit,
          stdout: raw.stdout.replace(f"{root}", with: "<ROOT>"),
          stderr: raw.stderr.replace(f"{root}", with: "<ROOT>"),
        )
        if let mismatch = compare(golden, variant, actual)? { yield mismatch }
      }
    }
  }
  fail failures.join("\n") unless failures.is_empty()
}

type Corpus = {document: Fixtures, golden: Map[Str, Expected]}

proc corpus(ctx: Ctx) -> Result[Corpus] {
  let fixtures = ctx.core_dir.parent() / "tests/repomod"
  let document = json.decode((fixtures / "tools-scenarios.json").read_text()?)?.require(Fixtures)?
  let golden = json.decode((fixtures / "tools-golden.json").read_text()?)?.require(Map[Str, Expected])?
  Ok(Corpus(document:, golden:))
}

test recorded_scenarios_cover_the_golden_corpus { |ctx|
  let {document, golden} = corpus(ctx)?
  var seen: Set[Str] = set.empty()
  for recipe in document.cases {
    seen = seen.add(recipe.name)
    if recipe.name + "-json" in golden { seen = seen.add(recipe.name + "-json") }
  }

  assert seen == set.from(golden.keys()), "fixture scenario names differ from golden corpus"
}

test recorded_tools_scenarios_shard_0 { |ctx| replay_shard(ctx, 0) }

test recorded_tools_scenarios_shard_1 { |ctx| replay_shard(ctx, 1) }

test recorded_tools_scenarios_shard_2 { |ctx| replay_shard(ctx, 2) }

test recorded_tools_scenarios_shard_3 { |ctx| replay_shard(ctx, 3) }

test recorded_tools_scenarios_shard_4 { |ctx| replay_shard(ctx, 4) }

test recorded_tools_scenarios_shard_5 { |ctx| replay_shard(ctx, 5) }
