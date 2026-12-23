##! The scheduled entry of the registry watch; watch.xsh describes it.
use fleet.github
use watch

cli main(state: Path) [fs, net, process, env, time, error, io] {
  exit watch.watch(state, watch.public_edge, github.client(), 20s)?
}
