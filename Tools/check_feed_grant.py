"""Check one known public post on the same origin used by a custom iOS feed.

The endpoint must be read-only. Provide a signed-in QA session in FEED_QA_COOKIE
or FEED_QA_AUTHORIZATION. Credentials never appear in arguments, logs or redirects.
"""
import argparse
import http.client
import json
import os
import sys
from urllib.parse import urlsplit


class ContractError(Exception):
    pass


def check_grant(url, expected, kind, auth):
    target = urlsplit(url)
    if target.scheme != "https" or not target.hostname or target.username or target.password or target.fragment:
        raise ContractError("Supply a direct HTTPS URL for the app's read-only grant endpoint.")
    for authenticated in (False, True):
        conn = http.client.HTTPSConnection(target.hostname, target.port, timeout=15)
        try:
            headers = {"Accept": "application/json", **(auth if authenticated else {})}
            path = target.path or "/"
            if target.query:
                path += "?" + target.query
            conn.request("GET", path, headers=headers)
            reply = conn.getresponse()
            if not authenticated:
                if reply.status not in (401, 403):
                    raise ContractError(f"Expected anonymous denial, received HTTP {reply.status}.")
                continue
            if reply.status != 200:
                raise ContractError(f"Signed-in grant returned HTTP {reply.status}. Check the deployed endpoint and QA session.")
            if reply.headers.get_content_type() != "application/json":
                raise ContractError("The grant endpoint must return JSON.")
            policies = {p.strip().lower() for p in reply.getheader("Cache-Control", "").split(",")}
            if "no-store" not in policies:
                raise ContractError("A viewer-specific decision must be served with no-store.")
            raw = reply.read(65537)
            if len(raw) > 65536:
                raise ContractError("Oversized grant response.")
            data = json.loads(raw)
            if isinstance(data, dict):
                data = data.get("data", data)
            other = "videoId" if kind == "photoId" else "photoId"
            if not isinstance(data, dict) or data.get(kind) != expected or data.get(other) is not None:
                raise ContractError("The signed-in response must grant only the expected rendition.")
        finally:
            conn.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("url")
    choice = parser.add_mutually_exclusive_group(required=True)
    choice.add_argument("--photo-id")
    choice.add_argument("--video-id")
    args = parser.parse_args()
    auth = {header: os.environ[key] for header, key in
            (("Cookie", "FEED_QA_COOKIE"), ("Authorization", "FEED_QA_AUTHORIZATION")) if os.environ.get(key)}
    if not auth:
        parser.error("Set FEED_QA_COOKIE or FEED_QA_AUTHORIZATION for the target origin.")
    try:
        check_grant(args.url, args.photo_id or args.video_id, "photoId" if args.photo_id else "videoId", auth)
    except ContractError as error:
        print(error, file=sys.stderr)
        return 1
    except (ValueError, OSError, http.client.HTTPException):
        print("Unable to verify the grant response.", file=sys.stderr)
        return 1
    print("Anonymous denial and exact signed-in grant passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
