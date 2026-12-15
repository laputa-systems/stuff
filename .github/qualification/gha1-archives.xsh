use tool_cache
use tool_install

proc from_archive(url: Str, size: Int, dest: Path) -> Result[Unit, Error] {
  let root = Path(env.get_or("GHA_ARCHIVES", "")?)
  let cached = fp"{root}/{dest.name()}"
  let info = fs.stat(cached)?
  if info.kind != "file" or info.size != size {
    return Err(error.failure("missing or incorrectly sized locked archive"))
  }
  let _ = fs.copy_file(cached, dest, reflink: "never", mode: 0o600)?
  Ok()
}

cli main(...args: List[Str]) {
  let lock = Path(args[0])
  let target = args[1]
  if args[2] == "plan" {
    for result in tool_cache.installation_plans(lock, ["cpython", "git", "kache"], target)? {
      let plan = result?
      let assets = [plan.primary] + (if let engine = plan.engine { [engine] } else { [] })
      for asset in assets {
        print f"{asset.name} {asset.sha256} {asset.size} {asset.url}"
      }
    }
  } else {
    tool_install.install_command(["tools", "install", "cpython", "git", "kache", "--lock", args[0], "--cache", args[2], "--target", target], from_archive)?
  }

}
