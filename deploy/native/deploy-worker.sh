#!/bin/sh
set -eu

usage='Usage: sh deploy/native/deploy-worker.sh [--check]
Deploy the native worker artifact built by make worker-check.
Example: make deploy'
case "${1-}" in
	-h|--help) printf '%s\n' "$usage"; exit 0 ;;
	--check) shift; check=--check ;;
	'') check= ;;
	*) printf '%s\n' "$usage" >&2; exit 2 ;;
esac
[ "$#" -eq 0 ] || { printf '%s\n' "$usage" >&2; exit 2; }

cd "$(git rev-parse --show-toplevel)"
[ -z "$(git status --porcelain --untracked-files=no)" ] || { echo 'Commit tracked changes before deploying' >&2; exit 1; }
artifact=crates/stuff-worker/build/native/app
commit=$(git rev-parse HEAD)
manifest="$artifact/native/artifact.json"
jaq -e --arg commit "$commit" '.sourceCommit == $commit and .sourceDirty == false' "$manifest" >/dev/null
digest=$(sha256sum "$manifest")
digest=${digest%% *}

mkdir -p .work/tmp
scratch=$(mktemp -d "$PWD/.work/tmp/stuff-worker-deploy.XXXXXXXX")
cleanup() {
	rm -r "$scratch" || echo "Could not remove $scratch" >&2
	if [ -n "${remote_stage-}" ]; then
		ssh_guest "if test -d '$remote_stage' && { test '${success-}' = yes || { test ! -d /run/stuff-native/deploy.lock && test ! -d '$remote_stage/previous-config'; }; }; then rm -r '$remote_stage'; fi" ||
			echo "Could not clean the guest staging directory $remote_stage" >&2
	fi
}
interrupt() {
	trap - "$1"
	kill -s "$1" "$$"
}
trap cleanup EXIT
trap 'interrupt HUP' HUP
trap 'interrupt INT' INT
trap 'interrupt TERM' TERM

ssh_guest() {
	ssh -F "$HOME/.config/stuff/primary/ssh_config" -o BatchMode=yes -o ConnectTimeout=10 stuff-primary "$@"
}
cp deploy/native/activate-worker.mjs deploy/native/rollout-reader.sh "$scratch/"
COPYFILE_DISABLE=1 tar --format=ustar -cf "$scratch/release.tar" -C "$scratch" activate-worker.mjs rollout-reader.sh -C "$PWD/$artifact" .
remote_stage=$(ssh_guest 'umask 077; mktemp -d /opt/stuff-native/.deploy.XXXXXXXX')
case "$remote_stage" in
	/opt/stuff-native/.deploy.*) suffix=${remote_stage##*.} ;;
	*) remote_stage=; echo 'Unexpected guest staging path' >&2; exit 1 ;;
esac
case "$suffix" in
	????????) case "$suffix" in *[!A-Za-z0-9]*) remote_stage=; exit 1 ;; esac ;;
	*) remote_stage=; exit 1 ;;
esac
printf 'Guest release stage %s\n' "$remote_stage"
ssh_guest "cd '$remote_stage' && tar -xf -" < "$scratch/release.tar"
ssh_guest "cd '$remote_stage' && /opt/stuff-native/node-v26.13.1-linux-x64-musl/bin/node activate-worker.mjs '$commit' '$digest' $check"
success=yes
