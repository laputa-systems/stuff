##! Stage an Orange application bundle beside its runtime descriptor.

use orange_config
use publication

## Stage an application and its relocated descriptor for one release.
export proc stage(
  root: Path,
  destination: Path,
  release: Str,
  worker_directory: Path,
) -> Result[orange_config.Config, Error] {
  let app = path.absolute(destination)?
  app.parent().mkdir()
  with temporary = fs.tempdir_in(app.parent())? {
    let prepared = fp"{temporary.host_path()?}/output"
    if app.exists()? {
      let _ = fs.copy_tree(app, prepared, overwrite: true)?
    } else {
      prepared.mkdir()
    }
    let result = prepare(root, prepared, release, worker_directory)?
    publication.publish(prepared, app)?
    return Ok(result)
  }?
}

proc prepare(root: Path, app: Path, release: Str, worker_directory: Path) -> Result[orange_config.Config, Error] {
  let bundle = fp"{worker_directory}/bundle"
  let descriptor = fp"{app}/stuff.jsonc"
  let config = orange_config.generate(root, descriptor, release, worker_directory)?
  let main = fp"{config.main}".relative_to(bundle).display()
  let resolved_main = path.absolute(fp"{bundle}/{main}")?
  if main == "" or main.starts_with("..") or resolved_main.display() != path.absolute(fp"{config.main}")?.display() {
    fail "worker main is outside bundle"
  }

  let _ = fs.copy_tree(bundle, fp"{app}/bundle", overwrite: true)?
  let relocated = orange_config.with_main(config, f"./bundle/{main}")
  descriptor.write(orange_config.render_pretty(relocated) + "\n")
  Ok(relocated)
}
