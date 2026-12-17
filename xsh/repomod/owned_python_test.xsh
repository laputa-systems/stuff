##! Offline owned-Python workflow and tool-lock plans.
use fleet.intent
use owned_python as python
use repomod.actions_pins as actions

pure example_context() -> python.Context {
  let approved: intent.Object = {}
  python.Context(
    minor: "3.15",
    pin: actions.Pin(channel: "v0", version: "v0.3.1", sha: "1cd9d482a684e72c68ac6fea7f4ee3a3e9c4a161"),
    approved:,
  )
}

test matches_python_rewrite_fixtures [error] {
  # Inputs and expected text and line numbers come from Python's rewrite_workflow.
  let cases = json.decode(
    r"""[{"name":"consumer/ci.yml","text":"name: ci\n\non:\n  pull_request:\n  push:\n    branches: [main, master]\n\npermissions: {}\n\nconcurrency:\n  group: \"${{ github.workflow }}-${{ github.head_ref || github.run_id }}\"\n  cancel-in-progress: true\n\nenv:\n  EXISTING: value\n  UV_PYTHON_DOWNLOADS: never\n\ndefaults:\n  run:\n    shell: bash -euo pipefail {0}\n\njobs:\n  ci:\n    name: ci\n    runs-on: ubuntu-26.04-arm\n    permissions:\n      contents: read\n    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n        with:\n          persist-credentials: false\n      - uses: astral-sh/setup-uv@68559e99cc807c1eb7e9238fd43a15bba460eec2 # v10.3.3\n        with:\n          version: 0.13.7\n      - run: uv python install 3.15.1\n      - name: test\n        run: make test\n","expected":"name: ci\n\non:\n  pull_request:\n  push:\n    branches: [main, master]\n\npermissions: {}\n\nconcurrency:\n  group: \"${{ github.workflow }}-${{ github.head_ref || github.run_id }}\"\n  cancel-in-progress: true\n\nenv:\n  EXISTING: value\n  UV_PYTHON_DOWNLOADS: never\n  UV_PYTHON_PREFERENCE: only-system\n\ndefaults:\n  run:\n    shell: bash -euo pipefail {0}\n\njobs:\n  ci:\n    name: ci\n    runs-on: ubuntu-26.04-arm\n    permissions:\n      contents: read\n    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n        with:\n          persist-credentials: false\n      - uses: laputa-systems/buildlib/setup@v0.3.1\n        with:\n          tools: cpython\n          lock: .github/tools.lock.json\n      - uses: astral-sh/setup-uv@68559e99cc807c1eb7e9238fd43a15bba460eec2 # v10.3.3\n        with:\n          version: 0.13.7\n      - name: test\n        run: make test\n","installs":[35],"setups":[32]},{"name":"consumer/lint.yml","text":"name: lint\n\non:\n  pull_request:\n  push:\n    branches: [main, master]\n\npermissions: {}\n\nconcurrency:\n  group: \"${{ github.workflow }}-${{ github.head_ref || github.run_id }}\"\n  cancel-in-progress: true\n\ndefaults:\n  run:\n    shell: bash -euo pipefail {0}\n\njobs:\n  lint:\n    name: lint\n    runs-on: ubuntu-26.04-arm\n    permissions:\n      contents: read\n    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n        with:\n          persist-credentials: false\n      - uses: astral-sh/setup-uv@68559e99cc807c1eb7e9238fd43a15bba460eec2 # v10.3.3\n        with:\n          version: 0.13.7\n      - run: uv python install 3.15\n      - name: lint\n        run: make lint\n","expected":"name: lint\n\non:\n  pull_request:\n  push:\n    branches: [main, master]\n\npermissions: {}\n\nconcurrency:\n  group: \"${{ github.workflow }}-${{ github.head_ref || github.run_id }}\"\n  cancel-in-progress: true\n\nenv:\n  UV_PYTHON_DOWNLOADS: never\n  UV_PYTHON_PREFERENCE: only-system\n\ndefaults:\n  run:\n    shell: bash -euo pipefail {0}\n\njobs:\n  lint:\n    name: lint\n    runs-on: ubuntu-26.04-arm\n    permissions:\n      contents: read\n    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n        with:\n          persist-credentials: false\n      - uses: laputa-systems/buildlib/setup@v0.3.1\n        with:\n          tools: cpython\n          lock: .github/tools.lock.json\n      - uses: astral-sh/setup-uv@68559e99cc807c1eb7e9238fd43a15bba460eec2 # v10.3.3\n        with:\n          version: 0.13.7\n      - name: lint\n        run: make lint\n","installs":[31],"setups":[28]},{"name":"consumer/other-python.yml","text":"name: other-python\n\non:\n  pull_request:\n\npermissions: {}\n\njobs:\n  test:\n    name: test\n    runs-on: ubuntu-26.04-arm\n    permissions:\n      contents: read\n    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n        with:\n          persist-credentials: false\n      - uses: astral-sh/setup-uv@68559e99cc807c1eb7e9238fd43a15bba460eec2 # v10.3.3\n        with:\n          version: 0.13.7\n      - run: uv python install 3.14\n      - name: test\n        run: make test\n","expected":null,"installs":[],"setups":[]},{"name":"consumer/python-version.yml","text":"name: python-version\n\non:\n  pull_request:\n\npermissions: {}\n\njobs:\n  test:\n    name: test\n    runs-on: ubuntu-26.04-arm\n    permissions:\n      contents: read\n    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n        with:\n          persist-credentials: false\n      - uses: astral-sh/setup-uv@68559e99cc807c1eb7e9238fd43a15bba460eec2 # v10.3.3\n        with:\n          version: 0.13.7\n          python-version: '3.13'\n      - name: test\n        run: make test\n","expected":null,"installs":[],"setups":[]},{"name":"consumer/separated.yml","text":"name: separated\n\non:\n  pull_request:\n\npermissions: {}\n\njobs:\n  test:\n    name: test\n    runs-on: ubuntu-26.04-arm\n    permissions:\n      contents: read\n    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n        with:\n          persist-credentials: false\n      - uses: astral-sh/setup-uv@68559e99cc807c1eb7e9238fd43a15bba460eec2 # v10.3.3\n        with:\n          version: 0.13.7\n      - run: echo preparing\n      - run: uv python install 3.15\n      - name: test\n        run: make test\n","expected":null,"installs":[],"setups":[]},{"name":"consumer/setup-python.yml","text":"name: setup-python\n\non:\n  pull_request:\n\npermissions: {}\n\njobs:\n  test:\n    name: test\n    runs-on: ubuntu-26.04-arm\n    permissions:\n      contents: read\n    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n        with:\n          persist-credentials: false\n      - uses: actions/setup-python@6d4fd22b20465ccc0f7354476588e8df7c9ca0e0 # v7.1.0\n        with:\n          python-version: '3.12'\n      - name: test\n        run: make test\n","expected":null,"installs":[],"setups":[]},{"name":"bare/lint.yml","text":"name: lint\n\non:\n  pull_request:\n\npermissions: {}\n\njobs:\n  lint:\n    name: lint\n    runs-on: ubuntu-26.04-arm\n    permissions:\n      contents: read\n    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n        with:\n          persist-credentials: false\n      - uses: astral-sh/setup-uv@68559e99cc807c1eb7e9238fd43a15bba460eec2 # v10.3.3\n        with:\n          version: 0.13.7\n      - run: uv python install 3.15\n      - name: lint\n        run: make lint\n","expected":"name: lint\n\non:\n  pull_request:\n\npermissions: {}\n\nenv:\n  UV_PYTHON_DOWNLOADS: never\n  UV_PYTHON_PREFERENCE: only-system\n\njobs:\n  lint:\n    name: lint\n    runs-on: ubuntu-26.04-arm\n    permissions:\n      contents: read\n    steps:\n      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n        with:\n          persist-credentials: false\n      - uses: laputa-systems/buildlib/setup@v0.3.1\n        with:\n          tools: cpython\n          lock: .github/tools.lock.json\n      - uses: astral-sh/setup-uv@68559e99cc807c1eb7e9238fd43a15bba460eec2 # v10.3.3\n        with:\n          version: 0.13.7\n      - name: lint\n        run: make lint\n","installs":[21],"setups":[18]},{"name":"crlf","text":"name: x\r\njobs:\r\n  ci:\r\n    steps:\r\n      - uses: astral-sh/setup-uv@v1\r\n      - run: uv python install 3.15.1\r\n","expected":"name: x\r\n\r\nenv:\r\n  UV_PYTHON_DOWNLOADS: never\r\n  UV_PYTHON_PREFERENCE: only-system\r\n\r\njobs:\r\n  ci:\r\n    steps:\r\n      - uses: laputa-systems/buildlib/setup@v0.3.1\r\n        with:\r\n          tools: cpython\r\n          lock: .github/tools.lock.json\r\n      - uses: astral-sh/setup-uv@v1\r\n","installs":[6],"setups":[5]},{"name":"inline","text":"env: {FOO: bar}\njobs:\n  ci:\n    steps:\n      - uses: astral-sh/setup-uv@v1\n      - run: uv python install 3.15\n","expected":null,"installs":[],"setups":[]},{"name":"remaining","text":"jobs:\n  test:\n    steps:\n      - uses: astral-sh/setup-uv@v1\n      - run: uv python install 3.15\n      - run: uv python install 3.14\n","expected":"\nenv:\n  UV_PYTHON_DOWNLOADS: never\n  UV_PYTHON_PREFERENCE: only-system\n\njobs:\n  test:\n    steps:\n      - uses: laputa-systems/buildlib/setup@v0.3.1\n        with:\n          tools: cpython\n          lock: .github/tools.lock.json\n      - uses: astral-sh/setup-uv@v1\n      - run: uv python install 3.14\n","installs":[5],"setups":[]}]""",
  )?.require(List[Any])?
  for raw in cases {
    let item = raw.require(intent.Object)?
    let source = intent.field(item, "text").require(Str)?
    let expected = intent.field(item, "expected")
    let got = python.rewrite_workflow(source, example_context())
    if expected == null {
      assert got == null
      continue
    }

    assert got != null
    assert got.text == expected.require(Str)?
    assert got.install_lines == set.from(intent.field(item, "installs").require(List[Int])?)
    assert got.setup_lines == set.from(intent.field(item, "setups").require(List[Int])?)
  }
}

test context_and_lock_plan [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  (root / "fleet/policy").mkdir()
  (root / "checkout/.github").mkdir()
  let policy = """
    version = 1
    [tools.cpython]
    repository = "acme/python"
    tag = "v3.15.1"
    product = "cpython"
    version = "3.15.1"
    [tools.cpython.assets."x86_64-unknown-linux-musl"]
    name = "python.tar.gz"
    size = 100
    sha256 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    """
  let pins = """
    [actions."laputa-systems/buildlib"]
    channel = "v0"
    version = "v0.3.1"
    sha = "1cd9d482a684e72c68ac6fea7f4ee3a3e9c4a161"
    """
  (root / "fleet/policy/tools-lock.toml").write_atomic(policy)
  (root / "fleet/policy/actions.toml").write_atomic(pins)
  let checkout = root / "checkout"
  let lock = checkout / ".github/tools.lock.json"
  env ({REPOMOD_CATALOG: f"{root}/fleet/catalog.toml"}) {
    guard let context = python.context(checkout)? else { fail "expected context" }
    assert context.minor == "3.15"
    let plan = python.lock_plan(checkout, context)?
    assert ".github/tools.lock.json" in plan
    guard let checked = python.lock_plan_checked(checkout, context)? else { fail "new lock is valid" }
    assert checked == plan
    let content = plan.get(".github/tools.lock.json")?
    # Golden bytes from Python lock_content for this policy.
    assert content == "{\n  \"schema\": 1,\n  \"tools\": {\n    \"cpython\": {\n      \"assets\": {\n        \"x86_64-unknown-linux-musl\": {\n          \"name\": \"python.tar.gz\",\n          \"sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\n          \"size\": 100\n        }\n      },\n      \"product\": \"cpython\",\n      \"repository\": \"acme/python\",\n      \"tag\": \"v3.15.1\",\n      \"version\": \"3.15.1\"\n    }\n  }\n}\n"
    let document = json.decode(content)?.require(intent.Object)?
    let tools = intent.field(document, "tools").require(intent.Object)?
    let entry = intent.field(tools, "cpython").require(intent.Object)?
    assert intent.field(entry, "version") == "3.15.1"
    lock.write_atomic(content)
    assert python.lock_plan(checkout, context)?.is_empty()
    guard let unchanged = python.lock_plan_checked(checkout, context)? else { fail "existing lock is valid" }
    assert unchanged.is_empty()
    lock.write_atomic("{\"schema\":1,\"tools\":{\"other\":{\"version\":\"kept\"}}}")
    let next = python.lock_plan(checkout, context)?.get(".github/tools.lock.json")?
    let saved = json.decode(next)?.require(intent.Object)?
    assert "other" in intent.field(saved, "tools").require(intent.Object)?
    lock.write_atomic("{\"schema\":1,\"schema\":1,\"tools\":{}}")
    assert python.context(checkout)? == null
    assert python.lock_plan_checked(checkout, context)? == null
    lock.write_atomic("{\"schema\":true,\"tools\":{}}")
    assert python.context(checkout)? == null
    lock.remove()
    lock.symlink(to: root / "missing")
    assert python.context(checkout)? == null
    assert python.lock_plan(checkout, context)?.is_empty()
    assert python.lock_plan_checked(checkout, context)? == null
    let linked_checkout = root / "linked-checkout"
    let target = root / "linked-target"
    linked_checkout.mkdir()
    target.mkdir()
    (linked_checkout / ".github").symlink(to: target)
    guard let linked = python.context(linked_checkout)? else { fail "expected context through symlinked parent" }
    let linked_plan = python.lock_plan(linked_checkout, linked)?
    assert ".github/tools.lock.json" in linked_plan
    assert !(target / "tools.lock.json").exists()?
  }?
}

test context_rejects_missing_policy [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  (root / "fleet/policy").mkdir()
  (root / "checkout/.github").mkdir()
  env ({REPOMOD_CATALOG: f"{root}/fleet/catalog.toml"}) {
    assert python.context(root / "checkout")? == null
  }?
}
