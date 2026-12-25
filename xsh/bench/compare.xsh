##! Summaries and the regression verdict for benchmark samples of two source trees.

## One finished run: wall and CPU time in microseconds and peak memory in bytes. CPU time covers
## the whole process tree. Peak memory is that of its largest process.
export type Run = {wall_us: Int, cpu_us: Int, peak_bytes: Int}

## The middle, smallest and largest of a list of values.
export type Spread = {median: Int, low: Int, high: Int}

## Summarize a nonempty list of values.
export pure spread(values: List[Int]) -> Result[Spread, Error] {
  fail "no samples" when values.is_empty()
  let sorted = values |> sort |> collect()
  let middle = sorted.len() / 2
  let median = if sorted.len() % 2 == 1 { sorted[middle] } else { (sorted[middle - 1] + sorted[middle]) / 2 }
  Ok(Spread(median:, low: sorted[0], high: sorted[-1]))
}

## One side of a comparison.
export enum Tree { Base, New }

## The run order of the trees in a round. It alternates, so a host that slowly gets busier or
## quieter does not favour one tree.
export pure order(round: Int) -> List[Tree] {
  if round % 2 == 0 { [.Base, .New] } else { [.New, .Base] }
}

## The CPU growth from base to new in tenths of a percent, from the fastest run of each: other load
## on the host only adds CPU time to a run.
export pure growth(base: List[Run], new: List[Run]) -> Result[Int, Error] {
  let before = spread([sample.cpu_us for sample in base])?.low
  let after = spread([sample.cpu_us for sample in new])?.low
  fail "a base run used no CPU time" when before == 0
  Ok((after - before) * 1000 / before)
}

## Whether a growth in tenths of a percent is above a limit in percent.
export pure regressed(change: Int, limit: Int) -> Bool { change > limit * 10 }

## A growth in tenths of a percent as signed text.
export pure percent(change: Int) -> Str {
  let size = if change < 0 { -change } else { change }
  f"{if change < 0 { "-" } else { "+" }}{size / 10}.{size % 10}%"
}
