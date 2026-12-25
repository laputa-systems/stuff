use task_runner

let root = process.script_path()?.resolve()?.parent().parent()

let catalog = task_runner.Catalog(
  steps: [
    task_runner.Step(name: "clippy", needs: [], resources: ["cargo-target"], effects: [.Write],
                     action: .Argv(["cargo", "clippy", "--locked", "--all-targets", "--", "-D", "warnings"])),
    task_runner.Step(name: "repomod-check", needs: [], resources: ["xsh-cache"], effects: [.Write, .Network],
                     action: .Argv(["sh", "fleet/xsht", "check", "xsh/"])),
    task_runner.Step(name: "repomod-xsht-lint", needs: ["repomod-check"], resources: ["xsh-cache"], effects: [.Write, .Network],
                     action: .Argv(["sh", "fleet/xsht", "lint", "xsh/"])),
    task_runner.Step(name: "todo-check", needs: [], resources: ["xsh-cache"], effects: [.Write, .Network],
                     action: .Argv(["sh", "fleet/fleet", "todo", "check"])),
    task_runner.Step(name: "ts-install", needs: [], resources: ["worker-dependencies"], effects: [.Write, .Network],
                     action: .Argv(["pnpm", "--dir", "crates/stuff-worker", "install", "--frozen-lockfile"])),
    task_runner.Step(name: "ts-lint-run", needs: ["ts-install"], resources: ["worker-dependencies"], effects: [.Write],
                     action: .Argv(["pnpm", "--dir", "crates/stuff-worker", "run", "lint"])),
    task_runner.Step(name: "ts-assets-install", needs: [], resources: ["ts-assets-dependencies"], effects: [.Write, .Network],
                     action: .Argv(["pnpm", "--dir", "tools/ts-assets", "install", "--frozen-lockfile"])),
    task_runner.Step(name: "ts-assets-check", needs: ["ts-assets-install"], resources: ["ts-assets-dependencies"], effects: [.Write],
                     action: .Argv(["pnpm", "--dir", "tools/ts-assets", "run", "check"])),
    task_runner.Step(name: "ts-assets-build", needs: ["ts-assets-check"], resources: ["ts-assets-dependencies"], effects: [.Write],
                     action: .Argv(["pnpm", "--dir", "tools/ts-assets", "run", "build"])),
  ],
  tasks: [
    task_runner.Task(name: "clippy", summary: "lint the Rust workspace with warnings denied", targets: ["clippy"]),
    task_runner.Task(name: "repomod-lint", summary: "type-check and lint the XSH suite", targets: ["repomod-xsht-lint"]),
    task_runner.Task(name: "ts-lint", summary: "install the Worker dependencies, then lint the Worker TypeScript", targets: ["ts-lint-run"]),
    task_runner.Task(name: "ts-assets", summary: "check the browser asset sources, then rebuild their committed scripts", targets: ["ts-assets-build"]),
    task_runner.Task(name: "lint", summary: "clippy, repomod-lint, the TODO.md check and ts-lint", targets: ["clippy", "repomod-xsht-lint", "todo-check", "ts-lint-run"]),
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
