##! Verify local Cloud prerequisites and selected tracked usr instructions; execute none of them.

const git_sha = rx"^[0-9a-f]{40}$"
const skill_name = rx"^[a-z0-9]+(-[a-z0-9]+)*$"
const command_name = rx"^[a-zA-Z0-9][a-zA-Z0-9_.+-]*$"

proc git(root: Path, args: List[Str]) -> Result[Bytes] {
  let result = run.capture --bytes --timeout=15s /usr/bin/env -i PATH=/usr/bin:/bin HOME=/nonexistent LC_ALL=C \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 \
    GIT_ALLOW_PROTOCOL="" GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 /usr/bin/git --no-pager --literal-pathspecs -C \
    $root -c core.fsmonitor=false -c core.hooksPath=/dev/null @args
  fail "local Git plumbing did not verify the input" unless result.status.ok
  Ok(result.stdout)
}

proc checked_root(root: Path) -> Result[Path] {
  let real = root.resolve()?
  let marker = fp"{real}/.git"
  fail "expected a normal local Git checkout" unless (fs.stat(marker)?).kind == "dir"
  for item in fs.children(fp"{marker}/objects/pack")? {
    fail "promisor objects are not supported" when item.name.ends_with(".promisor")
  }

  Ok(real)
}

proc pinned(root: Path, sha: Str, relative: Str) -> Result[Bytes] {
  let entry = git(root, ["ls-tree", sha, "--", relative])?.utf8()?.trim().split("\t")
  fail f"not a tracked regular file: {relative}" unless entry.len() == 2 and entry[1] == relative
  let metadata = entry[0].split(" ")
  fail f"not a tracked regular blob: {relative}" unless metadata.len() == 3 and metadata[0] in ["100644", "100755"] and metadata[1] == "blob" and git_sha.matches(
    metadata[2],
  )
  var candidate = root
  let parts = relative.split("/")
  for piece in parts[..parts.len() - 1] {
    candidate = fp"{candidate}/{piece}"
    fail f"not an ordinary directory: {candidate}" unless (fs.stat(candidate)?).kind == "dir"
  }

  candidate = fp"{candidate}/{parts[-1]}"
  let info = fs.stat(candidate)?
  fail f"not a bounded regular file: {candidate}" unless info.kind == "file" and info.size <= 1048576
  let bytes_on_disk = candidate.read_bytes()?
  let blob_size = git(root, ["cat-file", "-s", metadata[2]])?.utf8()?.trim().parse_uint() ?? -1
  fail f"tracked blob size disagrees: {relative}" unless blob_size == bytes_on_disk.len()
  let recorded = git(root, ["cat-file", "blob", metadata[2]])?
  fail f"tracked bytes changed: {relative}" unless recorded == bytes_on_disk
  Ok(bytes_on_disk)
}

type Asset = {name: Str, state: Str}

type Pin = {size: Int, sha256: Str}

type LockedTool = {assets: Map[Str, Pin]}

type Lock = {schema: Int, tools: Map[Str, LockedTool]}

proc locked_assets(data: Bytes, target: Str, locked: List[Str], assets: List[Str]) -> Result[List[Asset]] {
  let decoded = json.decode(data as Str)?.require(Lock)?
  fail "unsupported tool lock schema" unless decoded.schema == 1
  var local_assets: Map[Str] = {}
  for spec in assets {
    let parts = spec.split("=")
    fail "asset must be a unique TOOL=/absolute/path for a selected locked tool" unless parts.len() == 2 and parts[0] in locked and parts[1].starts_with(
      "/",
    ) and ! (local_assets.get(parts[0]) is Ok(_))
    local_assets = local_assets.set(parts[0], parts[1])
  }

  var results: List[Asset] = []
  for name in locked {
    fail "invalid locked tool name" unless command_name.matches(name)
    let tool = decoded.tools.get(name)?
    let pin = tool.assets.get(target)?
    let {size, sha256: sha, ..} = pin
    let supplied = local_assets.get(name)
    var state = "unverified"
    if let Ok(asset) = supplied {
      let input = fp"{asset}"
      if ! (input.exists() or (input.is_symlink() ?? false)) {
        state = "missing"
      } else {
        let info = fs.stat(input)?
        fail f"not a regular archive: {asset}" unless info.kind == "file"
        fail f"archive does not match size pin: {name}" unless info.size == size
        fail f"archive over local verification limit (128 MiB): {name}" when size > 134217728
        fail f"archive does not match sha256 pin: {name}" unless hash.sha256(input.read_bytes()?).hex() == sha
        state = "verified"
      }
    }

    results = [@results, {name, state}]
  }

  Ok(results)
}

cli main(
  usr: Path,
  usr_rev: Str,
  skills: List[Str] = [],
  require_bins: List[Str] = [],
  print_skills = false,
  stuff = p".",
  target = "x86_64-unknown-linux-musl",
  locked: List[Str] = [],
  assets: List[Str] = [],
) [fs, process, env, error, io] with {
  name: "cloud-preflight",
  help: "Verify pinned usr instructions and observe PATH; no installation or skill execution.",
} {
  fail "usr revision must be a full lower-case Git SHA" unless git_sha.matches(usr_rev)
  let root = checked_root(usr)?
  fail "usr checkout does not match requested revision" unless git(root, ["rev-parse", "--verify", "HEAD^{commit}"])?.utf8()?.trim() == usr_rev
  var selected = []
  for name in skills {
    fail f"invalid skill name: {name}" unless skill_name.matches(name)
    let relative = f"dotfiles/base/.agents/skills/{name}/SKILL.md"
    let data = pinned(root, usr_rev, relative)?
    selected = [
      @selected,
      {
        name,
        path: f"{root}/{relative}",
        sha256: hash.sha256(data).hex(),
        instructions: if print_skills { data as Str } else { null },
      },
    ]
  }

  var binaries = []
  for name in require_bins {
    fail f"invalid command name: {name}" unless command_name.matches(name)
    let found = process.which(name)
    binaries = [@binaries, {name, state: if found is Ok(_) { "unverified" } else { "missing" }}]
  }

  fail "assets require a selected locked tool" when ! assets.is_empty() and locked.is_empty()
  let stuff_root = checked_root(stuff)?
  let stuff_revision = git(stuff_root, ["rev-parse", "--verify", "HEAD^{commit}"])?.utf8()?.trim()
  let lock = if locked.is_empty() { null } else { pinned(stuff_root, stuff_revision, ".github/tools.lock.json")? }
  let archives = if lock == null { [] } else { locked_assets(lock, target, locked, assets)? }
  let lock_sha256 = if lock == null { null } else { hash.sha256(lock).hex() }
  let host_linux = (p"/proc/sys/kernel/ostype".read_text() ?? "").trim() == "Linux"
  fail "usr checkout moved during preflight" unless git(root, ["rev-parse", "--verify", "HEAD^{commit}"])?.utf8()?.trim() == usr_rev
  fail "Stuff checkout moved during preflight" unless git(stuff_root, ["rev-parse", "--verify", "HEAD^{commit}"])?.utf8()?.trim() == stuff_revision
  let executed_commands: List[Str] = []
  print (codec.encode(
    "json",
    {
      schema: 1,
      usr_revision: usr_rev,
      selected_skills: selected,
      binaries,
      stuff_revision,
      lock_sha256,
      host_linux,
      target,
      archives,
      executed_commands,
    },
  )?)
}
