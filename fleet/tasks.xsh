use task_runner

let root = process.script_path()?.resolve()?.parent().parent()

let catalog = task_runner.Catalog(
  steps: [
    task_runner.command("rust-check", ["env", "CARGO_BUILD_WARNINGS=deny", "cargo", "check", "--locked", "--all-targets"], resources: ["cargo-target"]),
    task_runner.command("repomod-check", ["sh", "fleet/xsht", "check", "xsh/"], resources: ["xsh-cache"], network: true),
    task_runner.command("repomod-xsht-lint", ["sh", "fleet/xsht", "lint", "xsh/"], needs: ["repomod-check"], resources: ["xsh-cache"], network: true),
    task_runner.command("todo-check", ["sh", "fleet/fleet", "todo", "check"], resources: ["xsh-cache"], network: true),
    task_runner.command("ts-install", ["pnpm", "--dir", "crates/stuff-worker", "install", "--frozen-lockfile"], resources: ["worker-dependencies"], network: true),
    task_runner.command("ts-lint-run", ["pnpm", "--dir", "crates/stuff-worker", "run", "lint"], needs: ["ts-install"], resources: ["worker-dependencies"]),
    task_runner.command("ts-assets-install", ["pnpm", "--dir", "tools/ts-assets", "install", "--frozen-lockfile"], resources: ["ts-assets-dependencies"], network: true),
    task_runner.command("ts-assets-check", ["pnpm", "--dir", "tools/ts-assets", "run", "check"], needs: ["ts-assets-install"], resources: ["ts-assets-dependencies"]),
    task_runner.command("ts-assets-build", ["pnpm", "--dir", "tools/ts-assets", "run", "build"], needs: ["ts-assets-check"], resources: ["ts-assets-dependencies"]),
  ],
  tasks: [
    task_runner.Task(name: "rust-check", summary: "check the Rust workspace with warnings denied", targets: ["rust-check"]),
    task_runner.Task(name: "repomod-lint", summary: "type-check and lint the XSH suite", targets: ["repomod-xsht-lint"]),
    task_runner.Task(name: "ts-lint", summary: "install the Worker dependencies, then lint the Worker TypeScript", targets: ["ts-lint-run"]),
    task_runner.Task(name: "ts-assets", summary: "check the browser asset sources, then rebuild their committed scripts", targets: ["ts-assets-build"]),
    task_runner.Task(name: "lint", summary: "rust-check, repomod-lint, the TODO.md check and ts-lint", targets: ["rust-check", "repomod-xsht-lint", "todo-check", "ts-lint-run"]),
  ],
)

let interrupted = fs.temp_sibling(fp"{env.get_or("TMPDIR", "/tmp")?}/stuff-tasks")?
defer task_runner.reraise(interrupted)

on SIGHUP [fs, process, error] {
  interrupted.write("HUP")
  exit 129
}

on SIGINT [fs, process, error] {
  interrupted.write("INT")
  exit 130
}

on SIGQUIT [fs, process, error] {
  interrupted.write("QUIT")
  exit 131
}

on SIGTERM [fs, process, error] {
  interrupted.write("TERM")
  exit 143
}

proc apply(name: Str) {
  task_runner.execute(catalog, root, name)
}

exit task_runner.run_cli(catalog, root, args, apply)?
