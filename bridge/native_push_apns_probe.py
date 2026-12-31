#!/usr/bin/env python3
"""Fixture tests for sending native notifications. Nothing leaves the machine.

The signing tests need the cryptography library and the request tests need
httpx[http2]; without them those tests are skipped and the rest still run.
"""

import base64
import json
import os
import re
import sqlite3
import tempfile
import threading
import unittest

import native_push_apns as apns
from native_push_sender import (
    NativePushPlanner, PlannedNativeNotification, TransportResult,
    ensure_registration_table)

try:
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec, utils
except ImportError:
    ec = None
try:
    import h2  # noqa: F401
    import httpx
except ImportError:
    httpx = None

HERE = os.path.dirname(os.path.abspath(__file__))
ROSTER = os.path.join(
    HERE, "..", "ios", "MissionControl", "Models", "AgentRoster.swift")
COPY = os.path.join(
    HERE, "..", "ios", "MissionControl", "Models", "HumanCopy.swift")
PHONE = "ab" * 32
TOPIC = "com.example.app"
NOW = 1_800_000_000
PREFERENCES = {
    "finished": True, "stuck": True, "needs_approval": True, "failed": True,
    "time_sensitive_approval": False,
}


class FakeSpine:
    def __init__(self):
        self.cond = threading.Condition()
        self.ring = []
        self.head = 0
        self.loaded = True

    def add(self, seq, kind="completed", age=0, assignee="antman", **extra):
        self.ring.append({
            "seq": seq, "kind": kind, "task_id": "t_1",
            "created_at": NOW - age, "payload": None,
            "task": {"title": "Sample task", "assignee": assignee}, **extra})
        self.head = seq


class FakeTransport:
    def __init__(self, status="success"):
        self.status = status
        self.plans = []

    def send(self, plan):
        self.plans.append(plan)
        return TransportResult(self.status)


def plan():
    return PlannedNativeNotification(
        event_id=1, device_token=PHONE, platform="ios", topic=TOPIC,
        payload={"event_kind": "finished"}, payload_json=b'{"aps":{}}')


class ConfigTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.key_file = os.path.join(folder.name, "key.p8")
        with open(self.key_file, "w", encoding="utf-8") as handle:
            handle.write("not a key")
        self.good = {
            "BRIDGE_APNS_KEY_FILE": self.key_file,
            "BRIDGE_APNS_KEY_ID": "ABCDE12345",
            "BRIDGE_APNS_TEAM_ID": "TEAM123456",
        }

    def test_nothing_set_means_off_without_a_word(self):
        said = []
        self.assertIsNone(apns.ApnsConfig.from_environment({}))
        self.assertFalse(apns.start(
            "push", "board", FakeSpine(), bool, environ={},
            report=said.append))
        self.assertEqual(said, [])

    def test_complete_settings_choose_the_right_apple_server(self):
        config = apns.ApnsConfig.from_environment(self.good)
        self.assertEqual(config.host, apns.PRODUCTION_HOST)
        config = apns.ApnsConfig.from_environment(
            {**self.good, "BRIDGE_APNS_SANDBOX": "1"})
        self.assertEqual(config.host, apns.SANDBOX_HOST)
        self.assertNotIn(self.key_file, repr(config))
        self.assertNotIn("ABCDE12345", repr(config))

    def test_each_wrong_setting_is_named(self):
        for change, expected in (
                ({"BRIDGE_APNS_KEY_ID": ""}, "BRIDGE_APNS_KEY_ID must also"),
                ({"BRIDGE_APNS_TEAM_ID": "short"}, "BRIDGE_APNS_TEAM_ID must"),
                ({"BRIDGE_APNS_SANDBOX": "maybe"}, "BRIDGE_APNS_SANDBOX"),
                ({"BRIDGE_APNS_KEY_FILE": self.key_file + ".gone"},
                 "is not there")):
            with self.subTest(change=change):
                with self.assertRaises(apns.NotificationSetupError) as caught:
                    apns.ApnsConfig.from_environment({**self.good, **change})
                self.assertIn(expected, str(caught.exception))
                self.assertNotIn(self.key_file, str(caught.exception))

    def test_a_bad_key_file_turns_sending_off_and_says_so(self):
        said = []
        with tempfile.TemporaryDirectory() as folder:
            started = apns.start(
                os.path.join(folder, "push.db"),
                os.path.join(folder, "board.db"), FakeSpine(), bool,
                environ=self.good, report=said.append)
        self.assertFalse(started)
        self.assertEqual(len(said), 1)
        self.assertTrue(said[0].startswith("are off: "))
        self.assertNotIn(self.key_file, said[0])


class OutcomeTests(unittest.TestCase):
    def test_apples_answers(self):
        for status, reason, expected in (
                (200, None, "success"),
                (410, "Unregistered", "dead_registration"),
                (410, "ExpiredToken", "dead_registration"),
                (429, "TooManyRequests", "transient_failure"),
                (500, "InternalServerError", "transient_failure"),
                (503, "ServiceUnavailable", "transient_failure"),
                (403, "ExpiredProviderToken", "transient_failure"),
                (403, "InvalidProviderToken", "permanent_failure"),
                (400, "BadDeviceToken", "permanent_failure"),
                (400, "DeviceTokenNotForTopic", "permanent_failure"),
                (413, "PayloadTooLarge", "permanent_failure")):
            with self.subTest(status=status, reason=reason):
                self.assertEqual(apns.outcome_for(status, reason), expected)


@unittest.skipIf(ec is None, "cryptography is not installed")
class SigningTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.key = ec.generate_private_key(ec.SECP256R1())
        self.key_file = os.path.join(folder.name, "key.p8")
        self.write_key(self.key)
        self.config = apns.ApnsConfig(
            self.key_file, "ABCDE12345", "TEAM123456")
        self.now = NOW

    def write_key(self, key):
        with open(self.key_file, "wb") as handle:
            handle.write(key.private_bytes(
                serialization.Encoding.PEM,
                serialization.PrivateFormat.PKCS8,
                serialization.NoEncryption()))

    def clock(self):
        return self.now

    @staticmethod
    def decode(part):
        return base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))

    def test_signature_is_the_form_apple_checks(self):
        header, claims, signature = apns.ProviderToken(
            self.config, self.clock).value().split(".")
        self.assertEqual(json.loads(self.decode(header)),
                         {"alg": "ES256", "kid": "ABCDE12345"})
        self.assertEqual(json.loads(self.decode(claims)),
                         {"iss": "TEAM123456", "iat": NOW})
        raw = self.decode(signature)
        self.assertEqual(len(raw), 64)
        self.key.public_key().verify(
            utils.encode_dss_signature(
                int.from_bytes(raw[:32], "big"),
                int.from_bytes(raw[32:], "big")),
            (header + "." + claims).encode("ascii"),
            ec.ECDSA(hashes.SHA256()))

    def test_signature_is_reused_then_renewed(self):
        token = apns.ProviderToken(self.config, self.clock)
        first = token.value()
        self.now += apns.PROVIDER_TOKEN_SECONDS - 1
        self.assertEqual(token.value(), first)
        self.now += 1
        self.assertNotEqual(token.value(), first)

    def test_another_kind_of_key_is_refused(self):
        self.write_key(ec.generate_private_key(ec.SECP384R1()))
        with self.assertRaises(apns.NotificationSetupError):
            apns.ProviderToken(self.config)

    def make_transport(self, handler):
        self.said, self.waits = [], []
        client = httpx.Client(transport=httpx.MockTransport(handler))
        self.addCleanup(client.close)
        return apns.ApnsTransport(
            self.config, client=client, clock=self.clock,
            sleep=self.waits.append, report=self.said.append)

    @unittest.skipIf(httpx is None, "httpx[http2] is not installed")
    def test_request_has_what_apple_requires(self):
        seen = []

        def handler(request):
            seen.append(request)
            return httpx.Response(200)

        result = self.make_transport(handler).send(plan())
        self.assertEqual(result.status, "success")
        request = seen[0]
        self.assertEqual(str(request.url),
                         apns.PRODUCTION_HOST + "/3/device/" + PHONE)
        self.assertEqual(request.method, "POST")
        self.assertEqual(request.content, b'{"aps":{}}')
        self.assertEqual(request.headers["apns-topic"], TOPIC)
        self.assertEqual(request.headers["apns-push-type"], "alert")
        self.assertEqual(request.headers["apns-priority"], "10")
        self.assertEqual(request.headers["apns-expiration"],
                         str(NOW + apns.DELIVERY_WINDOW_SECONDS))
        self.assertTrue(
            request.headers["authorization"].startswith("bearer ey"))
        self.assertEqual((self.said, self.waits), ([], []))

    @unittest.skipIf(httpx is None, "httpx[http2] is not installed")
    def test_failures_are_reported_without_the_phone_or_the_key(self):
        def unreachable(request):
            raise httpx.ConnectError("no route to " + str(request.url))

        def odd(request):
            return httpx.Response(
                400, json={"reason": "phone " + PHONE + " unknown"})

        for handler, expected, waits in (
                (unreachable, "transient_failure", 1),
                (lambda request: httpx.Response(503, content=b"<html>"),
                 "transient_failure", 1),
                (lambda request: httpx.Response(
                    410, json={"reason": "Unregistered"}),
                 "dead_registration", 0),
                (odd, "permanent_failure", 0)):
            with self.subTest(expected=expected):
                transport = self.make_transport(handler)
                self.assertEqual(transport.send(plan()).status, expected)
                self.assertEqual(len(self.waits), waits)
                self.assertEqual(len(self.said), 1)
                self.assertNotIn(PHONE, self.said[0])

    @unittest.skipIf(httpx is None, "httpx[http2] is not installed")
    def test_an_expired_signature_is_replaced_before_the_retry(self):
        used = []

        def handler(request):
            used.append(request.headers["authorization"])
            self.now += 1
            return httpx.Response(
                403, json={"reason": "ExpiredProviderToken"})

        transport = self.make_transport(handler)
        transport.send(plan())
        transport.send(plan())
        self.assertNotEqual(used[0], used[1])

    @unittest.skipIf(httpx is None, "httpx[http2] is not installed")
    def test_the_real_client_speaks_http2(self):
        client = apns.ApnsTransport._make_client()
        self.addCleanup(client.close)
        self.assertTrue(client._transport._pool._http2)


class ServiceTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.push_db = os.path.join(folder.name, "push.db")
        self.planner = NativePushPlanner(
            self.push_db, os.path.join(folder.name, "board.db"))
        self.spine = FakeSpine()
        self.transport = FakeTransport()
        self.active = {"dev_1": True}
        self.service = apns.NativePushService(
            self.planner, self.transport, self.spine,
            lambda device_id: self.active[device_id], clock=lambda: NOW)

    def register(self, token=PHONE, device_id=None, show_task_names=0):
        con = sqlite3.connect(self.push_db)
        ensure_registration_table(con)
        con.execute(
            "INSERT INTO native_push_subscriptions VALUES (?, 'ios', ?, ?, ?,"
            " 1, 1, ?)",
            (token, TOPIC, json.dumps(PREFERENCES), show_task_names,
             device_id))
        con.commit()
        con.close()

    def registered(self):
        con = sqlite3.connect(self.push_db)
        try:
            return con.execute(
                "SELECT COUNT(*) FROM native_push_subscriptions").fetchone()[0]
        finally:
            con.close()

    def test_first_run_sends_no_backlog_then_new_work_is_sent_once(self):
        self.register()
        self.spine.add(5)
        self.assertEqual(self.service.run_once(), 0)
        self.spine.add(6)
        self.spine.add(7, "heartbeat")
        self.assertEqual(self.service.run_once(), 1)
        self.assertEqual(self.service.run_once(), 0)
        sent = self.transport.plans[0].payload
        self.assertEqual(sent["aps"]["alert"]["title"],
                         "Ant-Man finished a task")
        self.assertEqual(sent["agent_id"], "antman")
        self.assertEqual(sent["task_id"], "t_1")
        self.assertNotIn("Sample task", json.dumps(sent))

    def test_task_name_only_when_that_phone_asked(self):
        self.register(show_task_names=1)
        self.service.run_once()
        self.spine.add(1, "blocked",
                       payload={"reason": "review-required: look"})
        self.service.run_once()
        alert = self.transport.plans[0].payload["aps"]["alert"]
        self.assertEqual(alert["title"], "Ant-Man needs your approval")
        self.assertEqual(alert["body"], "Review: Sample task")

    def test_old_news_after_downtime_is_not_sent(self):
        self.register()
        self.spine.add(1)
        self.service.run_once()
        self.spine.add(2, age=apns.MAX_EVENT_AGE_SECONDS + 1)
        self.spine.add(3, age=60)
        self.assertEqual(self.service.run_once(), 1)
        self.assertEqual(self.transport.plans[0].event_id, 3)
        self.assertEqual(self.planner.cursor(), 3)

    def test_removed_device_gets_nothing_more(self):
        self.register(device_id="dev_1")
        self.service.run_once()
        self.spine.add(1)
        self.assertEqual(self.service.run_once(), 1)
        self.active["dev_1"] = False
        self.spine.add(2)
        self.assertEqual(self.service.run_once(), 0)
        self.assertEqual(self.registered(), 0)

    def test_unreadable_device_list_sends_and_deletes_nothing(self):
        self.register(device_id="dev_1")
        self.service.run_once()
        self.spine.add(1)

        def broken(device_id):
            raise sqlite3.OperationalError("database is locked")

        self.service._device_is_active = broken
        with self.assertRaises(sqlite3.OperationalError):
            self.service.run_once()
        self.assertEqual(self.registered(), 1)
        self.assertEqual(self.transport.plans, [])
        self.service._device_is_active = lambda device_id: True
        self.assertEqual(self.service.run_once(), 1)

    def test_a_replaced_board_is_followed(self):
        self.register()
        self.spine.add(1)
        self.service.run_once()
        self.spine.add(2)
        self.service.run_once()
        self.spine.ring.clear()
        self.spine.add(1)
        self.service.run_once()
        self.assertEqual(self.planner.cursor(), 1)
        self.spine.add(2)
        self.assertEqual(self.service.run_once(), 1)

    def test_board_not_loaded_yet_changes_nothing(self):
        self.spine.loaded = False
        self.assertEqual(self.service.run_once(), 0)
        self.assertIsNone(self.planner.cursor())

    def test_older_registration_table_gains_the_device_column(self):
        con = sqlite3.connect(self.push_db)
        con.execute(
            "CREATE TABLE native_push_subscriptions (device_token TEXT,"
            " platform TEXT, topic TEXT, preferences_json TEXT,"
            " show_task_names INTEGER, created_at INTEGER,"
            " updated_at INTEGER,"
            " PRIMARY KEY(device_token, platform, topic))")
        con.execute(
            "INSERT INTO native_push_subscriptions VALUES (?, 'ios', ?, ?, 0,"
            " 1, 1)", (PHONE, TOPIC, json.dumps(PREFERENCES)))
        con.commit()
        con.close()
        self.service.run_once()
        self.spine.add(1)
        self.assertEqual(self.service.run_once(), 1)


class NamesTests(unittest.TestCase):
    def test_names_match_the_app(self):
        with open(ROSTER, encoding="utf-8") as handle:
            roster = handle.read()
        with open(COPY, encoding="utf-8") as handle:
            copy = handle.read()
        profiles = re.findall(
            r'profile\("([a-z]+)", team: "[^"]+", source: "([^"]+)"', roster)
        self.assertTrue(profiles)
        table = roster[roster.index("legacyAliases: [String: String]"):
                       roster.index("private static let sourceAliases")]
        aliases = dict(re.findall(r'^\s*"([^"]+)": "([^"]+)",$', table, re.M))
        self.assertTrue(aliases)
        aliases.update((source, callsign) for callsign, source in profiles)
        self.assertEqual(apns.AGENT_ALIASES, aliases)
        display = copy[copy.index("func agentDisplayName"):]
        display = dict(re.findall(
            r'case "([a-z]+)": "([^"]+)"',
            display[:display.index("default:")]))
        self.assertEqual(apns.AGENT_NAMES, {
            callsign: display.get(callsign, callsign.capitalize())
            for callsign, _ in profiles})

    def test_any_name_on_the_board_becomes_the_apps(self):
        self.assertEqual(apns.agent_identity(" AntMan "),
                         ("antman", "Ant-Man"))
        self.assertEqual(apns.agent_identity("docker-senior-engineer"),
                         ("antman", "Ant-Man"))
        self.assertEqual(apns.agent_identity("storm"), ("thor", "Thor"))
        self.assertEqual(apns.agent_identity("Some helper"),
                         ("Some helper", "Some helper"))
        self.assertEqual(apns.agent_identity(None), (None, None))


if __name__ == "__main__":
    unittest.main()
