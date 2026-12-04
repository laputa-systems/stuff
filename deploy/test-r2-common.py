#!/usr/bin/env python3
"""Pin the object-key, URL, and environment helpers every R2 script relies on."""

import contextlib
import hashlib
import io
import os
import pathlib
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import r2_common


class ObjectKeyTests(unittest.TestCase):
    def test_accepts_plain_and_nested_keys(self):
        for key in ("current", "generations/g1/catalog.json", "a/.hidden", "a/b..c"):
            self.assertTrue(r2_common.safe_object_key(key), key)

    def test_rejects_keys_that_escape_or_are_not_strings(self):
        for key in ("", "/abs", "a//b", "a/", "./a", "a/./b", "../a", "a/../b", "a/..", None, 7, b"a"):
            self.assertFalse(r2_common.safe_object_key(key), repr(key))

    def test_safe_relative_joins_with_the_os_separator(self):
        self.assertEqual(r2_common.safe_relative("generations/g1/x"), os.path.join("generations", "g1", "x"))

    def test_safe_relative_fails_closed_on_traversal(self):
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr), self.assertRaises(SystemExit) as raised:
            r2_common.safe_relative("a/../../etc/passwd")
        self.assertEqual(raised.exception.code, 1)
        self.assertIn("unsafe object key", stderr.getvalue())


class UrlTests(unittest.TestCase):
    def test_quote_keeps_only_the_sigv4_unreserved_set(self):
        self.assertEqual(r2_common.quote("a b/c+d~e-f_g.h"), "a%20b%2Fc%2Bd~e-f_g.h")

    def test_object_url_quotes_each_segment_and_keeps_the_separators(self):
        url = r2_common.object_url("http://host:9000/", "my bucket", "dir/a b+c.txt")
        self.assertEqual(url, "http://host:9000/my%20bucket/dir/a%20b%2Bc.txt")


class EnvironmentTests(unittest.TestCase):
    CREDENTIALS = dict(
        R2_S3_ENDPOINT="http://127.0.0.1:1",
        R2_S3_ACCESS_KEY_ID="id",
        R2_S3_SECRET_ACCESS_KEY="secret",
    )

    def test_s3_is_ready_only_with_all_three_credentials(self):
        with patch.dict(os.environ, self.CREDENTIALS, clear=True):
            self.assertTrue(r2_common.s3_ready())
        for missing in self.CREDENTIALS:
            env = {name: value for name, value in self.CREDENTIALS.items() if name != missing}
            with patch.dict(os.environ, env, clear=True):
                self.assertFalse(r2_common.s3_ready(), missing)
        with patch.dict(os.environ, {**self.CREDENTIALS, "R2_S3_ACCESS_KEY_ID": ""}, clear=True):
            self.assertFalse(r2_common.s3_ready())

    def test_the_local_simulation_overrides_s3(self):
        with patch.dict(os.environ, {**self.CREDENTIALS, "CF_LOCAL_STATE": "/state"}, clear=True):
            self.assertFalse(r2_common.s3_ready())

    def test_cf_command_targets_the_bucket_and_the_local_state(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertEqual(
                r2_common.cf_command(["list"], "bkt"),
                ["cf", "r2", "objects", "list", "--bucket-name", "bkt"],
            )
            self.assertEqual(r2_common.cf_command(["x"]), ["cf", "r2", "objects", "x"])
        with patch.dict(os.environ, {"CF_LOCAL_STATE": "/state"}, clear=True):
            self.assertEqual(
                r2_common.cf_command(["list"], "bkt"),
                ["cf", "r2", "objects", "list", "--bucket-name", "bkt", "--local", "--persist-to", "/state"],
            )

    def test_list_page_reads_the_environment(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertEqual(r2_common.list_page(), 1000)
        with patch.dict(os.environ, {"R2_LIST_PAGE": "7"}, clear=True):
            self.assertEqual(r2_common.list_page(), 7)


class DigestTests(unittest.TestCase):
    def test_md5_hex_and_multipart_etag_hash_the_file_bytes(self):
        with tempfile.TemporaryDirectory() as root:
            path = pathlib.Path(root, "blob")
            path.write_bytes(b"abcdefgh")
            self.assertEqual(r2_common.md5_hex(path), hashlib.md5(b"abcdefgh").hexdigest())
            parts = b"".join(hashlib.md5(chunk).digest() for chunk in (b"abcd", b"efgh"))
            self.assertEqual(r2_common.multipart_etag(path, 4), f"{hashlib.md5(parts).hexdigest()}-2")


if __name__ == "__main__":
    unittest.main()
