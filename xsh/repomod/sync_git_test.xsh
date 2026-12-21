##! Staged clones of catalogued repositories, from github.com or from the forge's configured clone URL.

use fleet.checkout
use fleet.intent
use sync_git

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

const forge_api = "http://127.0.0.1:3000/api/v3"
const forge_origin = "ssh://git@127.0.0.1:2222/tool.git"

proc git(directory: Path, arguments: List[Str]) -> Result[Str] {
  let output = run.capture --text --timeout=30s GIT_TERMINAL_PROMPT=0 git -c user.name=test -c \
    "user.email=test@example.invalid" -C $directory @arguments
  fail f"git {arguments.join(" ")}: {output.stderr}" unless output.status.ok
  Ok(output.stdout.trim())
}

proc remote(ctx: Ctx) -> Result[Path] {
  let seed = ctx.temp_root / "seed"
  let bare = ctx.temp_root / "remote.git"
  seed.mkdir()
  let _ = git(ctx.temp_root, ["init", "--bare", "--initial-branch=main", f"{bare}"])?
  let _ = git(seed, ["init", "--initial-branch=main"])?
  (seed / "README").write("base\n")
  let _ = git(seed, ["add", "README"])?
  let _ = git(seed, ["commit", "-m", "base"])?
  let _ = git(seed, ["push", f"{bare}", "main"])?
  Ok(bare)
}

proc routed(ctx: Ctx, bare: Path, origin: Str, api: Str) -> Map[Str, Str] {
  (ctx.temp_root / "config/repomod").mkdir()
  (ctx.temp_root / "config/repomod/forge-remotes.toml").write(
    f"[forge.\"{forge_api}\"]\n\"acme/tool\" = [\"{forge_origin}\"]\n",
  )
  {
    GIT_ALLOW_PROTOCOL: "file",
    GIT_CONFIG_COUNT: "1",
    GIT_CONFIG_KEY_0: f"url.file://{bare}.insteadOf",
    GIT_CONFIG_VALUE_0: origin,
    XDG_CONFIG_HOME: f"{ctx.temp_root}/config",
    GITHUB_API_URL: api,
  }
}

proc cloned(ctx: Ctx, directory: Path) -> Result[checkout.Local] {
  let data: intent.Object = {workspace: {root: f"{ctx.temp_root}/workspace", personal_owner: "acme"}}
  checkout.read(data, "acme/tool", "main", 0, override: directory)
}

test a_catalogued_repository_is_cloned_from_github_com [fs, process, env, error] { |ctx|
  let bare = remote(ctx)?
  let directory = ctx.temp_root / "workspace/tool"
  env (routed(ctx, bare, "https://github.com/acme/tool.git", "")) {
    sync_git.clone(directory, "acme/tool", "main")
    assert git(directory, ["config", "--get", "remote.origin.url"])? == "https://github.com/acme/tool.git"
    assert cloned(ctx, directory)?.valid_origin
  }?
}

test a_catalogued_repository_is_cloned_from_the_forge_url_and_stays_valid [fs, process, env, error] { |ctx|
  let bare = remote(ctx)?
  let directory = ctx.temp_root / "workspace/tool"
  env (routed(ctx, bare, forge_origin, forge_api)) {
    sync_git.clone(directory, "acme/tool", "main")
    assert git(directory, ["config", "--get", "remote.origin.url"])? == forge_origin
    assert git(directory, ["rev-parse", "HEAD"])? == git(bare, ["rev-parse", "main"])?
    assert cloned(ctx, directory)?.valid_origin
  }?
}

test a_forge_clone_refuses_a_repository_whose_url_is_not_configured [fs, process, env, error] { |ctx|
  let bare = remote(ctx)?
  let directory = ctx.temp_root / "workspace/other"
  env (routed(ctx, bare, forge_origin, forge_api)) {
    if let Err(problem) = sync_git.clone(directory, "acme/other", "main") {
      assert problem.message.starts_with(f"no clone URL is configured for acme/other on {forge_api}; ")
    } else {
      fail "cloned from a guessed URL"
    }

    assert ! (directory.exists() ?? true)
  }?
}
