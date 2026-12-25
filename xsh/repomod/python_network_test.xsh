##! Network test rule parity using native parsers and temporary source files.
use python_network as rule

test unmarked_network_call [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  (root / "tests").mkdir()
  (root / "tests" / "test_fetch.py").write(
    "import requests\n\n\ndef test_fetch() -> None:\n    requests.get('https://example.com')\n",
  )
  let rows = rule.check(root, "owner/repo", ["python"])?
  assert rows.len() == 1
  assert rows[0].file == "tests/test_fetch.py"
  assert rows[0].line == 5
  assert rows[0].column == 5
  assert rows[0].severity == "warning"
  assert rows[0].message == "test_fetch calls requests.get without @pytest.mark.enable_network"
  assert rule.check(root, "owner/repo", [])?.is_empty()
}

test reasoned_markers_and_aliases [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  (root / "tests").mkdir()
  let cases = [
    [
      "import pytest\nfrom socket import socket as connection",
      "@pytest.mark.enable_network",
      "connection()",
      "socket.socket",
    ],
    [
      "import pytest\nfrom urllib.request import urlopen",
      "@pytest.mark.enable_network",
      "urlopen('https://example.com')",
      "urllib.request.urlopen",
    ],
    [
      "import pytest\nimport httpx as http",
      "@pytest.mark.enable_network",
      "http.get('https://example.com')",
      "httpx.get",
    ],
    [
      "from pytest import mark\nimport requests as client",
      "@mark.enable_network",
      "client.get('https://example.com')",
      "requests.get",
    ],
  ]
  let file = root / "tests" / "test_live.py"
  for case in cases {
    let prologue = case[0]
    let decorator = case[1]
    let call = case[2]
    let api = case[3]
    file.write(
      f"{prologue}\n\n\n{decorator}  # example is the only live dependency\ndef test_live() -> None:\n    {call}\n",
    )
    assert rule.check(root, "owner/repo", ["python"])?.is_empty()
    file.write(f"{prologue}\n\n\ndef test_live() -> None:\n    {call}\n")
    let rows = rule.check(root, "owner/repo", ["python"])?
    assert rows.len() == 1
    assert rows[0].message == f"test_live calls {api} without @pytest.mark.enable_network"
  }
}

test missing_reason_module_and_class_markers [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  (root / "tests").mkdir()
  let file = root / "tests" / "test_live.py"
  file.write(
    "import pytest\nimport requests\n\n\n@pytest.mark.enable_network\ndef test_get() -> None:\n    requests.get('https://example.com')\n",
  )
  let rows = rule.check(root, "owner/repo", ["python"])?
  assert rows.len() == 1
  assert rows[0].message == "test_get is marked @pytest.mark.enable_network but has no nearby reason comment"
  file.write(
    "import pytest\nimport requests\n\n# live registry\npytestmark = pytest.mark.enable_network\n\ndef test_get():\n    requests.get('https://example.com')\n",
  )
  assert rule.check(root, "owner/repo", ["python"])?.is_empty()
  file.write(
    "import pytest\nimport socket\n\n@pytest.mark.enable_network  # loopback\nclass TestServer:\n    def test_bind(self):\n        socket.socket()\n",
  )
  assert rule.check(root, "owner/repo", ["python"])?.is_empty()
}

test ignored_paths_shadowed_arguments_and_syntax_error [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  (root / "tests").mkdir()
  (root / "tests" / "conftest.py").write("import socket\ndef fixture(): socket.socket()\n")
  (root / "tests" / "helpers.py").write("import requests\ndef fetch(): requests.get('https://example.com')\n")
  (root / "tests" / "test_shadow.py").write(
    "import requests\ndef test_get(requests): requests.get('https://example.com')\n",
  )
  (root / ".work" / "tests").mkdir()
  (root / ".work" / "tests" / "test_hidden.py").write("import socket\ndef test_bind(): socket.socket()\n")
  (root / "stage" / "lib" / "python3.16" / "test").mkdir()
  (root / "stage" / "lib" / "python3.16" / "test" / "test_socket.py").write(
    "import socket\ndef test_bind(): socket.socket()\n",
  )
  assert rule.check(root, "owner/repo", ["python"])?.is_empty()
  (root / "tests" / "test_broken.py").write("def test_broken(:\n")
  let rows = rule.check(root, "owner/repo", ["python"])?
  assert rows.len() == 1
  assert rows[0].file == "tests/test_broken.py"
  assert rows[0].kind == "operational"
  assert rows[0].message.starts_with("cannot parse test file:")
}

test import_scope_and_marker_expression_boundaries [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  (root / "tests").mkdir()
  let file = root / "tests" / "test_scope.py"
  file.write(
    "import pytest\n\npytestmark = other = [pytest.mark.enable_network]  # required live service\n\ndef test_local():\n    from socket import socket as connect\n    connect()\n",
  )
  assert rule.check(root, "owner/repo", ["python"])?.is_empty()
  file.write(
    "import pytest\nimport requests\n\npytestmark = [wrap(pytest.mark.enable_network)]  # not a marker\n\ndef test_local():\n    requests.get('x')\n",
  )
  let rows = rule.check(root, "owner/repo", ["python"])?
  assert rows.len() == 1
  assert rows[0].message == "test_local calls requests.get without @pytest.mark.enable_network"
  file.write("import requests\n\ndef test_local(requests: object = None):\n    requests.get('x')\n")
  assert rule.check(root, "owner/repo", ["python"])?.is_empty()
  file.write("import requests\n\ndef helper():\n    def test_nested():\n        requests.get('x')\n")
  assert rule.check(root, "owner/repo", ["python"])?.is_empty()
}

test marker_comment_and_call_location [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  let file = root / "test_live.py"
  file.write(
    "import requests\nimport pytest\n\n@pytest.mark.enable_network('not # a comment')\ndef test_live():\n    requests.get('x')\n",
  )
  let rows = rule.check(root, "owner/repo", ["python"])?
  assert rows.len() == 1
  assert rows[0].line == 6
  assert rows[0].message == "test_live is marked @pytest.mark.enable_network but has no nearby reason comment"
  file.write("import requests\n\n@requests.get('x')\ndef test_live():\n    pass\n")
  let decorated = rule.check(root, "owner/repo", ["python"])?
  assert decorated.len() == 1
  assert decorated[0].line == 3
  assert decorated[0].column == 2
}

test nested_import_collisions_follow_python_ast_walk [fs, net, process, env, error] { |ctx|
  let file = ctx.temp_root / "test_order.py"
  file.write(
    "def test_order():\n    if condition:\n        if other:\n            import requests as service\n    else:\n        import socket as service\n    service.get('x')\n",
  )
  let rows = rule.check(ctx.temp_root, "owner/repo", ["python"])?
  assert rows.len() == 1
  assert rows[0].message == "test_order calls requests.get without @pytest.mark.enable_network"
  assert rows[0].line == 7
}

test whitespace_in_dotted_import_is_parsed [fs, net, process, env, error] { |ctx|
  let file = ctx.temp_root / "test_space.py"
  file.write("from urllib . request import urlopen\ndef test_open(): urlopen('x')\n")
  let rows = rule.check(ctx.temp_root, "owner/repo", ["python"])?
  assert rows.len() == 1
  assert rows[0].message == "test_open calls urllib.request.urlopen without @pytest.mark.enable_network"
}

test call_column_counts_utf8_bytes [fs, net, process, env, error] { |ctx|
  let file = ctx.temp_root / "test_utf8.py"
  file.write("import requests\ndef test_utf8(): value = 'é'; requests.get('x')\n")
  let rows = rule.check(ctx.temp_root, "owner/repo", ["python"])?
  assert rows.len() == 1
  assert rows[0].line == 2
  assert rows[0].column == 32
}

test missing_syntax_tool_is_not_a_source_finding [fs, net, process, env, error] { |ctx|
  (ctx.temp_root / "test_ok.py").write("def test_ok(): pass\n")
  let scanner = process.which("ast-grep")?
  let result = env ({REPOMOD_RUFF: f"{ctx.temp_root}/absent", REPOMOD_AST_GREP: f"{scanner}"}) {
    rule.check(ctx.temp_root, "owner/repo", ["python"])
  }?
  guard let _ = result else { |problem|
    assert "REPOMOD_RUFF is not an executable file" in problem.message
    return
  }
  fail "accepted a missing Ruff"
}

test lambda_default_parameters_do_not_shadow_the_test [fs, net, process, env, error] { |ctx|
  (ctx.temp_root / "test_defaults.py").write(
    "import requests\ndef test_default(factory=lambda requests=1: requests):\n    requests.get('x')\n",
  )
  let rows = rule.check(ctx.temp_root, "owner/repo", ["python"])?
  assert rows.len() == 1
  assert rows[0].message == "test_default calls requests.get without @pytest.mark.enable_network"
}

test large_file_stays_within_the_capture_limit [fs, net, process, env, error] { |ctx|
  let padding = ["    service.alpha.beta.gamma = service.alpha.beta(gamma)\n" for _ in range(1500)].join("")
  (ctx.temp_root / "test_large.py").write(
    f"import requests\ndef test_large():\n    requests.get('x')\ndef helper():\n{padding}",
  )
  let rows = rule.check(ctx.temp_root, "owner/repo", ["python"])?
  assert rows.len() == 1
  assert rows[0].line == 3
}
