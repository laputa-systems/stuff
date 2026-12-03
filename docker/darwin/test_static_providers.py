#!/usr/bin/env python3

import importlib.util
import os
import platform
import subprocess
import tempfile
import unittest
from pathlib import Path


spec = importlib.util.spec_from_file_location("static_providers", Path(__file__).with_name("check-static-providers.py"))
assert spec is not None and spec.loader is not None
providers = importlib.util.module_from_spec(spec)
spec.loader.exec_module(providers)


class SymbolTests(unittest.TestCase):
    def test_symlinked_library_directory_cannot_escape_prefix(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            prefix = root / "prefix"
            outside = root / "outside"
            prefix.mkdir()
            (outside / "pkgconfig").mkdir(parents=True)
            (prefix / "lib").symlink_to(outside)
            with self.assertRaisesRegex(providers.ProviderError, "escapes the provider prefix"):
                providers.check(prefix)


@unittest.skipUnless(
    platform.system() == "Darwin" and os.environ.get("STUFF_DARWIN_NATIVE_FIXTURES") == "1",
    "requires explicitly enabled native Darwin archive fixtures",
)
class NativeArchiveTests(unittest.TestCase):
    def test_universal_archives_check_only_arm64_and_keep_prefix_boundary(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            prefix = root / "prefix"
            lib = prefix / "lib"
            pcdir = lib / "pkgconfig"
            pcdir.mkdir(parents=True)
            for package, library in (("libcurl", "curl"), ("libgit2", "git2"), ("libssh2", "ssh2"), ("rustls", "rustls")):
                (pcdir / f"{package}.pc").write_text(
                    f"prefix={prefix}\nlibdir=${{prefix}}/lib\nName: {package}\nDescription: fixture\n"
                    f"Version: 1\nLibs: -L${{libdir}} -l{library}\n"
                )

            def archive(name: str, arm: str, x86: str) -> None:
                archives = []
                for arch, source in (("arm64", arm), ("x86_64", x86)):
                    cfile = root / f"{name}-{arch}.c"
                    obj = root / f"{name}-{arch}.o"
                    thin = root / f"{name}-{arch}.a"
                    cfile.write_text(source)
                    subprocess.run(["clang", "-arch", arch, "-c", str(cfile), "-o", str(obj)], check=True, timeout=30)
                    subprocess.run(["ar", "rcs", str(thin), str(obj)], check=True, timeout=30)
                    archives.append(str(thin))
                subprocess.run(["lipo", "-create", *archives, "-output", str(lib / name)], check=True, timeout=30)

            curl = "extern void rustls_client_config_builder_new(void); extern void rustls_graviola_sha256(void); void curl_ref(void) { rustls_client_config_builder_new(); rustls_graviola_sha256(); }"
            git = "extern void rustls_client_config_builder_new(void); extern void rustls_graviola_sha256_new(void); void git_ref(void) { rustls_client_config_builder_new(); rustls_graviola_sha256_new(); }"
            ssh = "void libssh2_graviola_backend(void) {}"
            rustls = "void rustls_graviola_sha256(void) {} void rustls_graviola_sha256_new(void) {}"
            bridge = "void libssh2_graviola_ed25519_sign(void) {}"
            for name, source in (("libcurl.a", curl), ("libgit2.a", git), ("libssh2.a", ssh), ("librustls.a", rustls), ("libgraviola_ssh2_bridge.a", bridge)):
                archive(name, source, source)
            providers.check(prefix)
            archive("libcurl.a", "void missing(void) {}", curl)
            with self.assertRaisesRegex(providers.ProviderError, "libcurl.a lacks required references"):
                providers.check(prefix)
            archive("libcurl.a", curl, curl)
            (lib / "libcurl.a").write_bytes((root / "libcurl.a-x86_64.a").read_bytes())
            with self.assertRaisesRegex(providers.ProviderError, "libcurl.a does not contain Darwin arm64 code"):
                providers.check(prefix)
            archive("libcurl.a", curl, curl)
            archive("libssh2.a", "void missing(void) {}", ssh)
            with self.assertRaisesRegex(providers.ProviderError, "libssh2.a lacks required definitions"):
                providers.check(prefix)
            archive("libssh2.a", ssh, ssh)
            pcfile = pcdir / "libcurl.pc"
            original_pc = pcfile.read_text()
            pcfile.write_text(original_pc.replace(f"prefix={prefix}", f"prefix={root / 'outside'}"))
            with self.assertRaisesRegex(providers.ProviderError, "libcurl selects outside the provider prefix"):
                providers.check(prefix)
            pcfile.write_text(original_pc)
            outside = root / "outside.a"
            outside.write_bytes((lib / "libcurl.a").read_bytes())
            (lib / "libcurl.a").unlink()
            (lib / "libcurl.a").symlink_to(outside)
            with self.assertRaisesRegex(providers.ProviderError, "libcurl.a escapes the provider prefix"):
                providers.check(prefix)


if __name__ == "__main__":
    unittest.main()
