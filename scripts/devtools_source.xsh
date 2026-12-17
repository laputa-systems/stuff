##! Fetch Buildlib by the fleet's approved setup revision without using the registry being built.
use sync_git

type Object = Map[Str, Any]

proc source() -> Result[Path, Error] {
  let policy = codec.read("toml", p"fleet/policy/actions.toml")?.require(Object)?
  let actions = policy.get("actions")?.require(Object)?
  let buildlib = actions.get("laputa-systems/buildlib")?.require(Object)?
  let revision = buildlib.get("sha")?.require(Str)?
  fail "expected a full Buildlib commit id" unless rx"^[a-f0-9]{40}$".matches(revision)
  let base = fp"{e"XDG_DATA_HOME" ?? f"{e"HOME"?}/.local/share"}/stuff-dev"
  base.mkdir()
  let checkout = base / f"buildlib-{revision}"
  let lock = fs.lock(base)?
  defer { fs.unlock(lock) }
  if !(checkout.is_dir() ?? false) {
    let temp = fs.tempdir_in(base)?
    defer { temp.close() }
    let staging = temp.host_path()? / "source"
    staging.mkdir()
    let _ = sync_git.git(staging, ["init", "-q"])?
    let _ = sync_git.git(staging, ["fetch", "-q", "--depth", "1", "https://github.com/laputa-systems/buildlib", revision])?
    let _ = sync_git.git(staging, ["checkout", "-q", "--detach", revision])?
    staging.rename(to: checkout, overwrite: false)
  }
  let modules = checkout / "src/buildlib/xsh"
  fail f"unexpected Buildlib checkout at {checkout}" unless sync_git.head(checkout)? == revision and (modules / "tool_install.xsh").is_file()
  fail f"modified Buildlib sources in {checkout}" unless sync_git.git(checkout, ["status", "--porcelain", "--untracked-files=all", "--", "src/buildlib/xsh"])?.is_empty()
  Ok(modules)
}

print (source()?)
