use api
use intent
use views

let wire = io.stdin_text()?
let raw = codec.decode("json", wire)?
let fixture = raw.require(intent.Object)?
let data = intent.object_at(fixture, "intent")?
let request = intent.object_at(fixture, "request")?
let revision = intent.intent_revision(data)?

if intent.field(request, "op") is "apply" {
  let changes = api.desired_state(data, request)?
  print (codec.encode("json", changes)?)
} else {
  let facts = intent.object_at(fixture, "facts")?
  let as_of = intent.field(fixture, "as_of").require(Str)?
  let normalized = views.normalize_snapshot(request, views.inventory(data)?)?
  let result = views.project(data, revision, facts, normalized, as_of)?
  print (codec.encode("json", result)?)
}
