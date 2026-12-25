#!/bin/sh
# Run a command that reaches only this machine's loopback.
#
#   sh deploy/offline.sh COMMAND [ARGS...]
#
# Install, fetch and build before calling it. It fails when the denial cannot be set up.
set -eu

if [ "$#" -eq 0 ]; then
    echo "usage: sh deploy/offline.sh COMMAND [ARGS...]" >&2
    exit 2
fi

# macOS refuses a sandbox inside a sandbox, and mypypi's tests start their own. Only sandbox-exec
# itself leaves this profile, to apply the one it was given.
profile='(version 1)
(allow default)
(deny network-outbound)
(allow network-outbound (remote ip "localhost:*"))
(allow network-outbound (remote unix-socket))
(deny network-outbound (literal "/private/var/run/mDNSResponder"))
(allow process-exec (with no-sandbox) (literal "/usr/bin/sandbox-exec"))'

case "$(uname -s)" in
    Darwin) exec /usr/bin/sandbox-exec -p "$profile" "$@" ;;
    Linux) exec bwrap --unshare-user --unshare-net --dev-bind / / --die-with-parent "$@" ;;
    *)
        echo "offline.sh: no network denial is known for $(uname -s)" >&2
        exit 2
        ;;
esac
