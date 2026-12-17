##! CMake dependency extraction.

use dependency_cmake as cmake
use dependency_model as model

pure get(text: Str, vendored = false) -> Result[model.AdapterResult, Error] {
  cmake.extract([model.input_content("CMakeLists.txt", text, vendored:)])
}

test matches_only_cmakelists {
  assert cmake.matches("CMakeLists.txt")
  assert cmake.matches("src/CMakeLists.txt")
  assert ! cmake.matches("src/cmakelists.txt")
  assert ! cmake.matches("CMakeLists.txt.bak")
}

test packages_fetches_git_and_dynamic_values [error] {
  let sha = "0123456789012345678901234567890123456789"
  let hash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let source = "cmake_minimum_required(VERSION 3.30)\nfind_package(ZLIB 1.3 REQUIRED)\npkg_check_modules(GLIB REQUIRED glib-2.0>=2.80 gio-2.0)\nFetchContent_Declare(\n fmt\n URL https://example.com/fmt.tar.gz\n URL_HASH SHA256=" + hash + "\n)\nFetchContent_Declare(dynamic URL " + r"${BASE}" + "/x.tar.gz)\nFetchContent_Declare(gitdep GIT_REPOSITORY https://github.com/foo/gitdep.git GIT_TAG " + sha + ")\n"
  let result = get(source)?
  assert result.projects.len() == 1
  assert result.components.len() == 5 and result.instances.len() == 5 and result.edges.len() == 5
  assert result.components[0].name == "ZLIB" and result.edges[0].constraint == "1.3" and result.edges[0].scope == "system"
  assert result.components[1].name == "glib-2.0" and result.edges[1].constraint == "2.80"
  assert result.components[2].name == "gio-2.0" and result.edges[2].resolution == "declared_only"
  assert result.components[3].name == "fmt" and result.edges[3].resolution == "resolved" and result.edges[3].constraint == "SHA256=" + hash
  assert result.components[4].name == "gitdep" and result.instances[4].commit == sha and result.edges[4].resolution == "resolved"
  assert result.edges[0].evidence[0].locator == "L2"
  assert result.edges[3].evidence[0].locator == "L4"
  assert result.issues.len() == 1 and result.issues[0].message == "dynamic URL is not literal"
}

test comments_quotes_nested_parentheses_and_incomplete_input [error] {
  let source = "# find_package(NOTREAL REQUIRED)\nfind_package(\"#literal\" 1.2) # trailing\nfind_package(Other (ONE TWO) 2.1)\nfind_package(Incomplete\nfind_package(LOST 2.0)"
  let result = get(source)?
  assert result.issues.is_empty()
  assert result.components.len() == 2
  assert result.components[0].name == "#literal" and result.edges[0].constraint == "1.2"
  assert result.components[1].name == "Other" and result.edges[1].constraint == "2.1"
  assert result.edges[1].evidence[0].locator == "L3"
}

test dynamic_versions_and_vendored_refs [error] {
  let source = """
    find_package(ZLIB 3.\${patch})
    pkg_check_modules(DEPS lib=\${VER})
    FetchContent_Declare(foo GIT_REPOSITORY https://user:secret@example.com/foo.git?token=hidden GIT_TAG \${TAG})

    """
  let result = get(source, true)?
  assert result.issues.len() == 3
  assert result.instances.len() == 3
  assert [item.source_kind for item in result.instances] == ["vendored", "vendored", "vendored"]
  assert result.instances[2].vcs_url == "https://example.com/foo.git"
  assert result.edges[2].resolution == "declared_only" and result.edges[2].constraint == null
}

test project_and_source_identity_are_stable [error] {
  let first = "FetchContent_Declare(one URL https://example.com/same.tar.gz)\n"
  let second = "FetchContent_Declare(two URL https://example.com/same.tar.gz)\n"
  let result = cmake.extract(
    [model.input_content("one/CMakeLists.txt", first), model.input_content("two/CMakeLists.txt", second)],
  )?
  assert [item.id for item in result.projects] == ["one:repo", "two:repo"]
  assert result.instances.len() == 1 and result.instances[0].component.starts_with("pkg:artifact/one?")
  assert result.edges.len() == 2 and result.edges[1].to_id.starts_with("pkg:artifact/two?")
}

test unicode_names_and_non_ascii_command_prefixes [error] {
  let result = get("éfind_package(IGNORED 1.0)\nfind_package(Café 2.0)\n")?
  assert result.components.len() == 1
  assert result.components[0].name == "Café" and result.components[0].purl == "pkg:system/Caf%C3%A9"
  assert result.edges[0].evidence[0].locator == "L2"
}

test dynamic_issue_does_not_expose_url_credentials [error] {
  let source = """
    find_package(\"https://user:secret@example.com/\${NAME}?token=hidden#fragment\")

    """
  let result = get(source)?
  assert result.issues.len() == 1
  let message = result.issues[0].message
  assert "user" not in message and "secret" not in message and "token" not in message and "fragment" not in message
}

test native_unicode_classification_is_consistent [error] {
  let prefixed = get("²find_package(Hidden 1.0)\n")?
  assert prefixed.edges.is_empty()
  let version = get("find_package(Foo ².1)\n")?
  assert version.edges.len() == 1 and version.edges[0].constraint == null
}
