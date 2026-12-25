##! Install bubblewrap in a GitHub Actions Linux runner and prove that a sandbox can start another.

cli main() {
  run sudo apt-get update -q
  run sudo apt-get install -y bubblewrap
  let restriction = p"/proc/sys/kernel/apparmor_restrict_unprivileged_userns"
  if restriction.exists() { run sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 }
  # Ubuntu's AppArmor profile for bwrap takes every capability from what bwrap starts, so a bwrap
  # inside deploy/offline.sh could not create its namespaces.
  let profile = p"/etc/apparmor.d/bwrap-userns-restrict"
  if profile.exists() { run sudo apparmor_parser --remove $profile }
  run sh deploy/offline.sh bwrap --unshare-user --unshare-net --unshare-pid --dev-bind / / --proc /proc true
}
