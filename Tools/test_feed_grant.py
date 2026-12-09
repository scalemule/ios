import json
import unittest
from email.message import Message
from unittest.mock import Mock, patch
from check_feed_grant import ContractError, check_grant


class FeedGrantTests(unittest.TestCase):
    def check(self, anonymous=401, payload=None, cache="private, no-store"):
        headers = Message()
        headers["Content-Type"] = "application/json"
        signed = Mock(status=200, headers=headers)
        signed.getheader.return_value = cache
        signed.read.return_value = json.dumps({"data": payload}).encode()
        with patch("check_feed_grant.http.client.HTTPSConnection") as factory:
            conn = factory.return_value
            conn.getresponse.side_effect = [Mock(status=anonymous), signed]
            check_grant("https://example.org/api/public-post", "asset", "photoId", {"Cookie": "session"})
            self.assertNotIn("Cookie", conn.request.call_args_list[0].kwargs["headers"])
            self.assertIn("Cookie", conn.request.call_args_list[1].kwargs["headers"])

    def test_exact_private_decision(self):
        self.check(payload={"photoId": "asset", "videoId": None})

    def test_unavailable_or_redirected_endpoint_and_unsafe_decisions_fail(self):
        for args in ({"anonymous": 404}, {"anonymous": 302}, {"anonymous": 200},
                     {"payload": {"photoId": "asset"}, "cache": "public"},
                     {"payload": {"photoId": "other"}}, {"payload": {"photoId": "asset", "videoId": "other"}}):
            with self.subTest(args=args), self.assertRaises(ContractError):
                self.check(**args)
