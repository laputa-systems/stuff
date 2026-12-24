##! Security and remediation sections for the dependency dashboard.
use casefold
use dependency_insights as insights
use dependency_links as links
use dependency_triage as triage
use dependency_ui as ui

pure plural(n: Int, singular: Str, plural_word: Str) -> Str {
  if n == 1 { f"{n} {singular}" } else { f"{n} {plural_word}" }
}

## Display only the final segment of a repository name.
export pure short_repository(value: Str) -> Str { value.split("/")[-1] }

pure repo_anchor(value: Str, prefix = "") -> ui.Html {
  ui.html(
    "<a href=\"{}repos/{}/index.html\">{}</a>",
    [ui.escape(prefix), ui.escape(value), ui.escape(short_repository(value))],
  )
}

## Render up to four repository links and a disclosure for the remainder.
export pure repository_names(values: List[Str], prefix = "") -> ui.Html {
  let shown = if values.len() > 4 { values[..4] } else { values }
  let initial = ui.join([repo_anchor(name, prefix) for name in shown], ", ")
  return initial when values.len() <= 4
  let hidden = [repo_anchor(name, prefix) for name in values[4..]]
  ui.html(
    "{} <details><summary>+{} more</summary>{}</details>",
    [initial, ui.escape(f"{hidden.len()}"), ui.join(hidden, ", ")],
  )
}

pure security_card(action: triage.Action) -> Result[ui.Html, Error] {
  guard let purl = action.purl else { fail f"security action has no package: {action.subject}" }
  let title = links.package_link(purl, "", action.subject)
  let body = ui.html(
    "<div class=\"card-change\">{}</div><div class=\"card-foot\">{} · {}</div>",
    [ui.escape(action.change), repository_names(action.repositories), ui.escape(action.step)],
  )
  let advisory = plural(action.details.len(), "advisory", "advisories")
  let tone: ui.Tone = if action.blocked { .ToneWarn } else { .ToneBad }
  Ok(ui.card(title, body, meta: ui.badge(advisory, tone)))
}

## Render ready and blocked security groups for overview pages.
export pure security_groups(actions: List[triage.Action]) -> Result[List[ui.Html], Error] {
  let ready = [action for action in actions if ! action.blocked]
  let blocked = [action for action in actions if action.blocked]
  let groups: List[ui.Html] = collect {
    if ! ready.is_empty() {
      yield ui.group_section(
        "Fix now",
        ui.card_grid([security_card(action)? for action in ready]),
        count: ready.len(),
        note: "Vulnerable, with a clean upgrade available",
      )
    }

    if ! blocked.is_empty() {
      yield ui.group_section(
        "Decide",
        ui.card_grid([security_card(action)? for action in blocked]),
        count: blocked.len(),
        note: "Vulnerable, with no clean upgrade. Replace the package or accept the risk.",
      )
    }
  }
  Ok(groups)
}

pure command_card(action: triage.Action) -> ui.Html {
  let label = if action.kind == .Unreadable {
    "Unreadable"
  } else if action.kind == .Lockfile {
    "Lockfile"
  } else if action.kind == .Tooling {
    "Tooling"
  } else if action.kind == .Migrate {
    "Migrate"
  } else {
    "Routine"
  }
  let tone: ui.Tone = if action.kind == .Unreadable {
    .ToneBad
  } else if action.kind == .Lockfile {
    .ToneWarn
  } else {
    .ToneNeutral
  }
  let command = if let value = action.command {
    ui.html("<div class=\"command-line\"><code>{}</code>{}</div>", [ui.escape(value), ui.copy_button(value)])
  } else {
    ui.html("<div class=\"card-change\">{}</div>", [ui.escape(action.step)])
  }
  let reach = ui.escape(plural(action.repositories.len(), "repository", "repositories"))
  let body = ui.html("{}<div class=\"card-foot\">{}: {}</div>", [command, reach, repository_names(action.repositories)])
  ui.card(ui.html("<span>{}</span>", [ui.escape(action.subject)]), body, meta: ui.badge(label, tone, dot: true))
}

## Render non-security actions as a single task group.
export pure command_group(actions: List[triage.Action]) -> ui.Html {
  let found = [action for action in actions if action.kind != .Security]
  return ui.blank when found.is_empty()
  ui.group_section(
    "Clear in one pass",
    ui.card_grid([command_card(action) for action in found], wide: true),
    count: found.len(),
    note: "Each of these is one task across many repositories",
  )
}

pure security_repository_card(name: Str, actions: List[triage.Action]) -> ui.Html {
  let lines = [
    ui.Line(
      primary: if let purl = action.purl {
        links.package_link(purl, "", action.subject)
      } else {
        ui.escape(action.subject)
      },
      detail: ui.escape(action.change + " · " + action.step),
      badge: if action.blocked {
        ui.badge("Blocked", .ToneWarn)
      } else {
        ui.blank
      },
      tip: action.details.join(", "),
    )
    for action in actions
  ]
  ui.card(repo_anchor(name), ui.lines(lines), meta: ui.badge(plural(actions.len(), "package", "packages"), .ToneBad))
}

pure ordered(groups: Map[Str, List[triage.Action]], insertion: List[Str]) -> List[Str] {
  var names = []
  for name in insertion {
    var index = 0
    while index < names.len() and (groups[names[index]].len() > groups[name].len() or (groups[names[index]].len() == groups[name].len() and casefold.fold(
      names[index],
    ) <= casefold.fold(name))) { index += 1 }

    names = [@names[..index], name, @names[index..]]
  }

  names
}

## Report how many vulnerable versions occur in each supplied fork.
export pure fork_exposure(vulnerable: List[insights.Vulnerable], forks: List[Str]) -> Map[Str, List[Str]] {
  var exposure: Map[Str, List[Str]] = {}
  for name in forks { exposure = exposure.set(name, []) }
  for item in vulnerable {
    let repositories = set.from(item.direct_in + item.transitive_in)
    for name in repositories {
      if name in exposure {
        exposure = exposure.set(name, [@exposure.get(name) ?? [], item.component.display_name + "@" + item.version])
      }
    }
  }

  exposure
}

## Rank affected forks by number of affected versions and repository name.
export pure ordered_exposed(exposure: Map[Str, List[Str]]) -> List[Str] {
  var names = []
  for name in exposure.keys() {
    continue when exposure[name].is_empty()
    var index = 0
    while index < names.len() and (exposure[names[index]].len() > exposure[name].len() or (exposure[names[index]].len() == exposure[name].len() and casefold.fold(
      names[index],
    ) <= casefold.fold(name))) { index += 1 }

    names = [@names[..index], name, @names[index..]]
  }

  names
}

## Summarize vulnerable forks without including them in owned work.
export pure forks_panel(vulnerable: List[insights.Vulnerable], forks: List[Str]) -> ui.Html {
  let exposure = fork_exposure(vulnerable, forks)
  let names = ordered_exposed(exposure)
  return ui.blank when names.is_empty()
  let chips = ui.chip_links(
    [
      ui.chip_link(
        short_repository(name),
        f"repos/{name}/index.html",
        exposure[name].len(),
        tip: (exposure[name] |> sort |> collect()).join(", "),
      )
      for name in names
    ],
  )
  ui.collapsed_panel(
    "Forks",
    chips,
    meta: ui.escape(f"{names.len()} of {forks.len()} carry vulnerable versions"),
    panel_id: "forks",
  )
}

## Render the security page body from the selected actions and fork evidence.
export proc page(
  actions: List[triage.Action],
  vulnerable: List[insights.Vulnerable],
  forks: List[Str],
  fetched_at: Float?,
) -> Result[ui.Html, Error] {
  let security = [action for action in actions if action.kind == .Security]
  let blocked = [action for action in security if action.blocked].len()
  var by_repository: Map[Str, List[triage.Action]] = {}
  let insertion: List[Str] = collect {
    for action in security {
      for name in action.repositories {
        yield name when name not in by_repository
        by_repository = by_repository.set(name, (by_repository.get(name) ?? []) + [action])
      }
    }
  }
  var stamp = "no registry data"
  if let value = fetched_at {
    let millis = (value * 1000.0).floor()?
    stamp = "registry data from " + time.format_ms(millis, "%Y-%m-%d", utc: true)?
  }

  var body = [ui.page_header("Security", ui.escape("Known vulnerable versions, by repository · " + stamp))]
  if ! security.is_empty() {
    let tiles: List[ui.Tile] = [
      {
        value: f"{security.len()}",
        label: "Packages",
        note: "with known advisories",
        href: "#repositories",
        tone: .ToneBad,
      },
      {
        value: f"{by_repository.len()}",
        label: "Repositories",
        note: "need a change",
        href: "#repositories",
        tone: null,
      },
      {
        value: f"{blocked}",
        label: "No clean upgrade",
        note: "replace or accept",
        href: "#repositories",
        tone: if blocked > 0 { .ToneWarn } else { null },
      },
    ]
    body += [ui.status_strip(tiles)]
    let names = ordered(by_repository, insertion)
    let cards = [security_repository_card(name, by_repository[name]) for name in names]
    body += [ui.group_section("Your repositories", ui.card_grid(cards), count: names.len(), group_id: "repositories")]
  } else if fetched_at != null {
    body += [ui.panel("Your repositories", ui.empty_state("No known vulnerabilities"), flush: true)]
  } else {
    body += [ui.panel("Your repositories", ui.html("<p class=\"unknown\">not checked</p>"), flush: true)]
  }

  body += [forks_panel(vulnerable, forks)]
  Ok(ui.join(body, "\n"))
}
