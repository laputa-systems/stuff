from __future__ import annotations

import os
import subprocess
import sys
from collections.abc import Sequence

from repomod import paths, xsh_runtime


def main(argv: Sequence[str] | None = None) -> int:
    arguments = sys.argv[1:] if argv is None else argv
    engine = os.environ.get("REPOMOD_FLEET_ENGINE")
    if engine == "python":
        command = next(iter(arguments), "fleet")
        print(f"fleet: {command} has no Python engine; unset REPOMOD_FLEET_ENGINE", file=sys.stderr)
        return 1
    if engine not in (None, "xsh"):
        print("fleet: REPOMOD_FLEET_ENGINE must be xsh", file=sys.stderr)
        return 2
    script = paths.ROOT / "xsh" / "fleet" / "cli.xsh"
    try:
        executable = xsh_runtime.executable()
    except xsh_runtime.XshRuntimeError as error:
        print(f"fleet: {error}", file=sys.stderr)
        return 1
    try:
        result = subprocess.run(
            [executable, script, *arguments],
            env={**os.environ, "REPOMOD_CATALOG": str(paths.CATALOG)},
            check=False,
        )
    except OSError as error:
        print(f"fleet: cannot start xsh: {error}", file=sys.stderr)
        return 1
    return result.returncode if result.returncode >= 0 else 128 - result.returncode
