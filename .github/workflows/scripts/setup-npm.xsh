##! Install the npm release the musl image pins below DESTINATION and print the directory for PATH.

use npm_release

cli main(destination: Path) {
  let bin = npm_release.setup(p"deploy/musl-linux.Dockerfile", path.absolute(destination)?)?
  print $bin
}
