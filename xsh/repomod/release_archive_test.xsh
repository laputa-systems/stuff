##! Release archive policy against disposable repositories.

use fleet.intent
use release_archive

pure policy() -> intent.Object {
  let empty: List[intent.Object] = []
  {
    archive: {
      exemptions: [
        {
          repository: "laputa-systems/python-build",
          pattern: "cpython-*-install_only_stripped.tar.gz",
        },
        {
          repository: "*",
          pattern: "*.whl",
        },
      ],
      path_exemptions: empty,
    },
  }
}

proc write(root: Path, relative: Str, text: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(text)
}

proc setup(root: Path, text: Str) {
  write(
    root,
    ".github/workflows/release.yml",
    "jobs:\n  release:\n    steps:\n      - run: |\n          gh release create v1\n" + text + "\n",
  )
}

test reports_nonstandard_constructs [fs, error] { |ctx|
  for command in [
    "zip -9 --junk-paths dist/demo.zip demo",
    "ditto -c -k demo dist/demo.zip",
    "zipfile.ZipFile('dist/demo.zip', 'w')",
    "tar czf dist/demo.tar.gz demo",
    "gh release upload v1 dist/demo.tar.zst",
    "gh release upload v1 dist/demo.tar",
    "tools/make-archive dist/demo.zip demo",
  ] {
    setup(ctx.temp_root, "          " + command)
    let rows = release_archive.check_with_policy(ctx.temp_root, "laputa-systems/demo", ["tool"], false, policy())?
    assert rows.len() == 1, f"{command}: {rows.len()}"
    assert rows[0].line == 6 and rows[0].message == f"release archive must be tar.xz: {command}"
  }
}

test skips_install_and_valid_tar_xz [fs, error] { |ctx|
  for command in [
    "apk add --no-cache bash file tar zstd",
    "apt-get install -y curl tar libxkbcommon-dev",
    "tar --sort=name -cJf dist/demo.tar.xz -C dist/demo demo",
    "gh release create v1 dist/*.tar.xz",
  ] {
    setup(ctx.temp_root, "          " + command)
    assert release_archive.check_with_policy(ctx.temp_root, "laputa-systems/demo", ["tool"], false, policy())?.is_empty(), command
  }
}

test asset_upload_and_exemptions [fs, error] { |ctx|
  setup(ctx.temp_root, "      - uses: softprops/action-gh-release@v2\n        with:\n          files: dist/*.zip")
  let rows = release_archive.check_with_policy(ctx.temp_root, "laputa-systems/demo", [], false, policy())?
  assert rows.len() == 1 and rows[0].line == 8 and rows[0].message == "release archive must be tar.xz: files: dist/*.zip"
  setup(ctx.temp_root, "          gh release upload v1 cpython-3-install_only_stripped.tar.gz")
  assert release_archive.check_with_policy(ctx.temp_root, "laputa-systems/python-build", [], false, policy())?.is_empty()
}

test traverses_scripts_and_called_workflows [fs, error] { |ctx|
  setup(ctx.temp_root, "          ./scripts/package.sh\n      - uses: ./.github/workflows/build.yml")
  write(ctx.temp_root, "scripts/package.sh", "#!/bin/sh\nzip -9 out.zip bin\n")
  write(
    ctx.temp_root,
    ".github/workflows/build.yml",
    "jobs:\n  build:\n    steps:\n      - uses: actions/upload-artifact@v4\n        with:\n          path: release.tar.gz\n",
  )
  let rows = release_archive.check_with_policy(ctx.temp_root, "laputa-systems/demo", [], false, policy())?
  assert rows.len() == 2
  assert rows[0].file == ".github/workflows/build.yml" and rows[0].line == 6
  assert rows[1].file == "scripts/package.sh" and rows[1].line == 2
}

test cargo_dist_and_continuations [fs, error] { |ctx|
  setup(
    ctx.temp_root,
    "          cargo-dist plan\n          tar --sort=name \\\n            -C stage -czf out.tar.gz file",
  )
  write(ctx.temp_root, "dist-workspace.toml", "[dist]\nunix-archive = \".zip\"\n")
  let rows = release_archive.check_with_policy(ctx.temp_root, "acme/demo", [], false, policy())?
  assert rows.len() == 2
  assert rows[0].line == 7 and rows[0].message == "release archive must be tar.xz: tar --sort=name  -C stage -czf out.tar.gz file"
  assert rows[1].file == "dist-workspace.toml" and rows[1].line == 2 and rows[1].message == "cargo-dist unix-archive is .zip"
}

test path_exemptions_and_private [fs, error] { |ctx|
  let settings: intent.Object = {
    archive: {
      exemptions: [],
      path_exemptions: [
        {
          repository: "Laputa-Systems/demo",
          paths: [
            "tools/*.py",
          ],
          reason: "npm-pack build inputs",
        },
      ],
    },
  }
  setup(ctx.temp_root, "          python3 tools/pack.py\n          zip -9 dist/demo.zip demo")
  write(
    ctx.temp_root,
    "tools/pack.py",
    "import tarfile\nwith tarfile.open(fileobj=compressed, mode=\"w\") as bundle:\n    pass\n",
  )
  let rows = release_archive.check_with_policy(ctx.temp_root, "laputa-systems/demo", [], false, settings)?
  assert rows.len() == 2 and rows[0].severity == "error" and rows[1].severity == "info"
  assert rows[1].message == "1 finding exempted under tools/*.py: npm-pack build inputs"
  assert release_archive.check_with_policy(ctx.temp_root, "laputa-systems/demo", [], true, settings)?.is_empty()
}

test stale_exemptions_and_matching_recursive_patterns [fs, error] { |ctx|
  let settings: intent.Object = {
    archive: {
      exemptions: [],
      path_exemptions: [
        {
          repository: "laputa-systems/demo",
          paths: [
            "tools/**/pack.py",
          ],
          reason: "build inputs",
        },
        {
          repository: "laputa-systems/demo",
          paths: [
            "scripts/**",
          ],
          reason: "other",
        },
      ],
    },
  }
  setup(ctx.temp_root, "          python3 tools/pack.py")
  write(
    ctx.temp_root,
    "tools/pack.py",
    "import tarfile\nwith tarfile.open(fileobj=compressed, mode=\"w\") as bundle:\n    pass\n",
  )
  let rows = release_archive.check_with_policy(ctx.temp_root, "laputa-systems/demo", [], false, settings)?
  assert rows.len() == 2 and rows[0].severity == "info" and rows[1].severity == "warning"
  assert rows[1].message == "stale exemption under scripts/**: it exempts no finding; remove it (other)"
}

test make_target_and_symlinked_scripts [fs, process, error] { |ctx|
  setup(ctx.temp_root, "          make package\n          ./scripts/linked.sh")
  write(ctx.temp_root, "Makefile", "other:\n\ttrue\n\npackage:\n\tzip -9 dist/demo.zip bin\n")
  let link = ctx.temp_root / "scripts" / "linked.sh"
  link.parent().mkdir()
  let outside = ctx.temp_root / "outside"
  write(ctx.temp_root, "outside", "zip -9 external.zip bin\n")
  let made = run.capture --text ln -s $outside $link
  assert made.status.ok
  let rows = release_archive.check_with_policy(ctx.temp_root, "laputa-systems/demo", [], false, policy())?
  assert rows.len() == 1 and rows[0].file == "Makefile" and rows[0].line == 5
}

test no_release_and_private_repository_do_not_scan [fs, error] { |ctx|
  let settings: intent.Object = {
    archive: {
      exemptions: [],
      path_exemptions: [
        {
          repository: "acme/demo",
          paths: [
            "tools/pack.py",
          ],
          reason: "build inputs",
        },
      ],
    },
  }
  let rows = release_archive.check_with_policy(ctx.temp_root, "acme/demo", [], false, settings)?
  assert rows.len() == 1 and rows[0].severity == "warning"
  assert release_archive.check_with_policy(ctx.temp_root, "acme/demo", [], true, settings)?.is_empty()
}

test reads_production_policy [fs, env, error] { |ctx|
  setup(ctx.temp_root, "          gh release upload v1 cpython-3-install_only_stripped.tar.gz")
  assert release_archive.check(ctx.temp_root, "laputa-systems/python-build", [], false)?.is_empty()
}
