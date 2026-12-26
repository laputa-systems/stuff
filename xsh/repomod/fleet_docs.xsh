##! Read the fleet's strategy tables from the documents that own them.
use fleet_text as text

## Documents read, relative to the repository root.
export const documents = ["docs/north-star.md", "docs/roadmap.md", "docs/stack.md", "docs/fleet.md"]

## One of the six eras, with the roadmap's account of existing work that advances it.
export type Era = {number: Int, name: Str, objective: Str, progress: Str, existing: Str}

## A prospective step toward an era; no step is approved work by being listed.
export type Step = {id: Str, title: Str, era: Int, done: Str}

## A north star phase and what is approved for it, in the document's words.
export type Phase = {title: Str, done: Str, work: Str}

## An investment tier in the fleet guide's words.
export type Tier = {number: Int, purpose: Str, posture: Str}

## One layer of the owned stack.
export type Layer = {name: Str, contents: Str, slot: Str}

## One roadmap Sequence row; `requires` holds the rows its prerequisites name.
export type Item = {
  id: Str,
  campaign: Str,
  files: Str,
  prerequisites: Str,
  acceptance: Str,
  requires: List[Str],
}

## Strategy facts projected onto the dashboard.
export type Docs = {
  eras: List[Era],
  focus: Str,
  steps: List[Step],
  phases: List[Phase],
  layers: List[Layer],
  tiers: List[Tier],
  sequence: List[Item],
}

pure cells(line: Str) -> List[Str] {
  let trimmed = line.trim()
  let inner = trimmed[1..trimmed.count_chars() - 1]
  [part.replace("\u{1}", with: "|").trim() for part in inner.replace("\\|", with: "\u{1}").split("|")]
}

## Read the first Markdown table after a heading, failing when its columns are not the expected ones.
export pure table(source: Str, heading: Str, columns: List[Str], document: Str) -> Result[List[List[Str]], Error] {
  var state = 0
  let rows: List[List[Str]] = collect {
    for line in source.split("\n") {
      if state == 0 {
        state = 1 when line == heading
        continue
      }

      let row = line.trim().starts_with("|")
      if state == 1 {
        break when line.starts_with("#")
        continue unless row
        let found = cells(line)
        fail f"{document}: {heading} has columns {found.join(", ")}" unless found == columns
        state = 2
        continue
      }

      break unless row
      if state == 2 {
        state = 3
        continue
      }

      let found = cells(line)
      fail f"{document}: a row under {heading} has {found.len()} cells: {found[0]}" unless found.len() == columns.len()
      yield found
    }
  }
  fail f"{document}: no table under {heading}" when rows.is_empty()
  Ok(rows)
}

pure numbered(value: Str, document: Str) -> Result[Int, Error] {
  let found = rx"^([1-6])\. ".captures(value)
  fail f"{document}: era row does not start with a number from 1 to 6: {value}" when found.is_empty()
  found[1].parse_int()
}

pure eras(star: Str, roadmap: Str) -> Result[List[Era], Error] {
  let declared = table(
    star,
    "## Six eras of the fleet",
    ["Era", "Objective", "What progress looks like"],
    documents[0],
  )?
  let framing = table(
    roadmap,
    "## Strategic era framing",
    ["Era", "Existing work that advances it"],
    documents[1],
  )?
  let existing = {[numbered(row[0], documents[1])?]: row[1] for row in framing}
  let result: List[Era] = collect {
    for row in declared {
      let number = numbered(row[0], documents[0])?
      fail f"{documents[1]}: era {number} has no framing row" unless number in existing
      yield Era(number:, name: row[0][3..], objective: row[1], progress: row[2], existing: existing.get(number)?)
    }
  }
  fail f"{documents[0]}: expected eras 1 to 6 in order" unless [era.number for era in result] == [1, 2, 3, 4, 5, 6]
  Ok(result)
}

pure steps(star: Str) -> Result[List[Step], Error] {
  let rows = table(star, "### The way there", ["Step", "Done when"], documents[0])?
  let result: List[Step] = collect {
    for row in rows {
      let found = rx"^([LK])([0-9]+)\. (.+)$".captures(row[0])
      fail f"{documents[0]}: unrecognized step {row[0]}" when found.is_empty()
      yield Step(id: found[1] + found[2], title: found[3], era: if found[1] == "L" { 5 } else { 6 }, done: row[1])
    }
  }
  Ok(result)
}

pure focus(star: Str) -> Result[Str, Error] {
  for line in star.split("\n") {
    return Ok(line.trim()) when line.starts_with("Our current strategic center of gravity")
  }

  fail f"{documents[0]}: no paragraph states the current strategic center of gravity"
}

pure sequence(roadmap: Str) -> Result[List[Item], Error] {
  let rows = table(
    roadmap,
    "## Sequence",
    ["ID", "Campaign", "Owned files", "Prerequisites", "Acceptance command or evidence"],
    documents[1],
  )?
  let ids = set.from([row[0] for row in rows])
  fail f"{documents[1]}: Sequence repeats an ID" unless ids.len() == rows.len()
  Ok(
    [
      Item(
        id: row[0],
        campaign: row[1],
        files: row[2],
        prerequisites: row[3],
        acceptance: row[4],
        requires: [
          id
          for id in set.from([hit.text for hit in rx"[A-Z][A-Z0-9]*(?:-[A-Z0-9]+)*".find(row[3])]).to_list()
          if id in ids and id != row[0]
        ],
      )
      for row in rows
    ],
  )
}

pure tiers(guide: Str) -> Result[List[Tier], Error] {
  let rows = table(guide, "### Investment tiers", ["Tier", "Purpose", "Dispatch posture"], documents[3])?
  for row in rows { fail f"{documents[3]}: tier {row[0]} is not a number" unless rx"^[0-9]+$".matches(row[0]) }
  let found = [Tier(number: row[0] as Int, purpose: row[1], posture: row[2]) for row in rows]
  fail f"{documents[3]}: expected tiers 1 to 4 in order" unless [row.number for row in found] == [1, 2, 3, 4]
  Ok(found)
}

## Load every strategy table, or fail naming the document and section that changed shape.
export proc load(root: Path) [fs, error] -> Result[Docs, Error] {
  let star = (root / documents[0]).read_text()?
  let roadmap = (root / documents[1]).read_text()?
  let stack = (root / documents[2]).read_text()?
  let layers = table(stack, "## Shape", ["Layer", "Contents", "The slot it fills"], documents[2])?
  let phases = table(star, "## Phases", ["Phase", "Done when", "Work"], documents[0])?
  Ok(
    Docs(
      eras: eras(star, roadmap)?,
      focus: focus(star)?,
      steps: steps(star)?,
      phases: [Phase(title: row[0], done: row[1], work: row[2]) for row in phases],
      layers: [Layer(name: row[0], contents: row[1], slot: row[2]) for row in layers],
      tiers: tiers((root / documents[3]).read_text()?)?,
      sequence: sequence(roadmap)?,
    ),
  )
}

## Withhold hidden repository names from every document field.
export pure visible(docs: Docs, rule: text.Visibility) -> Docs {
  Docs(
    eras: [
      Era(
        number: era.number,
        name: era.name,
        objective: text.redact(era.objective, rule),
        progress: text.redact(era.progress, rule),
        existing: text.redact(era.existing, rule),
      )
      for era in docs.eras
    ],
    focus: text.redact(docs.focus, rule),
    steps: [Step(id: step.id, title: text.redact(step.title, rule), era: step.era, done: text.redact(step.done, rule)) for step in docs.steps],
    phases: [
      Phase(
        title: text.redact(phase.title, rule),
        done: text.redact(phase.done, rule),
        work: text.redact(phase.work, rule),
      )
      for phase in docs.phases
    ],
    layers: [
      Layer(
        name: layer.name,
        contents: text.redact(layer.contents, rule),
        slot: text.redact(layer.slot, rule),
      )
      for layer in docs.layers
    ],
    tiers: docs.tiers,
    sequence: [
      Item(
        id: item.id,
        campaign: text.redact(item.campaign, rule),
        files: text.redact(item.files, rule),
        prerequisites: text.redact(item.prerequisites, rule),
        acceptance: text.redact(item.acceptance, rule),
        requires: item.requires,
      )
      for item in docs.sequence
    ],
  )
}
