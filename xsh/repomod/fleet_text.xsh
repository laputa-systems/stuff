##! Inline Markdown and visibility redaction for fleet dashboard text.
use dependency_ui as ui

## Repository names a dashboard may print, and the owners, full names and short names it must withhold.
export type Visibility = {
  shown: Set[Str],
  owners: Set[Str],
  hidden: Set[Str],
  short: Set[Str],
  ordinary: Set[Str],
  public_short: Set[Str],
  suspect: Regex,
}

const site = "https://github.com/laputa-systems/stuff/blob/main/"
const unnamed = "a repository not shown"
const word = rx"[A-Za-z0-9_.-]+"
const marked = rx"`[^`]+`"

# Words that read as prose; a hidden repository with one of these names is withheld only in code marks.
const prose = [
  "action", "agent", "app", "base", "bench", "book", "box", "build", "cache", "check", "cli", "client", "cloud", "code", "config",
  "core", "data", "deploy", "design", "discover", "docs", "explore", "forge", "home", "host", "image", "infra", "kernel", "lab",
  "library", "monitor", "notes", "patch", "plan", "play", "proxy", "report", "runner", "scripts", "search", "sentry", "server",
  "shell", "site", "stack", "store", "system", "test", "tests", "tool", "tools", "trace", "watch", "web", "work", "worker",
]

pure last(name: Str) -> Str { name.split("/")[-1].lower() }

## Build a visibility rule from the repositories confirmed visible and every catalogued name.
export pure visibility(shown: List[Str], catalogued: List[Str]) -> Visibility {
  let allowed = set.from([name.lower() for name in shown])
  let public_short = set.from([last(name) for name in shown])
  let hidden = [name.lower() for name in catalogued if name.lower() not in allowed]
  let short = [last(name) for name in hidden if last(name) not in public_short]
  let owners = set.from([name.split("/")[0].lower() for name in catalogued])
  let ordinary = set.from([name for name in short if name.count_chars() <= 3 or name in prose])
  Visibility(
    shown: allowed,
    owners:,
    hidden: set.from(hidden),
    short: set.from([name for name in short if name not in ordinary]),
    ordinary:,
    public_short:,
    suspect: suspects([loose(owner) + "(?:/|%2f|[.]github[.]io)" for owner in owners] + [
      if name in ordinary { "`" + loose(name) + "`" } else { loose(name) }
      for name in short
    ]),
  )
}

pure loose(name: Str) -> Str { rx"[_.-]".replace(name, with: "[_.-]") }

# One native scan that matches every text a rule could change, so clean text skips the word-by-word checks.
pure suspects(forms: List[Str]) -> Regex {
  return rx"[^\s\S]" when forms.is_empty()
  regex.compile("(?i)" + forms.join("|")) ?? rx""
}

pure tokens(text: Str) -> List[Str] {
  let flat = text.lower().replace("%2f", with: "/").replace(".github.io/", with: "/")
  let parts = rx"[^a-z0-9_./@-]+".replace(flat, with: " ").split(" ")
  collect {
    for part in parts {
      let segments = part.split("/")
      for index in range(segments.len() - 1) {
        let owner = rx"^[_.-]+".replace(segments[index], with: "")
        let name = rx"(?:[.]git)?[._-]*$".replace(segments[index + 1], with: "")
        yield owner + "/" + name when name != ""
      }
    }

    for group in rx"([a-z0-9-]+)/\{([^}]*)\}".find(flat) {
      let pieces = group.text.split("/{")
      for name in pieces[1].replace("}", with: "").split(",") { yield pieces[0] + "/" + name.trim() }
    }
  }
}

pure names_owner(text: Str, rule: Visibility) -> Bool {
  for token in tokens(text) {
    return true when token.split("/")[0] in rule.owners and token not in rule.shown
    return true when token.starts_with("@") and token[1..] in rule.hidden
  }

  false
}

pure short_word(value: Str, rule: Visibility) -> Bool {
  let name = rx"^[_.-]+|[_.-]+$".replace(value.lower(), with: "")
  return false when name in rule.public_short
  return true when name in rule.short
  let pieces = rx"[_.]".replace(name, with: "-").split("-")
  return false when pieces.len() == 1
  for candidate in rule.short {
    return true when "-" + rx"[_.]".replace(candidate, with: "-") + "-" in "-" + pieces.join("-") + "-"
  }

  false
}

pure ordinary_code(text: Str, rule: Visibility) -> Bool { text.replace("`", with: "").lower() in rule.ordinary }

pure names_short(text: Str, rule: Visibility) -> Bool {
  for hit in word.find(text) { return true when short_word(hit.text, rule) }
  for hit in marked.find(text) { return true when ordinary_code(hit.text, rule) }
  false
}

## Whether text names a repository that is not confirmed visible, in full or by its short name.
export pure names_hidden(text: Str, rule: Visibility) -> Bool {
  rule.suspect.matches(text) and (names_owner(text, rule) or names_short(text, rule))
}

## Replace each hidden repository name, and any URL that contains one, before text is rendered.
export pure redact(text: Str, rule: Visibility) -> Str {
  return text unless names_hidden(text, rule)
  var output = text
  for hit in rx"\]\([^)\s]+\)".find(text) {
    output = output.replace(hit.text, with: "]") when names_hidden(hit.text, rule)
  }

  for hit in rx"""https?://[^\s)\]>"'`]+""".find(output) {
    output = output.replace(hit.text, with: "(source not shown)") when names_hidden(hit.text, rule)
  }

  for hit in rx"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+".find(output) {
    output = output.replace(hit.text, with: unnamed) when names_owner(hit.text, rule)
  }

  for hit in marked.find(output) {
    output = output.replace(hit.text, with: unnamed) when ordinary_code(hit.text, rule)
  }

  var kept = ""
  var rest = output
  for hit in word.find(output) {
    let pieces = rest.split(hit.text)
    kept += pieces[0] + (if short_word(hit.text, rule) { unnamed } else { hit.text })
    rest = pieces[1..].join(hit.text)
  }

  output = kept + rest
  if names_hidden(output, rule) { "(text withheld: it names a repository not shown)" } else { output }
}

pure resolve(target: Str, document: Str) -> Str {
  return target when target.starts_with("https://")
  return site + document + target when target.starts_with("#")
  let fields = target.split("#")
  let base = document.split("/")
  var parts = base[..base.len() - 1]
  for part in fields[0].split("/") {
    if part == ".." {
      parts = if parts.is_empty() { parts } else { parts[..parts.len() - 1] }
    } else if part not in ["", "."] {
      parts += [part]
    }
  }

  site + parts.join("/") + (if fields.len() > 1 { "#" + fields[1..].join("#") } else { "" })
}

## Render an external link, or plain text when the address is not HTTPS.
export pure link(label: Str, url: Str) -> Str {
  return ui.escape(label) unless url.starts_with("https://")
  f"<a href=\"{ui.escape(url)}\">{ui.escape(label)}</a>"
}

## Render inline Markdown as escaped HTML, resolving links from a repository document path.
export pure inline(text: Str, document: Str) -> Str {
  let pattern = rx"`([^`]+)`|\[([^\]]+)\]\(([^)\s]+)\)|\*\*([^*]+)\*\*"
  var rest = text
  var output = ""
  while true {
    let found = pattern.captures(rest)
    break when found.is_empty()
    let pieces = rest.split(found[0])
    output += ui.escape(pieces[0])
    rest = pieces[1..].join(found[0])
    output += if found[0].starts_with("`") {
      f"<code>{ui.escape(found[1])}</code>"
    } else if found[0].starts_with("[") {
      link(found[2].replace("`", with: ""), resolve(found[3], document))
    } else {
      f"<strong>{ui.escape(found[4])}</strong>"
    }
  }

  output + ui.escape(rest)
}

## Drop Markdown markers, leaving the readable words.
export pure plain(text: Str) -> Str {
  var output = text
  while true {
    let found = rx"\[([^\]]+)\]\([^)\s]+\)".captures(output)
    break when found.is_empty()
    output = output.replace(found[0], with: found[1])
  }

  output.replace("`", with: "").replace("**", with: "")
}
