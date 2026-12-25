##! Replay the protected decision changes against a disposable archive of HEAD.
use mutations

cli main(shard = "all") [fs, process, env, time, error, io] with {
  name: "repomod-mutants",
  help: "Replay the native mutation controls for HEAD, optionally selecting --shard NAME.",
} {
  let selected = [item for item in mutations.changes if shard == "all" or item.shard == shard]
  fail f"unknown mutation shard: {shard}" when selected.is_empty()
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let directory = tmp.host_path()?
  let archive = directory / "source.tar"
  let packed = run.capture --text git archive -o $archive HEAD xsh xsht-config.ini fleet \
    crates/stuff-worker/scripts ":(exclude)fleet/dependencies" ":(exclude)fleet/loc"
  fail packed.stderr unless packed.status.ok
  for item in selected {
    let root = directory / item.shard
    root.mkdir()
    let unpacked = run.capture --text tar -xf $archive -C $root
    fail unpacked.stderr unless unpacked.status.ok
    cd (root) { mutations.trial(item) }
  }
}
