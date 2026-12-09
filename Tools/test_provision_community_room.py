import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("community", Path(__file__).with_name("provision-community-room.py"))
community = importlib.util.module_from_spec(spec)
spec.loader.exec_module(community)

class ProvisionTests(unittest.TestCase):
    def test_verified_owner_required_even_when_create_returns_existing_room(self):
        staff = "019b0000-0000-7000-8000-0000000000aa"
        room_id = "019b0000-0000-7000-8000-0000000000bb"
        existing = {"id": room_id, "name": "bay-area", "visibility": "public"}
        detail = {**existing, "conversation_type": "channel", "created_by": staff,
                  "participants": [{"user_id": staff, "role": "owner"}]}
        reads = {"/auth/me": {"email_verified": True, "email": "owner@example.test", "id": staff},
                 "/chat/channels?search=bay-area": [], "/chat/conversations/" + room_id: detail}
        writes = []
        def call(path, body=None):
            if body is None: return reads[path]
            writes.append(path)
            return existing
        request = lambda create: community.provision("bay-area", "owner@example.test", "Regional", create, call)
        self.assertEqual(request(False)["status"], "unprovisioned")
        self.assertEqual(writes, [])
        self.assertEqual(request(True)["id"], room_id)
        self.assertEqual(writes, ["/chat/channels"])
        reads["/chat/channels?search=bay-area"] = [existing]
        self.assertEqual(request(True)["status"], "verified")
        self.assertEqual(len(writes), 1)
        detail["participants"][0]["role"] = "member"
        with self.assertRaises(ValueError): request(True)
        reads["/auth/me"]["email_verified"] = False
        with self.assertRaises(ValueError): request(True)
