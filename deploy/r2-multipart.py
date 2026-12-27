#!/usr/bin/env python3
"""Multipart-upload one file to R2 over the S3-compatible API (stdlib only).

Usage: r2-multipart.py FILE BUCKET KEY CONTENT_TYPE
Env: R2_S3_ENDPOINT (e.g. https://<account>.r2.cloudflarestorage.com),
     R2_S3_ACCESS_KEY_ID, R2_S3_SECRET_ACCESS_KEY, optional R2_S3_REGION
     (default "auto"), optional R2_S3_SESSION_TOKEN for temporary credentials.

Parts are 64 MiB. A request answered 429 or 5xx, or not answered at all, is
retried, R2_PUT_ATTEMPTS times in all (default 6). Any other failure aborts
the multipart upload so no partial state is left behind.
"""

import datetime
import hashlib
import hmac
import http.client
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

from publication_service import PublicationError, upload_session
from r2_common import PART_SIZE, S3_CREDENTIALS, fail, load_sibling, object_url, quote

EMPTY_SHA256 = hashlib.sha256(b"").hexdigest()
MAX_RETRY_AFTER = 300
REQUEST_TIMEOUT = 120
SECOND_LOOK_DELAY = 5


def sign(key, msg):
    return hmac.new(key, msg.encode("utf-8"), hashlib.sha256).digest()


def canonical_query(query):
    pairs = urllib.parse.parse_qsl(query, keep_blank_values=True)
    encoded = sorted((quote(key), quote(value)) for key, value in pairs)
    return "&".join(f"{key}={value}" for key, value in encoded)


def normalize_header(value):
    return " ".join(value.split())


def canonical_request(
    method, url, payload_hash, content_type="", amzdate=None, extra_headers=None
):
    parsed = urllib.parse.urlsplit(url)
    headers = {
        "host": parsed.netloc,
        "x-amz-content-sha256": payload_hash,
    }
    if amzdate is not None:
        headers["x-amz-date"] = amzdate
    if content_type:
        headers["content-type"] = content_type
    token = os.environ.get("R2_S3_SESSION_TOKEN")
    if token:
        headers["x-amz-security-token"] = token
    if extra_headers:
        for key, value in extra_headers.items():
            headers[key.lower()] = value
    names = sorted(headers)
    canonical_headers = "".join(
        f"{name}:{normalize_header(headers[name])}\n" for name in names
    )
    signed_headers = ";".join(names)
    canonical = "\n".join(
        [
            method,
            parsed.path or "/",
            canonical_query(parsed.query),
            canonical_headers,
            signed_headers,
            payload_hash,
        ]
    )
    return canonical, signed_headers


def signature_headers(
    method,
    url,
    payload_hash,
    content_type="",
    extra_headers=None,
    now=None,
):
    access = os.environ["R2_S3_ACCESS_KEY_ID"]
    secret = os.environ["R2_S3_SECRET_ACCESS_KEY"]
    region = os.environ.get("R2_S3_REGION", "auto")
    if now is None:
        now = datetime.datetime.now(datetime.timezone.utc)
    amzdate = now.strftime("%Y%m%dT%H%M%SZ")
    datestamp = now.strftime("%Y%m%d")
    headers = dict(extra_headers or {})
    canonical, signed_headers = canonical_request(
        method, url, payload_hash, content_type, amzdate, headers
    )
    scope = f"{datestamp}/{region}/s3/aws4_request"
    string_to_sign = "\n".join(
        ["AWS4-HMAC-SHA256", amzdate, scope, hashlib.sha256(canonical.encode()).hexdigest()]
    )
    k_date = sign(("AWS4" + secret).encode(), datestamp)
    k_region = hmac.new(k_date, region.encode(), hashlib.sha256).digest()
    k_service = hmac.new(k_region, b"s3", hashlib.sha256).digest()
    k_signing = hmac.new(k_service, b"aws4_request", hashlib.sha256).digest()
    signature = hmac.new(k_signing, string_to_sign.encode(), hashlib.sha256).hexdigest()
    result = {
        "x-amz-date": amzdate,
        "x-amz-content-sha256": payload_hash,
        "Authorization": (
            f"AWS4-HMAC-SHA256 Credential={access}/{scope}, "
            f"SignedHeaders={signed_headers}, Signature={signature}"
        ),
    }
    token = os.environ.get("R2_S3_SESSION_TOKEN")
    if token:
        result["x-amz-security-token"] = token
    for key, value in headers.items():
        result.setdefault(key, value)
    return result


def request(method, url, body=b"", content_type="", extra_headers=None, *, timeout=REQUEST_TIMEOUT):
    payload_hash = hashlib.sha256(body).hexdigest()
    headers = signature_headers(
        method, url, payload_hash, content_type, extra_headers=extra_headers
    )
    if content_type:
        headers["Content-Type"] = content_type
    req = urllib.request.Request(
        url, data=body if method != "GET" else None, headers=headers, method=method
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, resp.read(), dict(resp.headers)
    except urllib.error.HTTPError as e:
        status = e.code
        data = e.read()
        headers = dict(e.headers)
        e.close()
        return status, data, headers
    except (OSError, http.client.HTTPException) as e:
        reason = e.reason if isinstance(e, urllib.error.URLError) else e
        host = urllib.parse.urlsplit(url).hostname
        raise ConnectionError(f"no answer from {host}: {reason}") from e


def retry_delay(attempt, headers):
    after = next((value for name, value in headers.items() if name.lower() == "retry-after"), "")
    return int(after) if after.isdecimal() else min(60, 2**attempt)


def request_with_retries(lease, *args, **kwargs):
    attempts = int(os.environ.get("R2_PUT_ATTEMPTS", "6"))
    for attempt in range(1, attempts + 1):
        if lease is not None:
            lease.check()
        try:
            status, body, headers = request(*args, **kwargs)
        except ConnectionError as e:
            if attempt == attempts:
                raise
            delay = retry_delay(attempt, {})
            print(f"{e}; trying again in {delay}s", file=sys.stderr)
            time.sleep(delay)
            continue
        if status != 429 and status < 500:
            break
        delay = retry_delay(attempt, headers)
        if attempt == attempts or delay > MAX_RETRY_AFTER:
            break
        time.sleep(delay)
    return status, body, headers


def find_text(root, local):
    for elem in root.iter():
        if elem.tag == local or elem.tag.endswith("}" + local):
            return (elem.text or "").strip()
    return ""


def completion_error(body):
    if not body.strip():
        return ""
    try:
        root = ET.fromstring(body)
    except ET.ParseError:
        return ""
    return find_text(root, "Code") or find_text(root, "Message")


def upload(lease=None):
    if len(sys.argv) != 5:
        fail("usage: r2-multipart.py FILE BUCKET KEY CONTENT_TYPE")
    path, bucket, key, content_type = sys.argv[1:5]
    for var in S3_CREDENTIALS:
        if not os.environ.get(var):
            fail(f"{var} is not set")
    endpoint = os.environ["R2_S3_ENDPOINT"].rstrip("/")
    base = object_url(endpoint, bucket, key)
    size = os.path.getsize(path)

    status, body, _ = request_with_retries(lease, "POST", base + "?uploads", b"")
    if status != 200:
        fail(f"initiate multipart upload failed: HTTP {status}")
    upload_id = find_text(ET.fromstring(body), "UploadId")
    if not upload_id:
        fail("initiate multipart upload returned no UploadId")

    def abort():
        try:
            request("DELETE", base + f"?uploadId={quote(upload_id)}")
        except ConnectionError as e:
            print(f"could not abort the multipart upload of {key}: {e}", file=sys.stderr)

    etags = []
    try:
        with open(path, "rb") as f:
            part = 1
            while True:
                chunk = f.read(PART_SIZE)
                if not chunk:
                    break
                status, _, headers = request_with_retries(
                    lease,
                    "PUT",
                    base + f"?partNumber={part}&uploadId={quote(upload_id)}",
                    chunk,
                    "application/octet-stream",
                )
                if status != 200:
                    abort()
                    fail(f"part {part} upload failed: HTTP {status}")
                etag = next((value for name, value in headers.items() if name.lower() == "etag"), "")
                if not etag:
                    abort()
                    fail(f"part {part} upload returned no ETag")
                etags.append((part, etag))
                part += 1
        parts_xml = "".join(
            f"<Part><PartNumber>{n}</PartNumber><ETag>{e}</ETag></Part>"
            for n, e in etags
        )
        complete = (
            '<?xml version="1.0" encoding="UTF-8"?>'
            f"<CompleteMultipartUpload>{parts_xml}</CompleteMultipartUpload>"
        ).encode()
        status, body, _ = request_with_retries(
            lease,
            "POST",
            base + f"?uploadId={quote(upload_id)}",
            complete,
            content_type,
        )
        # A completion whose answer got lost ends the upload, so the retry finds none.
        if status in (404, 412):
            verifier = load_sibling("r2_put_verification", "r2-put.py")
            sha = hashlib.sha256()
            with open(path, "rb") as source:
                for chunk in iter(lambda: source.read(1 << 20), b""):
                    sha.update(chunk)
            try:
                try:
                    verifier.verify_existing_object(base, sha.hexdigest(), size)
                except verifier.PutError:
                    if status == 412:
                        raise
                    # The store may still be joining the parts.
                    time.sleep(SECOND_LOOK_DELAY)
                    verifier.verify_existing_object(base, sha.hexdigest(), size)
            except verifier.PutError as error:
                abort()
                fail(error.detail if status == 412 else f"complete multipart upload failed: HTTP {status}")
            abort()
            print(f"verified existing immutable {key} ({size} bytes)")
            return
        error = completion_error(body)
        if status != 200 or error:
            abort()
            detail = f": {error}" if error else ""
            fail(f"complete multipart upload failed: HTTP {status}{detail}")
    except PublicationError:
        abort()
        raise
    except ConnectionError as e:
        abort()
        fail(f"multipart upload of {key} failed: {e}")
    except OSError as e:
        abort()
        fail(f"could not read {path}: {e}")
    print(f"multipart {key} ({size} bytes, {len(etags)} parts)")


def main():
    if len(sys.argv) != 5:
        fail("usage: r2-multipart.py FILE BUCKET KEY CONTENT_TYPE")
    try:
        with upload_session(sys.argv[2]) as lease:
            return upload(lease)
    except (ConnectionError, PublicationError) as error:
        fail(str(error))


if __name__ == "__main__":
    main()
