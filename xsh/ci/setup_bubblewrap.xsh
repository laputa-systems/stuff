##! Install bubblewrap in a GitHub Actions Linux runner and prove that it can start a sandbox.

cli main() {
  run sudo apt-get update -q
  run sudo apt-get install -y bubblewrap
  let restriction = p"/proc/sys/kernel/apparmor_restrict_unprivileged_userns"
  if restriction.exists()? { run sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 }
  run sh deploy/offline.sh true
}
