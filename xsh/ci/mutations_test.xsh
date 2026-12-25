##! Every mutation still has one place to apply and a test to detect it.
use mutations

test every_change_has_one_site_and_an_existing_witness { |ctx|
  for change in mutations.changes {
    let source = (ctx.core_dir / f"{change.source}.xsh").read_text()?
    assert source.split(change.before).len() == 2, change.shard
    let parts = change.witness.split("::")
    let witness = (ctx.core_dir / "repomod" / parts[0]).read_text()?
    assert f"\ntest {parts[1]} " in witness, change.witness
  }
}
