#!/usr/bin/env python3

import sys
import tarfile
from pathlib import Path


def main() -> None:
    root = Path(sys.argv[1])
    destination = Path(sys.argv[2])
    paths = [root, *sorted(root.rglob("*"), key=lambda path: path.relative_to(root).as_posix())]

    def normalize(info: tarfile.TarInfo) -> tarfile.TarInfo:
        info.uid = 0
        info.gid = 0
        info.uname = ""
        info.gname = ""
        info.mtime = 0
        return info

    with tarfile.open(destination, "w", format=tarfile.GNU_FORMAT) as archive:
        for path in paths:
            name = (Path(root.name) / path.relative_to(root)).as_posix()
            archive.add(path, arcname=name, recursive=False, filter=normalize)


if __name__ == "__main__":
    main()
