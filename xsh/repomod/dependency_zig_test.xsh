##! Zig package inventory extraction tests.
use dependency_model as model
use dependency_zig as zig

test matching {
  assert zig.matches("build.zig.zon") and zig.matches("a/build.zig.zon")
  assert ! zig.matches("build.zig.zon.bak") and ! zig.matches("build.zig")
}

test url_hash_and_lazy {
  let source = r""".{
    .name = .app,
    .version = "1.0.0",
    .dependencies = .{
      .libxev = .{ .url = "https://example.com/libxev.tar.gz", .hash = "libxev-abc", .lazy = true },
      .z2d = .{ .url = "https://example.com/z2d.tar.gz", .hash = "z2d-def" },
      .without = .{ .url = "https://example.com/source.tar.gz" },
    },
  }"""
  let result = zig.extract([model.input_content("build.zig.zon", source)])?
  assert result.issues.is_empty() and result.projects[0].id == ".:repo"
  assert result.edges.len() == 3 and result.instances.len() == 3
  assert result.instances[0].purl == "pkg:artifact/libxev?download_url=https%3A%2F%2Fexample.com%2Flibxev.tar.gz"
  assert result.edges[0].optional and result.edges[0].condition == "lazy" and result.edges[0].resolution == "conditional"
  assert result.edges[0].constraint == "libxev-abc" and result.edges[0].evidence[0].locator == "L5"
  assert result.edges[1].resolution == "resolved" and ! result.edges[1].optional
  assert result.edges[2].resolution == "declared_only" and result.edges[2].constraint == "https://example.com/source.tar.gz"
}

test paths_vendored_and_duplicate_names {
  let source = r""".{ .dependencies = .{
    .inside = .{ .path = "./pkg/inside" },
    .outside = .{ .path = "../../outside" },
    .lazy_path = .{ .path = "./pkg/lazy", .lazy = true },
  } }"""
  let result = zig.extract(
    [
      model.input_content("sub/build.zig.zon", source),
      model.input_content("vendor/build.zig.zon", r""".{.dependencies=.{.inside=.{.path="./elsewhere"}}}""", vendored: true),
    ],
  )?
  assert result.issues.is_empty() and result.edges.len() == 4
  assert result.instances.len() == 3
  assert result.instances[0].first_party and ! result.instances[1].first_party
  assert result.edges[2].resolution == "conditional" and result.edges[2].optional
  assert result.edges[3].source_kind == "vendored" and result.edges[3].to_id == "pkg:local/inside#"
}

test comments_literals_and_quoted_identifiers {
  let source = r""".{
    .name = .ghostty,
    .fingerprint = 0x64407a2a0b4147e5,
    /* comment
       across lines */
    .dependencies = .{
      .@"translate-c" = .{ .path = "./pkg/translate-c" },
    },
    .paths = .{ "", "build.zig", "src" },
  }"""
  let result = zig.extract([model.input_content("build.zig.zon", source)])?
  assert result.issues.is_empty() and result.edges.len() == 1
  assert result.edges[0].to_id == "pkg:local/translate-c#" and result.edges[0].evidence[0].locator == "L7"
  assert zig.extract([model.input_content("build.zig.zon", source)])? == result
}

test malformed_and_dynamic_values {
  let source = r""".{ .dependencies = .{ .bad = .{ .git = "https://example.com/thing" }, .simple = "literal" } }"""
  let inputs = [
    model.input_content("bad/build.zig.zon", ".{ .dependencies = .{ .foo = "),
    model.input_content("dynamic/build.zig.zon", source),
    model.input_content("list/build.zig.zon", ".{ \"entry\" }"),
  ]
  let result = zig.extract(inputs)?
  assert [issue.kind for issue in result.issues] == ["parse_error", "dynamic_value", "dynamic_value", "parse_error"]
  assert result.issues[0].message == "invalid ZON: unexpected end of input at line 1"
  assert result.issues[1].message == "dependency bad has no literal url or path"
  assert result.issues[2].message == "dependency simple is not a struct"
  assert result.issues[3].message == "ZON root is not a struct"
  assert result.edges.is_empty()
}

test missing_and_nonstruct_dependencies {
  let result = zig.extract(
    [
      model.input_content("a/build.zig.zon", ".{.name=.app}"),
      model.input_content("b/build.zig.zon", ".{.dependencies=.{\"item\"}}"),
    ],
  )?
  assert result.projects.len() == 2 and result.edges.is_empty()
  assert result.issues.len() == 1 and result.issues[0].message == "dependencies is not a struct"
}

test escapes_duplicate_fields_and_unicode_names {
  let source = r""".{ .dependencies = .{
    .@"café" = .{ .path = "\x7a\u{3b1}" },
    .same = .{ .path = "old" },
    .same = .{ .path = "new" },
  } }"""
  let result = zig.extract([model.input_content("build.zig.zon", source)])?
  assert result.issues.is_empty() and result.edges.len() == 2
  assert result.edges[0].to_id == "pkg:local/caf%C3%A9#"
  assert result.edges[0].constraint == "zα"
  assert result.edges[1].constraint == "new"
}

test unterminated_comment_reports_start_line {
  let result = zig.extract([model.input_content("build.zig.zon", ".{\n/* unfinished\nmore")])?
  assert result.issues.len() == 1 and result.issues[0].message == "invalid ZON: unterminated block comment at line 2"
}

test url_credentials_are_redacted_in_fields {
  let source = r""".{.dependencies=.{ .@"https://user:fixture-secret@example.org/name?token=fixture-secret"=.{.url="https://user:fixture-secret@example.org/a?token=fixture-secret", .hash="https://user:fixture-secret@example.org/hash?token=fixture-secret"} }}"""
  let result = zig.extract([model.input_content("build.zig.zon", source)])?
  assert result.edges.len() == 1 and result.issues.is_empty()
  assert "fixture-secret" not in json.encode(result)?
}

test unicode_digit_expression_matches_oracle {
  let result = zig.extract([model.input_content("build.zig.zon", ".{.dependencies=.{.foo=.{.path=²}}}")])?
  assert result.issues.is_empty() and result.edges.len() == 1
  assert result.edges[0].constraint == "²"
}
