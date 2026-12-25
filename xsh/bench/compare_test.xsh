##! Benchmark summaries, run order and the regression verdict.

use compare

pure runs(cpu: List[Int]) -> List[compare.Run] { [compare.Run(wall_us: 1, cpu_us: value, peak_bytes: 1) for value in cpu] }

test spread_takes_the_middle_of_odd_and_even_samples {
  assert compare.spread([9, 1, 5])? == compare.Spread(median: 5, low: 1, high: 9)
  assert compare.spread([4, 1, 2, 9])? == compare.Spread(median: 3, low: 1, high: 9)
  assert compare.spread([]) is Err(_)
}

test each_tree_runs_first_in_half_of_the_rounds {
  assert [compare.order(round)[0] for round in range(4)] == [compare.Base, compare.New, compare.Base, compare.New]
  assert [compare.order(round)[1] for round in range(4)] == [compare.New, compare.Base, compare.New, compare.Base]
}

test growth_compares_the_fastest_runs_and_ignores_a_slow_outlier {
  assert compare.growth(runs([1000, 1010, 5000]), runs([1050, 9000, 1060]))? == 50
  assert compare.growth(runs([1000]), runs([900]))? == -100
  assert compare.growth(runs([0]), runs([900])) is Err(_)
}

test only_growth_above_the_limit_is_a_regression {
  assert ! compare.regressed(100, 10)
  assert compare.regressed(101, 10)
  assert ! compare.regressed(-500, 10)
}

test percent_keeps_the_sign_below_one_percent {
  assert [compare.percent(change) for change in [-5, 0, 7, 123]] == ["-0.5%", "+0.0%", "+0.7%", "+12.3%"]
}
