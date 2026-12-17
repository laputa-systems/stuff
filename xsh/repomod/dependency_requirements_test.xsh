##! Python requirement and marker parsing.

use dependency_requirements

test requirements {
  let parsed = dependency_requirements.parse("Mypy_Extensions[dev]>=1,<2 ; sys_platform == 'darwin'")?
  assert parsed.name == "mypy-extensions"
  assert parsed.display == "Mypy_Extensions"
  assert parsed.specifier == "<2,>=1"
  assert parsed.marker == "sys_platform == \"darwin\""
  let direct = dependency_requirements.parse("demo @ https://example.com/demo.whl")?
  assert direct.url == "https://example.com/demo.whl"
  assert dependency_requirements.parse("not a requirement @@@") is Err(_)
  assert dependency_requirements.parse("demo>=wat") is Err(_)
}

test marker_grammar {
  assert dependency_requirements.marker("python_version < '3.12' and (sys_platform == 'linux' or os_name == 'nt')")? == "python_version < \"3.12\" and (sys_platform == \"linux\" or os_name == \"nt\")"
  assert dependency_requirements.marker("something == 'x'") is Err(_)
  assert dependency_requirements.marker("python_version ==") is Err(_)
}

test excessive_marker_is_rejected {
  let term = "python_version == '3.12'"
  let marker = [term for _ in range(90)].join(" and ")
  assert dependency_requirements.marker(marker) is Err(_)
}

test marker_parentheses_follow_packaging {
  assert dependency_requirements.marker("(os_name == 'a and b')")? == "os_name == \"a and b\""
  assert dependency_requirements.marker("(os_name == 'a' and os_name == 'b')")? == "os_name == \"a\" and os_name == \"b\""
  assert dependency_requirements.marker("os_name == 'a' and (os_name == 'b' and os_name == 'c')")? == "os_name == \"a\" and (os_name == \"b\" and os_name == \"c\")"
}
