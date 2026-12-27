##! Dashboard shell, static assets and safely rooted output replacement.
use dependency_explore as explore
use dependency_ui as ui

## Counts shown in the navigation.
export type Counts = {actions: Int, security: Int, outdated: Int, drift: Int, contested_roles: Int}

## Navigation shared by every dashboard page.
export pure navigation(counts: Counts) -> List[ui.NavGroup] {
  [
    {
      label: "Fleet",
      links: [
        {
          page: "index",
          label: "Overview",
          count: null,
        },
        {
          page: "eras",
          label: "Eras",
          count: null,
        },
        {
          page: "tiers",
          label: "Tiers",
          count: null,
        },
        {
          page: "campaigns",
          label: "Campaigns",
          count: null,
        },
        {
          page: "stack",
          label: "Stack",
          count: null,
        },
      ],
      heading: true,
    },
    {
      label: "Engineering",
      links: [
        {
          page: "repositories",
          label: "Repositories",
          count: null,
        },
        {
          page: "migration",
          label: "Migration",
          count: null,
        },
        {
          page: "ci",
          label: "CI",
          count: null,
        },
        {
          page: "progress",
          label: "Progress",
          count: null,
        },
      ],
      heading: true,
    },
    {
      label: "Dependencies",
      links: [
        {
          page: "world",
          label: "World",
          count: null,
        },
        {
          page: "explore",
          label: "Explore",
          count: null,
        },
        {
          page: "packages",
          label: "Packages",
          count: null,
        },
        {
          page: "licenses",
          label: "Licenses",
          count: null,
        },
        {
          page: "convergence",
          label: "Convergence",
          count: null,
        },
        {
          page: "weight",
          label: "Weight",
          count: null,
        },
      ],
      heading: true,
    },
    {
      label: "Maintenance",
      links: [
        {
          page: "todo",
          label: "To do",
          count: counts.actions,
        },
        {
          page: "security",
          label: "Security",
          count: counts.security,
        },
        {
          page: "outdated",
          label: "Upgrades",
          count: counts.outdated,
        },
        {
          page: "alignment",
          label: "Alignment",
          count: counts.drift,
        },
        {
          page: "choices",
          label: "Choices",
          count: counts.contested_roles,
        },
        {
          page: "coverage",
          label: "Coverage",
          count: null,
        },
      ],
      heading: true,
    },
    {
      label: "Inventory",
      links: [
        {
          page: "lines",
          label: "Lines",
          count: null,
        },
        {
          page: "changes",
          label: "Changes",
          count: null,
        },
      ],
      heading: true,
    },
  ]
}

## Wrap a trusted body in the standard shell.
export pure page(title: Str, id: Str, prefix: Str, body: Str, counts: Counts) -> Str {
  let active = if id == "repository" { "repositories" } else { id }
  let stylesheets = if id == "explore" { [prefix + "assets/atlas.css"] } else { [] }
  ui.shell(title, id, active, prefix, navigation(counts), body, search: id != "explore", tiers: id not in ["explore", "packages", "repository"], stylesheets:)
}

# Open each ancestor without following links, creating missing directories when requested.
proc open_components(top: FsRoot, parts: List[Path], create: Bool) -> Result[FsRoot, Error] {
  return Ok(top) when parts.is_empty()
  errdefer { top.close() }
  let name = parts[0].require(RelPath)?
  if ! top.exists(name, follow_symlinks: false) {
    fail "dashboard parent does not exist" unless create
    top.mkdir(name)
  }

  let before = top.stat(name)?
  fail "dashboard parent is not a directory or is a symlink" unless before.kind == "dir"
  let child = top.open_root(name)?
  errdefer { child.close() }
  let after = child.stat(p".")?
  fail "dashboard parent changed during inspection" when before.dev != after.dev or before.ino != after.ino
  top.close()
  open_components(child, parts[1..], create)
}

proc open_directory(directory: Path, create: Bool) -> Result[FsRoot, Error] {
  let absolute = path.absolute(directory)?.normalize()
  let relative = absolute.strip_prefix(p"/")?
  let parts = relative.components()
  let top = fs.open_root(p"/")?
  open_components(top, parts, create)
}

proc remove_contents(root: FsRoot) {
  loop {
    let listing = root.children(p".")?
    fail "dashboard directory enumeration failed" unless listing.enumeration_succeeded or listing.state == "truncated"
    for child in listing.children {
      let info = root.stat(child)?
      if info.kind == "dir" {
        let sub = root.open_root(child)?
        defer { sub.close() }
        let opened = sub.stat(p".")?
        fail "dashboard directory changed during removal" when info.dev != opened.dev or info.ino != opened.ino
        remove_contents(sub)
        let current = root.stat(child)?
        fail "dashboard directory changed during removal" when info.dev != current.dev or info.ino != current.ino
        root.remove(child, dir: true)
      } else {
        root.remove(child)
      }
    }

    break when listing.enumeration_succeeded
  }

  Ok()
}

## Prepare a fresh marked output tree. Reject source-root ancestors and symlinked paths.
export proc prepare(output: Path, root: Path) [fs, error] -> Result[Unit, Error] {
  let source = root.resolve()?
  let absolute = path.absolute(output)?.normalize()
  fail "refusing to replace source root or its ancestor" when source.starts_with(absolute)
  fail "refusing to replace filesystem root" when absolute == p"/"
  let assets = fs.open_root(source)?
  defer { assets.close() }
  for sheet in ["styles.css", "tokens.css", "layout.css", "data.css"] {
    let relative = fp"crates/stuff-catalog/assets/ui-dashboard/{sheet}".require(RelPath)?
    let info = assets.read_regular(relative)?
  }

  let parent = open_directory(absolute.parent(), true)?
  defer { parent.close() }
  let leaf = absolute.strip_prefix(absolute.parent())?
  if parent.exists(leaf, follow_symlinks: false) {
    let before = parent.stat(leaf)?
    fail "refusing to replace a directory that is not a dashboard" unless before.kind == "dir"
    let old = parent.open_root(leaf)?
    defer { old.close() }
    let opened = old.stat(p".")?
    fail "dashboard changed during inspection" when before.dev != opened.dev or before.ino != opened.ino
    let marker = old.read_regular(p".repomod-dashboard")?
    remove_contents(old)
    let current = parent.stat(leaf)?
    fail "dashboard changed during removal" when before.dev != current.dev or before.ino != current.ino
    parent.remove(leaf, dir: true)
  }

  parent.mkdir(leaf)
  let created = parent.stat(leaf)?
  fail "dashboard output changed during creation" unless created.kind == "dir"
  let directory = parent.open_root(leaf)?
  defer { directory.close() }
  let opened = directory.stat(p".")?
  fail "dashboard output changed during creation" when created.dev != opened.dev or created.ino != opened.ino
  directory.write_atomic(p".repomod-dashboard", "repomod deps render\n", replace: "regular_or_absent")
  Ok()
}

# Verify output identity and marker before any subsequent write.
proc open_output(output: Path) -> Result[FsRoot, Error] {
  let directory = open_directory(output, false)?
  errdefer { directory.close() }
  let marker = directory.read_regular(p".repomod-dashboard")?
  Ok(directory)
}

# Open or create a child directory while retaining the original capability.
proc child_directory(root: FsRoot, name: RelPath) -> Result[FsRoot, Error] {
  if ! root.exists(name, follow_symlinks: false) { root.mkdir(name) }
  let before = root.stat(name)?
  fail "dashboard asset directory is not a directory" unless before.kind == "dir"
  let child = root.open_root(name)?
  let after = child.stat(p".")?
  if before.dev != after.dev or before.ino != after.ino {
    child.close()
    fail "dashboard asset directory changed"
  }

  Ok(child)
}

# Copy one source file, refusing links at each source component.
proc copy_asset(source: FsRoot, src: RelPath, destination: FsRoot, dest: RelPath) {
  let data = source.read_regular(src, max_bytes: 16777216)?
  destination.write_atomic(dest, data.data, replace: "regular_or_absent")
  Ok()
}

## Copy the fixed assets and render search data below a verified output root.
export proc write_assets(
  output: Path,
  root: Path,
  generated: Map[Str, Str],
  index: List[explore.SearchEntry],
) [fs, error] -> Result[Unit, Error] {
  let dest = open_output(output)?
  defer { dest.close() }
  let source = fs.open_root(root)?
  defer { source.close() }
  let assets = child_directory(dest, p"assets")?
  defer { assets.close() }
  let vendor = child_directory(assets, p"vendor")?
  defer { vendor.close() }
  let sheets = child_directory(assets, p"ui-dashboard")?
  defer { sheets.close() }
  for name in ["app.css", "app.js", "lines.js", "weight.js", "stack.js", "atlas.js", "atlas.css"] {
    copy_asset(source, fp"repomod/dependencies/assets/{name}".require()?, assets, fp"{name}".require()?)
  }

  let source_vendor = source.open_root(p"repomod/dependencies/assets/vendor")?
  defer { source_vendor.close() }
  let listing = source_vendor.children(p".")?
  fail "vendor asset listing failed" unless listing.enumeration_succeeded
  for item in listing.children {
    let info = source_vendor.stat(item)?
    if info.kind == "file" { copy_asset(source_vendor, item, vendor, item) }
  }

  for name in ["styles.css", "tokens.css", "layout.css", "data.css"] {
    copy_asset(source, fp"crates/stuff-catalog/assets/ui-dashboard/{name}".require()?, sheets, fp"{name}".require()?)
  }

  for {key: name, value} in generated {
    assets.write_atomic(fp"{name}".require()?, value, replace: "regular_or_absent")
  }

  let template = source.read_regular(p"repomod/dependencies/assets/search.js", max_bytes: 16777216)?
  let text = template.data as Str
  let values: List[Map[Str, Str]] = [
    {purl: item.purl, name: item.name, ecosystem: item.ecosystem, label: item.label}
    for item in index
  ]
  let content = text.replace("__DEPS_INDEX__", with: ui.dump_js(values)?)
  assets.write_atomic(p"search.js", content, replace: "regular_or_absent")
  Ok()
}

## Write a page below the marked dashboard without following parent symlinks.
export proc write_page(output: Path, relative: Path, content: Str) [fs, error] -> Result[Path, Error] {
  let safe = relative.require(RelPath)?.normalize()
  fail "page path must name a file" when safe == p"."
  let dest = open_output(output)?
  let parent = safe.parent()
  let directory = open_components(dest, parent.components(), true)?
  defer { directory.close() }
  let leaf = safe.components()[-1].require(RelPath)?
  directory.write_atomic(leaf, content, replace: "regular_or_absent")
  Ok(output / safe)
}

# Count only regular generated files, without following any substituted links.
proc count_files(root: FsRoot) -> Result[Int, Error] {
  let listing = root.children(p".")?
  fail "dashboard directory enumeration failed" unless listing.enumeration_succeeded
  var total = 0
  for child in listing.children {
    let info = root.stat(child)?
    if info.kind == "dir" {
      let sub = root.open_root(child)?
      defer { sub.close() }
      let current = sub.stat(p".")?
      fail "dashboard directory changed while counting" when info.dev != current.dev or info.ino != current.ino
      total += count_files(sub)?
    } else if info.kind == "file" {
      total += info.size
    } else {
      fail "unexpected dashboard entry while counting"
    }
  }

  Ok(total)
}

## Sum the sizes of generated regular files, including the marker.
export proc total_bytes(output: Path) [fs, error] -> Result[Int, Error] {
  let directory = open_output(output)?
  defer { directory.close() }
  count_files(directory)
}
