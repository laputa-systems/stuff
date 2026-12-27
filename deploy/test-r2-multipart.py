#!/usr/bin/env python3
import contextlib
import datetime
import io
import os
import pathlib
import sys
import tempfile
import unittest
import urllib.error
import urllib.parse
import urllib.request
from unittest.mock import patch

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import fake_s3
from r2_common import load_sibling, s3_list_meta

r2 = load_sibling("r2_multipart", "r2-multipart.py")

AWS_ACCESS = "AKIAIOSFODNN7EXAMPLE"
AWS_SECRET = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
MAY_24_2013 = datetime.datetime(2013, 5, 24, tzinfo=datetime.timezone.utc)


class SigV4Tests(unittest.TestCase):
    def setUp(self):
        self.saved = dict(os.environ)
        os.environ["R2_S3_ENDPOINT"] = "https://examplebucket.s3.amazonaws.com"
        os.environ["R2_S3_ACCESS_KEY_ID"] = AWS_ACCESS
        os.environ["R2_S3_SECRET_ACCESS_KEY"] = AWS_SECRET
        os.environ["R2_S3_REGION"] = "us-east-1"
        os.environ.pop("R2_S3_SESSION_TOKEN", None)

    def tearDown(self):
        os.environ.clear()
        os.environ.update(self.saved)

    def test_each_listing_page_bounds_socket_waits(self):
        with patch("urllib.request.urlopen") as open_url:
            response = open_url.return_value.__enter__.return_value
            response.status = 200
            response.read.side_effect = [
                b"<ListBucketResult><NextContinuationToken>next</NextContinuationToken></ListBucketResult>",
                b"<ListBucketResult/>",
            ]
            self.assertEqual(s3_list_meta("registry"), {})
            self.assertEqual([call.kwargs["timeout"] for call in open_url.call_args_list], [10, 10])

    def test_matches_aws_get_object_vector(self):
        headers = r2.signature_headers(
            "GET",
            "https://examplebucket.s3.amazonaws.com/test.txt",
            r2.EMPTY_SHA256,
            now=MAY_24_2013,
            extra_headers={"range": "bytes=0-9"},
        )
        self.assertTrue(
            headers["Authorization"].endswith(
                "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, "
                "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"
            ),
            headers["Authorization"],
        )

    def test_initiation_canonicalizes_empty_query_as_uploads_equals(self):
        canonical, signed = r2.canonical_request(
            "POST",
            "https://examplebucket.s3.amazonaws.com/bucket/key?uploads",
            r2.EMPTY_SHA256,
            amzdate="20130524T000000Z",
        )
        self.assertIn("\nuploads=\n", canonical)
        self.assertEqual(signed, "host;x-amz-content-sha256;x-amz-date")

    def test_part_upload_sorts_content_type_before_amz_headers(self):
        canonical, signed = r2.canonical_request(
            "PUT",
            "https://examplebucket.s3.amazonaws.com/bucket/key?partNumber=1&uploadId=abc",
            "a" * 64,
            content_type="application/octet-stream",
            amzdate="20130524T000000Z",
        )
        self.assertIn("\npartNumber=1&uploadId=abc\n", canonical)
        self.assertEqual(
            signed,
            "content-type;host;x-amz-content-sha256;x-amz-date",
        )
        self.assertIn(
            "content-type:application/octet-stream\nhost:examplebucket.s3.amazonaws.com\n",
            canonical,
        )

    def test_completion_canonicalizes_query_in_sorted_order(self):
        canonical, _ = r2.canonical_request(
            "POST",
            "https://examplebucket.s3.amazonaws.com/bucket/key?uploadId=abc",
            "a" * 64,
            content_type="text/plain",
            amzdate="20130524T000000Z",
        )
        self.assertIn("\nuploadId=abc\n", canonical)

    def test_session_token_is_signed_and_sent(self):
        os.environ["R2_S3_SESSION_TOKEN"] = "temporary-token"
        headers = r2.signature_headers(
            "POST",
            "https://examplebucket.s3.amazonaws.com/bucket/key?uploads",
            r2.EMPTY_SHA256,
            now=MAY_24_2013,
        )
        self.assertIn("x-amz-security-token", headers["Authorization"])
        self.assertIn(
            "SignedHeaders=host;x-amz-content-sha256;x-amz-date;x-amz-security-token",
            headers["Authorization"],
        )
        self.assertEqual(headers["x-amz-security-token"], "temporary-token")

    def test_detects_error_body_inside_http_200(self):
        body = b'<?xml version="1.0"?><Error><Code>InternalError</Code><Message>try again</Message></Error>'
        self.assertEqual(r2.completion_error(body), "InternalError")
        self.assertEqual(r2.completion_error(b""), "")


class MultipartFlowTests(unittest.TestCase):
    def setUp(self):
        self.saved = dict(os.environ)
        self.isolated = tempfile.TemporaryDirectory()
        os.environ["STUFF_CONFIG_HOME"] = self.isolated.name
        with patch("socket.getfqdn", side_effect=AssertionError("fake S3 must bind without DNS")):
            self.server = fake_s3.serve()
        self.server.verify_signature = True
        self.server.request_log_style = "full"
        os.environ["R2_S3_ENDPOINT"] = f"http://127.0.0.1:{self.server.server_port}"
        os.environ["R2_S3_ACCESS_KEY_ID"] = AWS_ACCESS
        os.environ["R2_S3_SECRET_ACCESS_KEY"] = AWS_SECRET
        os.environ["R2_S3_REGION"] = "auto"
        os.environ.pop("R2_S3_SESSION_TOKEN", None)
        self.saved_part = r2.PART_SIZE
        r2.PART_SIZE = 4
        self.saved_argv = sys.argv

    def tearDown(self):
        r2.PART_SIZE = self.saved_part
        sys.argv = self.saved_argv
        self.server.shutdown()
        self.server.server_close()
        os.environ.clear()
        os.environ.update(self.saved)
        self.isolated.cleanup()

    def run_upload(self, payload):
        with tempfile.TemporaryDirectory() as work:
            path = os.path.join(work, "artifact")
            with open(path, "wb") as f:
                f.write(payload)
            sys.argv = ["r2-multipart.py", path, "bucket", "path/artifact", "text/plain"]
            r2.main()

    def test_uploads_parts_and_completes(self):
        self.run_upload(b"abcdefghij")
        methods = [(method, query) for method, _, query, _ in self.server.requests]
        self.assertEqual(methods[0][0], "POST")
        self.assertIn("uploads", methods[0][1])
        parts = [query["partNumber"][0] for method, _, query, _ in self.server.requests if method == "PUT"]
        self.assertEqual(parts, ["1", "2", "3"])
        completion = self.server.requests[-1]
        self.assertEqual(completion[0], "POST")
        self.assertIn(b"<PartNumber>3</PartNumber>", completion[3])

    def fail_requests(self, method, query_name, status, count, retry_after="0"):
        actual = r2.request
        remaining = [count]

        def request(sent, url, *args):
            names = urllib.parse.parse_qs(urllib.parse.urlsplit(url).query, keep_blank_values=True)
            if remaining[0] and sent == method and query_name in names:
                remaining[0] -= 1
                self.server.fail_remaining = 1
                self.server.fail_status = status
                self.server.fail_retry_after = retry_after
            return actual(sent, url, *args)

        return patch.object(r2, "request", request)

    def count(self, method, query_name):
        return sum(1 for sent, _, query, _ in self.server.requests if sent == method and query_name in query)

    def test_a_transient_failure_of_any_step_is_retried(self):
        for method, name in [("POST", "uploads"), ("PUT", "partNumber"), ("POST", "uploadId")]:
            for status in (429, 503):
                with self.subTest(step=name, status=status):
                    self.server.objects.clear()
                    with self.fail_requests(method, name, status, 1):
                        self.run_upload(b"abcdefghij")
                    self.assertEqual(self.server.objects[("bucket", "path/artifact")][0], b"abcdefghij")

    def drop_requests(self, method, query_name, count, after=False):
        actual = urllib.request.urlopen
        remaining = [count]

        def urlopen(request, **kwargs):
            names = urllib.parse.parse_qs(urllib.parse.urlsplit(request.full_url).query, keep_blank_values=True)
            if remaining[0] and request.method == method and query_name in names:
                remaining[0] -= 1
                if after:
                    actual(request, **kwargs).close()
                raise urllib.error.URLError(ConnectionResetError(104, "Connection reset by peer"))
            return actual(request, **kwargs)

        return patch("urllib.request.urlopen", urlopen)

    def test_a_dropped_connection_at_any_step_is_retried(self):
        with patch.object(r2.time, "sleep"):
            for method, name, after in [
                ("POST", "uploads", False),
                ("PUT", "partNumber", True),
                ("POST", "uploadId", False),
                ("POST", "uploadId", True),
            ]:
                with self.subTest(step=name, answered=after):
                    self.server.objects.clear()
                    with self.drop_requests(method, name, 1, after):
                        self.run_upload(b"abcdefghij")
                    self.assertEqual(self.server.objects[("bucket", "path/artifact")][0], b"abcdefghij")

    def test_an_object_that_shows_a_moment_after_a_lost_answer_counts(self):
        joining = {}

        def sleep(_):
            if joining:
                self.server.objects.update(joining)
            else:
                joining.update(self.server.objects)
                self.server.objects.clear()

        with patch.object(r2.time, "sleep", sleep), self.drop_requests("POST", "uploadId", 1, after=True):
            self.run_upload(b"abcdefghij")
        self.assertEqual(self.server.objects[("bucket", "path/artifact")][0], b"abcdefghij")

    def test_a_connection_that_stays_down_is_named_and_not_the_file(self):
        os.environ["R2_PUT_ATTEMPTS"] = "3"
        errors = io.StringIO()
        down = self.drop_requests("PUT", "partNumber", 100)
        with patch.object(r2.time, "sleep"), down, contextlib.redirect_stderr(errors), self.assertRaises(SystemExit):
            self.run_upload(b"abcdefghij")
        self.assertIn("no answer from 127.0.0.1", errors.getvalue())
        self.assertIn("Connection reset by peer", errors.getvalue())
        self.assertNotIn("could not read", errors.getvalue())
        self.assertEqual(self.server.requests[-1][0], "DELETE")

    def test_retries_are_bounded_and_the_upload_is_aborted(self):
        os.environ["R2_PUT_ATTEMPTS"] = "3"
        with self.fail_requests("PUT", "partNumber", 503, 100), self.assertRaises(SystemExit):
            self.run_upload(b"abcdefghij")
        self.assertEqual(self.count("PUT", "partNumber"), 3)
        self.assertEqual(self.server.requests[-1][0], "DELETE")

    def test_a_refused_part_is_not_retried(self):
        with self.fail_requests("PUT", "partNumber", 403, 1), self.assertRaises(SystemExit):
            self.run_upload(b"abcdefghij")
        self.assertEqual(self.count("PUT", "partNumber"), 1)

    def test_the_wait_follows_retry_after_and_gives_up_when_it_is_too_long(self):
        with patch.object(r2.time, "sleep") as sleep:
            with self.fail_requests("PUT", "partNumber", 429, 1, "7"):
                self.run_upload(b"abc")
            with self.fail_requests("PUT", "partNumber", 503, 2, None):
                self.run_upload(b"abc")
            self.assertEqual([call.args[0] for call in sleep.call_args_list], [7, 2, 4])
            with self.fail_requests("PUT", "partNumber", 429, 1, "86400"), self.assertRaises(SystemExit):
                self.run_upload(b"abc")
        self.assertEqual(sleep.call_count, 3)

    def test_completion_error_inside_http_200_aborts(self):
        self.server.fail_complete = True
        with self.assertRaises(SystemExit):
            self.run_upload(b"abcdefghij")
        self.assertEqual(self.server.requests[-1][0], "DELETE")

    def test_upload_accepts_lowercase_gateway_response_headers(self):
        original = fake_s3.FakeS3Handler._reply

        def lowercase(handler, status, body=b"", headers=None):
            return original(handler, status, body, {name.lower(): value for name, value in (headers or {}).items()})

        with patch.object(fake_s3.FakeS3Handler, "_reply", lowercase):
            self.run_upload(b"abcdefghij")
        self.assertEqual(self.server.objects[("bucket", "path/artifact")][0], b"abcdefghij")

    def test_conditional_completion_verifies_existing_bytes_and_aborts_parts(self):
        self.run_upload(b"abcdefghij")
        actual = r2.request

        def immutable_complete(method, url, *args, **kwargs):
            if method == "POST" and "uploadId=" in url:
                return 412, b"", {}
            return actual(method, url, *args, **kwargs)

        with patch.object(r2, "request", side_effect=immutable_complete):
            self.run_upload(b"abcdefghij")
            self.assertEqual(self.server.requests[-1][0], "DELETE")
            with self.assertRaises(SystemExit):
                self.run_upload(b"changedxxx")
        self.assertEqual(self.server.requests[-1][0], "DELETE")
        self.assertEqual(self.server.uploads, {})


if __name__ == "__main__":
    unittest.main()

