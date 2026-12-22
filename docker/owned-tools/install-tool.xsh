##! Install one locked owned tool and print its program directory.
##! Usage: install-tool.xsh TOOL --lock PATH [--cache PATH] [--target TRIPLE]

use tool_install

proc fetch(url: Str, size: Int, dest: Path) -> Result[Unit, Error] {
  tool_install.fetch_release(url, size, dest)
}

let options = tool_install.parse_options(args, "install")?

match tool_install.install_selected(options, fetch) {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"install-tool: {failure.message}"
    exit 1
  }
}
