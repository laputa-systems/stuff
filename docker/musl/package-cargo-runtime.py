#!/usr/bin/env python3
"""Create a paired Cargo and curl OCI image layout for a musl toolchain."""

import hashlib
import json
from pathlib import Path
import sys
import tempfile


def encode(value: object) -> bytes:
    return json.dumps(value, separators=(",", ":"), sort_keys=True).encode()


def build(layout: Path, cargo: Path, curl: Path, tag: str) -> dict[str, object]:
    layout.mkdir()
    blobs = layout / "blobs" / "sha256"
    blobs.mkdir(parents=True)

    def write(data: bytes, media_type: str, title: str | None = None) -> dict[str, object]:
        digest = hashlib.sha256(data).hexdigest()
        (blobs / digest).write_bytes(data)
        descriptor: dict[str, object] = {"mediaType": media_type, "digest": f"sha256:{digest}", "size": len(data)}
        if title is not None:
            descriptor["annotations"] = {"org.opencontainers.image.title": title}
        return descriptor

    config = write(b"{}", "application/vnd.oci.empty.v1+json")
    layers = [
        write(cargo.read_bytes(), "application/vnd.laputa.rust.component.v1+tar.xz", "cargo.tar.xz"),
        write(curl.read_bytes(), "application/vnd.laputa.curl.runtime.v1+tar.xz", "curl-runtime.tar.xz"),
    ]
    manifest = {
        "schemaVersion": 2,
        "mediaType": "application/vnd.oci.image.manifest.v1+json",
        "artifactType": "application/vnd.laputa.cargo-runtime.v1",
        "config": config,
        "layers": layers,
    }
    descriptor = write(encode(manifest), "application/vnd.oci.image.manifest.v1+json")
    descriptor["annotations"] = {"org.opencontainers.image.ref.name": tag}
    index = {"schemaVersion": 2, "mediaType": "application/vnd.oci.image.index.v1+json", "manifests": [descriptor]}
    (layout / "index.json").write_bytes(encode(index))
    (layout / "oci-layout").write_bytes(encode({"imageLayoutVersion": "1.0.0"}))
    return {"manifest": descriptor, "layers": layers}


def main() -> None:
    if len(sys.argv) != 5:
        raise ValueError("expected layout directory, Cargo archive, curl archive, and tag")
    layout, cargo, curl = map(Path, sys.argv[1:4])
    if layout.exists():
        raise FileExistsError(layout)
    with tempfile.TemporaryDirectory(prefix="cargo-runtime-", dir=layout.parent) as scratch:
        staged = Path(scratch) / "layout"
        result = build(staged, cargo, curl, sys.argv[4])
        staged.rename(layout)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
