##! Compare the pinned Darwin consumer with Linux and prove failures propagate.
const target = "aarch64-apple-darwin"
const source = p".work/decision-reader/tools/work/work.xsh"
const case_id = "npm_release_test.xsh::pins_come_from_the_musl_image"

type Asset = {url: Str, size: Int, sha256: Str}
type Pin = {revision: Str, targets: Map[Str, Asset], xsht: Map[Str, Asset]}
type Receipt = {action_sha: Str, backend_sha: Str, runtime_digest: Str, fallback_count: Int, runtime_usable: Bool, eval_marker: Str}

proc install(root: Path, pin: Asset, name: Str) {
  let path = root / name
  run curl --fail --silent --show-error --location --proto "=https" --proto-redir "=https" --max-time 120 --max-filesize ${pin.size} --output $path ${pin.url}
  let data = path.read_bytes()?
  guard data.len() == pin.size and data.sha256().hex() == pin.sha256 else { fail f"invalid Darwin asset: {name}" }
  run chmod 755 $path
}

let launcher = e"LAUNCHER"?
let revision = (run.text git rev-parse HEAD).trim()
assert revision == e"GITHUB_SHA"?
let report = run.text $launcher receipt
let receipt = json.decode(report)?.require(Receipt)?
assert receipt.action_sha == e"MACOS27_ACTION_SHA"?
assert receipt.backend_sha == "9b3855cdec3f61121a343eafec53af89f92c960a"
assert receipt.runtime_digest == "sha256:9a712cc983e1d5a6fb8137a7db63574d899bbe538b36d3162a87d9aee6673084"
assert receipt.runtime_usable and receipt.fallback_count == 0 and receipt.eval_marker == "source_pinned"
let lock = codec.read("toml", p"fleet/xsh-runtime.toml")?.require(Pin)?
let xsh = lock.targets.get(target)?
let xsht = lock.xsht.get(target)?
let code = source.read_bytes()?
assert code.sha256().hex() == "06da827c7107a291ae93264f399615bcdebe76b828544c3b2865635a287fab02"
let query = ["decisions", "work/decisions", "--source", "laputa-systems/stuff", revision]
let host = run.capture --text fleet/xsh $source "--" @query
assert host.status.ok and host.stdout.trim() != ""
tempdir root {
  let scripts = root / ".github/workflows/scripts"
  scripts.mkdir()
  (root / "deploy").mkdir()
  let image = p"deploy/musl-linux.Dockerfile"
  (root / image).write(image.read_bytes()?)
  for name in ["npm_release.xsh", "npm_release_test.xsh", "xsht-config.ini"] {
    (scripts / name).write((p".github/workflows/scripts" / name).read_bytes()?)
  }
  (root / "work/decisions").mkdir()
  for file in fs.children(p"work/decisions")? {
    assert file.kind == "file" and file.name.ends_with(".json")
    (root / "work/decisions" / file.name).write(file.path.read_bytes()?)
  }
  (root / "work.xsh").write(code)
  install(root, xsh, "xsh")
  install(scripts, xsht, "xsht")
  cd (root) {
    let guest = run.capture --text $launcher run --mode nonroot --timeout 90 "--" ./xsh work.xsh "--" @query
    if !guest.status.ok { print $guest.stderr }
    assert guest.status.ok
    assert guest.stdout == host.stdout
    let rejected = run.capture --text $launcher run --mode nonroot --timeout 90 "--" ./xsh work.xsh "--" decision answer work/decisions STUF-285/authority allow --source laputa-systems/stuff $revision
    assert !rejected.status.ok and rejected.stdout == ""
    assert "work: decision is not answerable or option is unknown" in rejected.stderr
  }
  cd (scripts) {
    let result = run.capture --text $launcher run --mode nonroot --timeout 90 "--" ./xsht test --exact-id $case_id
    let log = result.stdout + result.stderr
    print $log
    assert result.status.ok
    assert f"{case_id} ... ok" in log and "1 passed; 0 failed; 0 skipped" in log
  }
}
print (json.encode({revision, receipt, release: lock.revision, xsh: xsh.sha256, xsht: xsht.sha256, case_id, projection: bytes.from_text(host.stdout).sha256().hex()})?)
