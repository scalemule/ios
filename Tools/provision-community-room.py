#!/usr/bin/env python3
"""Provision an official public room under a verified staff member's own session."""
import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def provision(slug, email, description, create, call):
    staff = call("/auth/me")
    if not staff.get("email_verified") or staff.get("email", "").casefold() != email.casefold():
        raise ValueError("Sign in under the verified staff email requested for this room.")
    matches = [room for room in call("/chat/channels?" + urllib.parse.urlencode({"search": slug}))
               if room.get("name") == slug]
    if len(matches) > 1:
        raise ValueError("Multiple rooms have this name. Review their ownership before selecting an ID.")
    if matches:
        room = matches[0]
    elif create:
        room = call("/chat/channels", {"name": slug, "visibility": "public", "description": description})
    else:
        return {"slug": slug, "status": "unprovisioned"}
    room_id = uuid.UUID(room["id"])
    if room_id.version != 7 or room.get("visibility") != "public":
        raise ValueError("The matching room is not an eligible public channel.")
    detail = call("/chat/conversations/" + str(room_id))
    actor = uuid.UUID(staff["id"])
    if (detail.get("name") != slug or detail.get("conversation_type") != "channel"
        or uuid.UUID(detail["created_by"]) != actor or detail.get("visibility") != "public"
        or not any(uuid.UUID(p["user_id"]) == actor and p["role"] == "owner" for p in detail["participants"])):
        raise ValueError("Room ownership did not match the staff account. No directory entry was issued.")
    return {"slug": slug, "id": str(room_id), "status": "verified"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("slug")
    parser.add_argument("--owner-email", required=True)
    parser.add_argument("--description", default="")
    parser.add_argument("--create", action="store_true", help="Create the room if it is absent")
    parser.add_argument("--environment", choices=("dev", "prod"), required=True)
    args = parser.parse_args()
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,62}", args.slug):
        parser.error("Use a lowercase directory slug of at most 63 characters.")
    key = os.environ.get("SCALEMULE_API_KEY")
    session = os.environ.get("COMMUNITY_STAFF_SESSION")
    if not key or not session:
        parser.error("Set the owning app’s SCALEMULE_API_KEY and the staff member’s COMMUNITY_STAFF_SESSION.")
    origin = "https://api.scalemule.com/v1" if args.environment == "prod" else "https://api-dev.scalemule.com/v1"
    opener = urllib.request.build_opener(NoRedirect())
    def call(path, body=None):
        request = urllib.request.Request(origin + path,
            headers={"x-api-key": key, "Authorization": "Bearer " + session, "Content-Type": "application/json"},
            data=None if body is None else json.dumps(body).encode())
        with opener.open(request, timeout=12) as response:
            payload = json.load(response)
        if payload.get("success") is not True or payload.get("data") is None:
            raise ValueError("The gateway could not confirm the operation.")
        return payload["data"]
    try:
        result = provision(args.slug, args.owner_email, args.description, args.create, call)
    except urllib.error.HTTPError as exc:
        sys.exit(f"The gateway returned HTTP {exc.code}. Check the owning app and staff session.")
    except (urllib.error.URLError, TimeoutError):
        sys.exit("The gateway did not confirm the request. Check the room without --create before retrying.")
    except (ValueError, KeyError) as exc:
        sys.exit(str(exc))
    print(json.dumps(result))


if __name__ == "__main__":
    main()
