#!/usr/bin/env python3
"""Fixture tests for the unwired pairing core (pairing.py).

Standard library only. Every store lives in a test temporary directory.
Secret values are generated in memory and never printed; assertions use
assertFalse/assertTrue so a failure message cannot echo a secret.
"""

import base64
import json
import os
import re
import sqlite3
import tempfile
import threading
import unittest

import pairing
from pairing import (
    PairingStore,
    PayloadError,
    Secret,
    decode_payload,
    encode_payload,
    payload_for_offer,
)

HERE = os.path.dirname(os.path.abspath(__file__))
BASE_URL = "https://bridge.example.test/mission"
LABELS = {"environment_name": "Sample desk", "environment_role": "primary"}


class FakeClock:
    def __init__(self, now=1_000_000.0):
        self.now = now

    def __call__(self):
        return self.now

    def advance(self, seconds):
        self.now += seconds


def _encode_body(body, prefix=pairing.PAYLOAD_PREFIX):
    raw = json.dumps(body, separators=(",", ":")).encode("utf-8")
    return prefix + base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def _race(fn, count=8):
    barrier = threading.Barrier(count)
    results = [None] * count
    errors = []

    def worker(index):
        try:
            barrier.wait()
            results[index] = fn()
        except Exception as exc:  # recorded, not printed
            errors.append(type(exc).__name__)

    threads = [threading.Thread(target=worker, args=(i,)) for i in range(count)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(60)
    return results, errors


class PairingProbe(unittest.TestCase):
    def setUp(self):
        self.tempdir = tempfile.TemporaryDirectory(prefix="pairing-fixture-")
        self.addCleanup(self.tempdir.cleanup)
        self.path = os.path.join(self.tempdir.name, "pairing.sqlite")
        self.clock = FakeClock()
        self.store = PairingStore(self.path, clock=self.clock)

    # -- helpers ---------------------------------------------------------

    def rows(self, table):
        con = sqlite3.connect(self.path)
        con.row_factory = sqlite3.Row
        try:
            return [dict(r) for r in con.execute("SELECT * FROM " + table)]
        finally:
            con.close()

    def store_dump(self):
        con = sqlite3.connect(self.path)
        try:
            text = "\n".join(con.iterdump())
        finally:
            con.close()
        with open(self.path, "rb") as handle:
            raw = handle.read()
        return text, raw

    def assert_absent_from_store(self, *secrets_):
        text, raw = self.store_dump()
        for secret in secrets_:
            value = secret.reveal() if isinstance(secret, Secret) else secret
            self.assertFalse(value in text, "plain secret found in store rows")
            self.assertFalse(value.encode("utf-8") in raw,
                             "plain secret found in store file")

    def full_pair(self, grant_controls=False, requested_scope="read"):
        offer = self.store.create_offer(requested_scope=requested_scope)
        claim = self.store.claim(offer.pairing_id, offer.code, "Sample phone")
        self.assertIsNotNone(claim)
        self.assertTrue(self.store.approve(offer.pairing_id,
                                           grant_controls=grant_controls))
        collected = self.store.collect(offer.pairing_id, claim.claim_secret)
        self.assertIsNotNone(collected)
        return offer, claim, collected

    # -- offer -----------------------------------------------------------

    def test_offer_defaults_and_entropy(self):
        offer = self.store.create_offer()
        self.assertEqual(offer.state, "offered")
        self.assertEqual(offer.requested_scope, "read")
        self.assertEqual(offer.expires_at - offer.created_at, 120)
        self.assertEqual(pairing.DEFAULT_TTL_SECONDS, 120)
        self.assertTrue(re.fullmatch(r"[0-9a-f]{32}", offer.pairing_id))
        self.assertGreaterEqual(pairing.CODE_BYTES * 8, 128)
        self.assertGreaterEqual(pairing.CLAIM_SECRET_BYTES * 8, 128)
        self.assertGreaterEqual(pairing.CREDENTIAL_BYTES * 8, 256)
        # 16 random bytes -> 22 base64url characters.
        self.assertGreaterEqual(len(offer.code.reveal()), 22)
        row = self.rows("pairing_offers")[0]
        self.assertEqual(row["state"], "offered")
        self.assertEqual(row["requested_scope"], "read")
        self.assertEqual(len(row["code_hash"]), 64)
        self.assertIsNone(row["claim_secret_hash"])
        self.assert_absent_from_store(offer.code)
        self.assertEqual(self.rows("paired_devices"), [])

    def test_offer_rejects_unknown_scope_and_bad_ttl(self):
        for scope in ("admin", "READ", "", None):
            with self.assertRaises(ValueError):
                self.store.create_offer(requested_scope=scope)
        for ttl in (0, -1, True, 1.5, pairing.MAX_TTL_SECONDS + 1):
            with self.assertRaises(ValueError):
                self.store.create_offer(ttl_seconds=ttl)

    def test_offers_are_unique(self):
        first = self.store.create_offer()
        second = self.store.create_offer()
        self.assertNotEqual(first.pairing_id, second.pairing_id)
        self.assertFalse(first.code == second.code)

    # -- happy path ------------------------------------------------------

    def test_happy_path_default_scope_read(self):
        offer = self.store.create_offer()
        claim = self.store.claim(offer.pairing_id, offer.code, "  Sample phone  ")
        self.assertIsNotNone(claim)
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "claimed")
        self.assertTrue(self.store.approve(offer.pairing_id))
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "approved")
        collected = self.store.collect(offer.pairing_id, claim.claim_secret)
        self.assertIsNotNone(collected)
        self.assertEqual(collected.scope, "read")
        self.assertEqual(collected.label, "Sample phone")
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "collected")
        self.assertGreaterEqual(len(collected.credential.reveal()), 43)
        devices = self.rows("paired_devices")
        self.assertEqual(len(devices), 1)
        device = devices[0]
        self.assertEqual(device["device_id"], collected.device_id)
        self.assertEqual(device["label"], "Sample phone")
        self.assertEqual(device["scope"], "read")
        self.assertEqual(device["created_at"], self.clock.now)
        self.assertEqual(device["last_seen_at"], self.clock.now)
        self.assertIsNone(device["revoked_at"])
        self.assertEqual(len(device["credential_hash"]), 64)
        status, record = self.store.lookup_credential(collected.credential)
        self.assertEqual(status, "active")
        self.assertEqual(record.device_id, collected.device_id)
        self.assert_absent_from_store(offer.code, claim.claim_secret,
                                      collected.credential)

    def test_requested_controls_still_defaults_to_read(self):
        _, _, collected = self.full_pair(requested_scope="controls")
        self.assertEqual(collected.scope, "read")

    def test_controls_only_when_explicitly_granted(self):
        _, _, collected = self.full_pair(grant_controls=True)
        self.assertEqual(collected.scope, "controls")
        for truthy_but_not_true in (1, "yes", "controls", [True]):
            _, _, other = self.full_pair(grant_controls=truthy_but_not_true)
            self.assertEqual(other.scope, "read")

    # -- claim failures --------------------------------------------------

    def test_wrong_code_claim_fails_without_burning(self):
        offer = self.store.create_offer()
        wrong = Secret("A" * 22)
        self.assertIsNone(self.store.claim(offer.pairing_id, wrong, "Phone"))
        self.assertIsNone(self.store.claim(offer.pairing_id, "", "Phone"))
        self.assertIsNone(self.store.claim(offer.pairing_id, None, "Phone"))
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "offered")
        self.assertIsNotNone(self.store.claim(offer.pairing_id, offer.code, "Phone"))

    def test_unknown_or_malformed_pairing_id_claim_fails(self):
        offer = self.store.create_offer()
        self.assertIsNone(self.store.claim("0" * 32, offer.code, "Phone"))
        self.assertIsNone(self.store.claim("not-an-id", offer.code, "Phone"))
        self.assertIsNone(self.store.claim(None, offer.code, "Phone"))

    def test_expired_claim_fails_and_burns(self):
        offer = self.store.create_offer()
        self.clock.advance(120)
        self.assertIsNone(self.store.claim(offer.pairing_id, offer.code, "Phone"))
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "expired")
        self.clock.now = offer.created_at  # even a rewound clock cannot revive it
        self.assertIsNone(self.store.claim(offer.pairing_id, offer.code, "Phone"))

    def test_claim_just_before_expiry_succeeds(self):
        offer = self.store.create_offer()
        self.clock.advance(119.999)
        self.assertIsNotNone(self.store.claim(offer.pairing_id, offer.code, "Phone"))

    def test_rejected_claim_fails(self):
        offer = self.store.create_offer()
        self.assertTrue(self.store.reject(offer.pairing_id))
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "rejected")
        self.assertIsNone(self.store.claim(offer.pairing_id, offer.code, "Phone"))

    def test_replayed_claim_fails(self):
        offer = self.store.create_offer()
        first = self.store.claim(offer.pairing_id, offer.code, "Phone")
        self.assertIsNotNone(first)
        self.assertIsNone(self.store.claim(offer.pairing_id, offer.code, "Phone"))
        self.assertIsNone(self.store.claim(offer.pairing_id, offer.code, "Other"))
        row = self.rows("pairing_offers")[0]
        self.assertEqual(row["device_label"], "Phone")

    def test_claim_label_is_bounded_plain_text(self):
        offer = self.store.create_offer()
        for label in ("", "   ", "x" * 65, "bad\nlabel", None, 7):
            with self.assertRaises(ValueError):
                self.store.claim(offer.pairing_id, offer.code, label)
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "offered")
        self.assertIsNotNone(self.store.claim(offer.pairing_id, offer.code, "x" * 64))

    def test_racing_claims_have_one_winner(self):
        offer = self.store.create_offer()
        racer_store = PairingStore(self.path, clock=self.clock)
        results, errors = _race(
            lambda: racer_store.claim(offer.pairing_id, offer.code, "Racer"))
        self.assertEqual(errors, [])
        winners = [r for r in results if r is not None]
        self.assertEqual(len(winners), 1)
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "claimed")
        hashes = {r["claim_secret_hash"] for r in self.rows("pairing_offers")}
        self.assertEqual(len(hashes), 1)
        # Only the winning claim secret can collect.
        self.assertTrue(self.store.approve(offer.pairing_id))
        self.assertIsNotNone(self.store.collect(offer.pairing_id,
                                                winners[0].claim_secret))

    # -- decision --------------------------------------------------------

    def test_approval_alone_mints_nothing(self):
        offer = self.store.create_offer()
        claim = self.store.claim(offer.pairing_id, offer.code, "Phone")
        before = self.rows("pairing_offers")[0]
        self.assertTrue(self.store.approve(offer.pairing_id, grant_controls=True))
        after = self.rows("pairing_offers")[0]
        self.assertEqual(self.rows("paired_devices"), [])
        self.assertEqual(after["approved_scope"], "controls")
        self.assertEqual(after["approved_at"], self.clock.now)
        self.assertIsNone(after["device_id"])
        self.assertIsNone(after["collected_at"])
        changed = {k for k in after if after[k] != before[k]}
        self.assertEqual(changed, {"state", "approved_scope", "approved_at",
                                   "decided_at"})
        con = sqlite3.connect(self.path)
        try:
            columns = [r[1] for r in con.execute("PRAGMA table_info(pairing_offers)")]
        finally:
            con.close()
        self.assertFalse(any("credential" in c for c in columns))
        self.assertIsNotNone(claim)

    def test_approve_requires_claim_and_unexpired(self):
        offer = self.store.create_offer()
        self.assertFalse(self.store.approve(offer.pairing_id))
        self.assertFalse(self.store.approve("0" * 32))
        claimed = self.store.create_offer()
        self.store.claim(claimed.pairing_id, claimed.code, "Phone")
        self.clock.advance(121)
        self.assertFalse(self.store.approve(claimed.pairing_id))
        self.assertEqual(self.store.pairing_state(claimed.pairing_id), "expired")

    def test_reject_burns_claimed_pairing(self):
        offer = self.store.create_offer()
        claim = self.store.claim(offer.pairing_id, offer.code, "Phone")
        self.assertTrue(self.store.reject(offer.pairing_id))
        self.assertFalse(self.store.approve(offer.pairing_id))
        self.assertIsNone(self.store.collect(offer.pairing_id, claim.claim_secret))
        self.assertFalse(self.store.reject(offer.pairing_id))
        self.assertEqual(self.rows("paired_devices"), [])

    def test_reject_after_expiry_reports_expired(self):
        offer = self.store.create_offer()
        self.clock.advance(200)
        self.assertFalse(self.store.reject(offer.pairing_id))
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "expired")

    # -- collect ---------------------------------------------------------

    def test_unapproved_collect_yields_nothing(self):
        offer = self.store.create_offer()
        claim = self.store.claim(offer.pairing_id, offer.code, "Phone")
        self.assertIsNone(self.store.collect(offer.pairing_id, claim.claim_secret))
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "claimed")
        self.assertEqual(self.rows("paired_devices"), [])

    def test_expired_collect_yields_nothing_and_burns(self):
        offer = self.store.create_offer()
        claim = self.store.claim(offer.pairing_id, offer.code, "Phone")
        self.assertTrue(self.store.approve(offer.pairing_id))
        self.clock.advance(120)
        self.assertIsNone(self.store.collect(offer.pairing_id, claim.claim_secret))
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "expired")
        self.assertEqual(self.rows("paired_devices"), [])

    def test_wrong_claim_secret_yields_nothing(self):
        offer = self.store.create_offer()
        claim = self.store.claim(offer.pairing_id, offer.code, "Phone")
        self.assertTrue(self.store.approve(offer.pairing_id))
        for wrong in (Secret("B" * 43), offer.code, "", None):
            self.assertIsNone(self.store.collect(offer.pairing_id, wrong))
        self.assertEqual(self.rows("paired_devices"), [])
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "approved")
        self.assertIsNotNone(self.store.collect(offer.pairing_id, claim.claim_secret))

    def test_second_collect_yields_nothing(self):
        offer, claim, collected = self.full_pair()
        self.assertIsNone(self.store.collect(offer.pairing_id, claim.claim_secret))
        devices = self.rows("paired_devices")
        self.assertEqual(len(devices), 1)
        self.assertEqual(devices[0]["device_id"], collected.device_id)

    def test_racing_collects_have_one_winner(self):
        offer = self.store.create_offer()
        claim = self.store.claim(offer.pairing_id, offer.code, "Phone")
        self.assertTrue(self.store.approve(offer.pairing_id))
        racer_store = PairingStore(self.path, clock=self.clock)
        results, errors = _race(
            lambda: racer_store.collect(offer.pairing_id, claim.claim_secret))
        self.assertEqual(errors, [])
        winners = [r for r in results if r is not None]
        self.assertEqual(len(winners), 1)
        devices = self.rows("paired_devices")
        self.assertEqual(len(devices), 1)
        self.assertEqual(devices[0]["device_id"], winners[0].device_id)
        self.assertIsNone(self.store.collect(offer.pairing_id, claim.claim_secret))
        self.assertEqual(len(self.rows("paired_devices")), 1)

    # -- revocation and lookup -------------------------------------------

    def test_revoked_unknown_active_are_distinct(self):
        _, _, collected = self.full_pair()
        _, _, other = self.full_pair()
        self.assertEqual(self.store.device_status(collected.device_id), "active")
        self.assertEqual(self.store.device_status("0" * 32), "unknown")
        self.clock.advance(5)
        self.assertEqual(self.store.revoke_device(collected.device_id), "revoked")
        first_revoked_at = self.store.device(collected.device_id).revoked_at
        self.assertEqual(first_revoked_at, self.clock.now)
        self.clock.advance(5)
        self.assertEqual(self.store.revoke_device(collected.device_id), "revoked")
        self.assertEqual(self.store.device(collected.device_id).revoked_at,
                         first_revoked_at)
        self.assertEqual(self.store.revoke_device("0" * 32), "unknown")
        self.assertEqual(self.store.device_status(collected.device_id), "revoked")
        self.assertEqual(self.store.device_status(other.device_id), "active")
        status, record = self.store.lookup_credential(collected.credential)
        self.assertEqual(status, "revoked")
        self.assertEqual(record.status, "revoked")
        self.assertEqual(self.store.lookup_credential(Secret("C" * 43)),
                         ("unknown", None))
        self.assertEqual(self.store.lookup_credential(None), ("unknown", None))

    def test_lookup_never_returns_stored_hash(self):
        _, _, collected = self.full_pair()
        stored_hash = self.rows("paired_devices")[0]["credential_hash"]
        status, record = self.store.lookup_credential(collected.credential)
        self.assertEqual(status, "active")
        self.assertFalse(hasattr(record, "credential_hash"))
        self.assertFalse(stored_hash in repr(record))
        self.assertFalse(stored_hash in repr(self.store.device(collected.device_id)))
        # Presenting the stored hash itself is not a usable credential.
        self.assertEqual(self.store.lookup_credential(stored_hash), ("unknown", None))

    # -- secrecy ---------------------------------------------------------

    def test_only_hashes_persisted_across_every_state(self):
        offer, claim, collected = self.full_pair(grant_controls=True)
        rejected = self.store.create_offer()
        self.store.reject(rejected.pairing_id)
        expired = self.store.create_offer()
        self.clock.advance(500)
        self.store.claim(expired.pairing_id, expired.code, "Late phone")
        self.assert_absent_from_store(offer.code, claim.claim_secret,
                                      collected.credential, rejected.code,
                                      expired.code)
        hex64 = re.compile(r"\A[0-9a-f]{64}\Z")
        for row in self.rows("pairing_offers"):
            self.assertTrue(hex64.match(row["code_hash"]))
            if row["claim_secret_hash"] is not None:
                self.assertTrue(hex64.match(row["claim_secret_hash"]))
        for row in self.rows("paired_devices"):
            self.assertTrue(hex64.match(row["credential_hash"]))

    def test_reprs_and_strings_redact_secrets(self):
        offer, claim, collected = self.full_pair()
        payload = payload_for_offer(offer, BASE_URL, LABELS)
        values = (offer.code.reveal(), claim.claim_secret.reveal(),
                  collected.credential.reveal())
        for obj in (offer, claim, collected, payload, offer.code, self.store):
            for text in (repr(obj), str(obj)):
                for value in values:
                    self.assertFalse(value in text, "secret leaked by repr/str")
        with self.assertRaises(TypeError):
            import pickle
            pickle.dumps(offer.code)

    def test_error_messages_never_echo_input(self):
        offer = self.store.create_offer()
        code = offer.code.reveal()
        good = encode_payload(payload_for_offer(offer, BASE_URL, LABELS))
        body = json.loads(base64.urlsafe_b64decode(
            good[len(pairing.PAYLOAD_PREFIX):] + "=="))
        bad_inputs = [
            _encode_body(dict(body, token=code)),
            _encode_body(dict(body, base_url="http://bridge.example.test")),
            _encode_body(dict(body, code=code + "!")),
            "mc-pair:v2:" + good[len(pairing.PAYLOAD_PREFIX):],
            good + "!",
        ]
        for text in bad_inputs:
            with self.assertRaises(PayloadError) as ctx:
                decode_payload(text)
            message = str(ctx.exception)
            self.assertFalse(code in message, "error message echoed a secret")
            self.assertFalse(text in message, "error message echoed input")
            self.assertIsNone(ctx.exception.__cause__)

    # -- payload codec ---------------------------------------------------

    def test_payload_round_trips_exactly(self):
        offer = self.store.create_offer()
        payload = payload_for_offer(offer, BASE_URL, LABELS)
        text = encode_payload(payload)
        self.assertTrue(text.startswith("mc-pair:v1:"))
        decoded = decode_payload(text)
        self.assertEqual(decoded, payload)
        self.assertEqual(encode_payload(decoded), text)
        self.assertEqual(decoded.base_url, BASE_URL)
        self.assertEqual(decoded.pairing_id, offer.pairing_id)
        self.assertTrue(decoded.code == offer.code)
        self.assertEqual(decoded.expires_at, int(offer.expires_at))
        self.assertEqual(dict(decoded.labels), LABELS)
        # The decoded code claims the real offer.
        self.assertIsNotNone(self.store.claim(decoded.pairing_id, decoded.code,
                                              "Phone"))

    def test_payload_has_no_secret_scope_or_state_field(self):
        offer = self.store.create_offer(requested_scope="controls")
        text = encode_payload(payload_for_offer(offer, BASE_URL, {}))
        decoded = decode_payload(text)
        fields = set(vars(type(decoded))["__dataclass_fields__"])
        self.assertEqual(fields, {"base_url", "pairing_id", "code",
                                  "expires_at", "labels"})
        for forbidden in ("token", "credential", "claim_secret", "scope", "state"):
            self.assertFalse(any(forbidden in f for f in fields))
        body = json.loads(base64.urlsafe_b64decode(
            text[len(pairing.PAYLOAD_PREFIX):] + "=="))
        self.assertEqual(set(body), {"base_url", "pairing_id", "code",
                                     "expires_at", "labels"})
        self.assertFalse("controls" in json.dumps(body))

    def test_scope_cannot_come_from_payload(self):
        offer = self.store.create_offer()
        good = encode_payload(payload_for_offer(offer, BASE_URL, {}))
        body = json.loads(base64.urlsafe_b64decode(
            good[len(pairing.PAYLOAD_PREFIX):] + "=="))
        for extra in ({"scope": "controls"}, {"state": "approved"},
                      {"credential": "x" * 43}, {"token": "x" * 43}):
            with self.assertRaises(PayloadError):
                decode_payload(_encode_body(dict(body, **extra)))
        with self.assertRaises(PayloadError):
            decode_payload(_encode_body(dict(body, labels={"scope": "controls"})))
        decoded = decode_payload(good)
        claim = self.store.claim(decoded.pairing_id, decoded.code, "Phone")
        self.assertTrue(self.store.approve(decoded.pairing_id))
        collected = self.store.collect(decoded.pairing_id, claim.claim_secret)
        self.assertEqual(collected.scope, "read")

    def test_payload_rejections(self):
        offer = self.store.create_offer()
        good = encode_payload(payload_for_offer(offer, BASE_URL, LABELS))
        body = json.loads(base64.urlsafe_b64decode(
            good[len(pairing.PAYLOAD_PREFIX):] + "=="))
        cases = {
            "empty": "",
            "not text": None,
            "no prefix": good[len(pairing.PAYLOAD_PREFIX):],
            "foreign version": "mc-pair:v2:" + good[len(pairing.PAYLOAD_PREFIX):],
            "foreign family": "other:v1:" + good[len(pairing.PAYLOAD_PREFIX):],
            "empty body": "mc-pair:v1:",
            "bad base64": "mc-pair:v1:!!!!",
            "bad length": "mc-pair:v1:A",
            "not json": "mc-pair:v1:" + base64.urlsafe_b64encode(b"nope").decode().rstrip("="),
            "json list": _encode_body([1, 2]),
            "oversized": "mc-pair:v1:" + "A" * pairing.MAX_PAYLOAD_CHARS,
            "duplicate key": "mc-pair:v1:" + base64.urlsafe_b64encode(
                ('{"base_url":"%s","base_url":"%s","pairing_id":"%s","code":"%s",'
                 '"expires_at":1,"labels":{}}' % (BASE_URL, BASE_URL, body["pairing_id"],
                                                 body["code"])).encode()).decode().rstrip("="),
            "unknown field": _encode_body(dict(body, extra="x")),
            "unknown label": _encode_body(dict(body, labels={"owner": "x"})),
            "blank label": _encode_body(dict(body, labels={"environment_name": " "})),
            "long label": _encode_body(dict(body, labels={"environment_name": "x" * 65})),
            "labels not object": _encode_body(dict(body, labels=["x"])),
            "http url": _encode_body(dict(body, base_url="http://bridge.example.test")),
            "ftp url": _encode_body(dict(body, base_url="ftp://bridge.example.test")),
            "user in url": _encode_body(dict(body, base_url="https://user@bridge.example.test")),
            "password in url": _encode_body(
                dict(body, base_url="https://user:pw@bridge.example.test")),
            "query in url": _encode_body(dict(body, base_url=BASE_URL + "?x=1")),
            "fragment in url": _encode_body(dict(body, base_url=BASE_URL + "#x")),
            "no host": _encode_body(dict(body, base_url="https:///mission")),
            "bad ipv6": _encode_body(dict(body, base_url="https://[::1")),
            "bad port": _encode_body(dict(body, base_url="https://bridge.example.test:99999")),
            "space in url": _encode_body(dict(body, base_url="https://bridge example.test")),
            "long url": _encode_body(dict(body, base_url="https://b.example.test/" + "x" * 600)),
            "blank url": _encode_body(dict(body, base_url="  ")),
            "bad pairing id": _encode_body(dict(body, pairing_id="xyz")),
            "blank code": _encode_body(dict(body, code="")),
            "short code": _encode_body(dict(body, code="abc")),
            "string expiry": _encode_body(dict(body, expires_at="1")),
            "bool expiry": _encode_body(dict(body, expires_at=True)),
            "zero expiry": _encode_body(dict(body, expires_at=0)),
            "float expiry": _encode_body(dict(body, expires_at=1.5)),
        }
        for field in ("base_url", "pairing_id", "code", "expires_at", "labels"):
            missing = dict(body)
            del missing[field]
            cases["missing " + field] = _encode_body(missing)
            cases["null " + field] = _encode_body(dict(body, **{field: None}))
        for name, text in cases.items():
            with self.subTest(case=name):
                with self.assertRaises(PayloadError):
                    decode_payload(text)

    def test_encode_refuses_non_https_and_url_credentials(self):
        offer = self.store.create_offer()
        for url in ("http://bridge.example.test", "https://u:p@bridge.example.test",
                    "https://bridge.example.test?x", ""):
            with self.assertRaises(PayloadError):
                payload_for_offer(offer, url, {})

    # -- isolation from the running bridge -------------------------------

    def test_bridge_does_not_import_pairing_or_expose_a_route(self):
        with open(os.path.join(HERE, "bridge.py"), encoding="utf-8") as handle:
            source = handle.read()
        self.assertFalse(re.search(r"^\s*(import|from)\s+pairing\b", source, re.M))
        self.assertFalse(re.search(r"\bpairing\b", source))
        self.assertFalse("/api/pair" in source)
        self.assertFalse("mc-pair" in source)


if __name__ == "__main__":
    unittest.main(verbosity=2)
