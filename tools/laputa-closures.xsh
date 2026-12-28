##! Resolve installed packages with Laputa's own PM and profile loader.
use pm.catalog
use pm.graph
use pm.types
use system.profile

proc resolve(packages: types.PackageCatalog, name: Str) [fs, error] -> Result[Map[Str, List[Str]], Error] {
  let plan = profile.load_system_profile(name, packages.root / "profiles")?
  let installed = graph.runtime_closure(packages, profile.runtime_roots(plan, "x86_64") + [plan.kernel_package])?
  let recipes = catalog.package_map(packages)
  var sources: Map[Str, List[Str]] = {"laputa-systems/laputa": [name]}
  for key in installed {
    let providers: List[Str] = collect {
      if key == "xsh" { yield "laputa-systems/xsh" }
      for input in recipes[key].upstream_sources {
        let path = input.source.display().split("/")
        continue unless path.len() >= 6 and path[0] == "https:" and path[2] == "github.com"
        continue unless path[3] in ["laputa-systems", "joshuarli"]
        yield f"{path[3]}/{path[4]}"
      }
    }
    for provider in providers {
      let keys = sources.get(provider) ?? []
      if key not in keys { sources[provider] = keys + [key] }
    }
  }
  sources
}

cli main(root: Path) [fs, env, process, error] {
  let revision = run.text git -C $root rev-parse HEAD
  let changes = run.text git -C $root status --porcelain -- profiles packages pm system
  fail "Laputa profiles, packages and PM must match HEAD" unless changes.trim() == ""
  let packages = catalog.load_for_target(root, .X86_64LinuxMusl)?
  let desktop = resolve(packages, "qemu-workstation")?
  let server = resolve(packages, "qemu-maintained")?
  print (codec.encode("json", {revision: revision.trim(), desktop, server})?)
}
