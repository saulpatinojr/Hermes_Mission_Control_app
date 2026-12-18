#!/usr/bin/env python3
"""Fixture tests for the unwired pairing core (pairing.py).

Standard library only. Every store lives in a test temporary directory.
Secret values are generated in memory and never printed; assertions use
assertFalse/assertTrue so a failure message cannot echo a secret.
"""

import base64
import json
import ntpath
import os
import re
import sqlite3
import tempfile
import threading
import time
import unittest
from unittest import mock

import pairing
from pairing import (
    Offer,
    PairingPayload,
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


SURROGATE = "\ud800"
BAD_IDS = (None, 5, 1.5, b"0" * 32, {"id": "x"}, ["x"], "", "0" * 31,
           "A" * 32, "g" * 32, SURROGATE * 32, "0" * 31 + SURROGATE)
BAD_TOKENS = (None, 5, b"A" * 22, {"x": 1}, ["x"], "", "A" * 21,
              "A" * (pairing.MAX_SECRET_CHARS + 1), "A" * 100_000,
              SURROGATE * 22, "A" * 21 + SURROGATE, "\u00e9" * 22,
              "A" * 21 + "!", "A" * 21 + " ")
BAD_PLAIN = ("\x00", "\x1b", "\x7f", "\u0085", "\u009b", "\u2028", "\u2029",
             "\u202e", "\u2066", "\u200b", "\ufeff", SURROGATE, "\udfff",
             "\ue000")
BAD_AUTHORITIES = (
    "https://example.test:",
    "https://example.test:/mission",
    "https://example.test:0",
    "https://example.test:65536",
    "https://example.test:99999",
    "https://example.test:+443",
    "https://example.test:443:443",
    "https://example.test\\@other.test",
    "https://exa\\mple.test",
    "https://example.test\\mission",
    "https://|host|",
    "https://host%2f.evil",
    "https://host%2F.evil/x",
    "https://[v1.fe80]",
    "https://[fe80::1%25zone]",
    "https://[::1",
    "https://::1",
    "https://[::1]:",
    "https://[]",
    "https://exam\u3000ple.test",
    "https://exam\u00a0ple.test",
    SURROGATE.join(("https://", ".example.test")),
    "https://ex\u00e9mple.test",
    "https://-bad.example.test",
    "https://bad-.example.test",
    "https://example..test",
    "https://.example.test",
    "https://example.test.",
    "https://under_score.test",
    "https://" + "a" * 64 + ".test",
    "https://1.2.3",
    "https://256.1.1.1",
    "https://01.2.3.4",
    "https://user@example.test",
    "https://:pw@example.test",
    "https:example.test",
    "https:/example.test",
    "https://",
    "https:///mission",
    "HTTPS://example.test",
    "http://example.test",
    "ftp://example.test",
    "https://example.test?x",
    "https://example.test#x",
    "https://example.test?",
    "https://example.test#",
)
GOOD_URLS = (
    "https://example.test",
    "https://example.test/",
    "https://example.test:8443/mission/path",
    "https://sub-domain.example.test",
    "https://192.0.2.10",
    "https://192.0.2.10:8443",
    "https://[2001:db8::1]",
    "https://[2001:db8::1]:8443/mission",
    "https://localhost:1",
)


def _caught(fn, *args):
    """Call fn and return the exception it raised, with its traceback.

    assertRaises drops the traceback, so frame checks need this instead.
    """
    try:
        fn(*args)
    except Exception as exc:  # returned for inspection, never printed
        return exc
    return None


def _frames(exc):
    tb = exc.__traceback__
    while tb is not None:
        yield tb.tb_frame
        tb = tb.tb_next


NUMERIC_HOSTS = (
    "https://0x7f000001",
    "https://0X7F000001",
    "https://0x7f.0.0.1",
    "https://0x7f.1",
    "https://127.0.0.0x1",
    "https://127.1.0x0",
    "https://example.123",
    "https://example.0x",
    "https://example.0xAbC",
    "https://bridge.example.test.0x10:8443/mission",
    "https://10.0x0.0.1",
    "https://2130706433",
    "https://0x",
)
NAMED_HOSTS = (
    "https://123.example.test",
    "https://0x7f.example.test",
    "https://example.0xg",
    "https://host-1.example.test:8443",
)
LEADING_ZERO_PORTS = (
    "https://bridge.example.test:08443",
    "https://bridge.example.test:0443/mission",
    "https://bridge.example.test:00001",
    "https://192.0.2.10:0443",
    "https://[2001:db8::1]:08443",
)
BAD_PATHS = (
    "/<mission>", "/a<b", "/a>b", '/a"b', "/a{b}", "/a|b", "/a^b", "/a`b",
    "/%", "/%4", "/%zz", "/%g0", "/a%2", "/%00", "/a%00b", "/%0a", "/%0D",
    "/%1f", "/%7f", "/%7F", "/%c3%a9", "/%ff", "/%2f", "/%2F", "/a%2fb",
    "/%5c", "/%5C", "/.", "/./", "/..", "/../", "/a/./b", "/a/../b",
    "/a/..", "/%2e", "/%2E", "/%2e%2e", "/.%2E", "/%2e./x", "/a/%2E%2e/b",
    "//", "//evil.example.test", "/a//b", "/a/b//",
)
GOOD_PATHS = (
    "/", "/mission", "/mission/", "/a/b/c", "/a%20b", "/%25", "/a%2Db",
    "/a.b/c..d/...", "/.well-known/x", "/~team/x;y=1,z", "/@scope:1",
    "/!$&'()*+=", "/%41%42",
)


def _race(fn, count=8):
    barrier = threading.Barrier(count)
    results = [None] * count
    errors = []

    def worker(index):
        try:
            barrier.wait()
            results[index] = fn(index)
        except Exception as exc:  # recorded by type only, never printed
            errors.append(type(exc).__name__)

    threads = [threading.Thread(target=worker, args=(i,)) for i in range(count)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(60)
    finished = not any(thread.is_alive() for thread in threads)
    return results, errors, finished


class PairingProbe(unittest.TestCase):
    def setUp(self):
        self.tempdir = tempfile.TemporaryDirectory(prefix="pairing-fixture-")
        self.addCleanup(self.tempdir.cleanup)
        self.path = os.path.join(self.tempdir.name, "pairing.sqlite")
        self.clock = FakeClock()
        self.store = PairingStore(self.path, clock=self.clock)

    # -- helpers ---------------------------------------------------------

    def forbid_store_access(self):
        """Make any store connection fail loudly for the rest of a test."""
        opened = []

        def refuse_connect():
            opened.append(1)
            raise AssertionError("the store was opened")

        self.store._connect = refuse_connect
        self.addCleanup(self.allow_store_access)
        return opened

    def allow_store_access(self):
        self.store.__dict__.pop("_connect", None)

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
        results, errors, finished = _race(
            lambda i: racer_store.claim(offer.pairing_id, offer.code,
                                        "Racer {}".format(i)))
        self.assertTrue(finished, "a racing claim thread did not finish")
        self.assertEqual(errors, [])
        winners = [r for r in results if r is not None]
        self.assertEqual(len(winners), 1)
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "claimed")
        hashes = {r["claim_secret_hash"] for r in self.rows("pairing_offers")}
        self.assertEqual(len(hashes), 1)
        stored_label = self.rows("pairing_offers")[0]["device_label"]
        winner_index = results.index(winners[0])
        self.assertEqual(stored_label, "Racer {}".format(winner_index))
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

    def test_approve_and_reject_fail_closed_on_typed_corrupt_expiry(self):
        for bad_expiry in ("not numeric", sqlite3.Binary(b"bad")):
            claimed_offer = self.store.create_offer()
            self.assertIsNotNone(self.store.claim(
                claimed_offer.pairing_id, claimed_offer.code, "Phone"))
            con = sqlite3.connect(self.path)
            try:
                con.execute(
                    "UPDATE pairing_offers SET expires_at = ? WHERE pairing_id = ?",
                    (bad_expiry, claimed_offer.pairing_id))
                con.commit()
            finally:
                con.close()
            self.assertFalse(self.store.approve(claimed_offer.pairing_id))
            self.assertEqual(
                self.store.pairing_state(claimed_offer.pairing_id), "claimed")

            offered = self.store.create_offer()
            con = sqlite3.connect(self.path)
            try:
                con.execute(
                    "UPDATE pairing_offers SET expires_at = ? WHERE pairing_id = ?",
                    (bad_expiry, offered.pairing_id))
                con.commit()
            finally:
                con.close()
            self.assertFalse(self.store.reject(offered.pairing_id))
            self.assertEqual(
                self.store.pairing_state(offered.pairing_id), "offered")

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
        results, errors, finished = _race(
            lambda i: racer_store.collect(offer.pairing_id, claim.claim_secret))
        self.assertTrue(finished, "a racing collect thread did not finish")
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
        # assertTrue keeps a failure from printing the payload or code.
        self.assertTrue(decoded == payload, "decoded payload differs")
        self.assertTrue(encode_payload(decoded) == text, "re-encoding differs")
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

    # -- malformed input (review fixes) ----------------------------------

    def body_of(self, text):
        return json.loads(base64.urlsafe_b64decode(
            text[len(pairing.PAYLOAD_PREFIX):] + "=="))

    def test_memory_store_is_refused(self):
        for path in (":memory:", " :memory: ", "", "   ", None, 5):
            with self.assertRaises(ValueError):
                PairingStore(path, clock=self.clock)

    def test_store_path_rejects_empty_and_dot_final_components(self):
        for path in ("", ".", "..", "folder/"):
            with self.subTest(path=path):
                with self.assertRaises(ValueError):
                    pairing._normalized_store_path(path)

    def test_windows_parent_components_are_checked_before_dotdot(self):
        directories = {
            ntpath.normcase(r"C:\work"),
            ntpath.normcase(r"C:\work\existing-dir"),
            ntpath.normcase(r"\\server\share\existing-dir"),
            ntpath.normcase(r"\\?\C:\work"),
            ntpath.normcase(r"\\?\C:\work\existing-dir"),
            ntpath.normcase(r"\\?\UNC\server\share\existing-dir"),
            ntpath.normcase(r"C:\work\a"),
            ntpath.normcase(r"C:\work\a\b"),
            ntpath.normcase(r"C:\restricted-survivor\existing-dir"),
        }
        files = {ntpath.normcase(r"C:\work\existing-file")}
        restricted_survivor = ntpath.normcase(r"C:\restricted-survivor")
        checked = []

        def fake_stat(path):
            checked.append(ntpath.normcase(path))
            _, tail = ntpath.splitdrive(path)
            self.assertNotIn(".", tail.split("\\"))
            self.assertNotIn("..", tail.split("\\"))
            path = ntpath.normcase(path)
            if path == restricted_survivor:
                raise PermissionError
            if path in directories:
                mode = pairing.stat_module.S_IFDIR
            elif path in files:
                mode = pairing.stat_module.S_IFREG
            else:
                raise FileNotFoundError
            return os.stat_result((mode, 0, 0, 0, 0, 0, 0, 0, 0, 0))

        def validate(path):
            checked.clear()
            pairing._validate_windows_parent_components(
                path, stat_func=fake_stat, cwd=r"C:\work")

        invalid_cases = (
            (r"C:\work\missing-parent\..",
             r"C:\work\missing-parent", FileNotFoundError),
            (r"C:\work\missing-parent\.\..",
             r"C:\work\missing-parent", FileNotFoundError),
            (r"C:\work\dangling-symlink\..",
             r"C:\work\dangling-symlink", FileNotFoundError),
            (r"C:\work\existing-file\..",
             r"C:\work\existing-file", NotADirectoryError),
            (r"missing-parent\..",
             r"C:\work\missing-parent", FileNotFoundError),
            (r"C:missing-parent\..",
             r"C:\work\missing-parent", FileNotFoundError),
            (r"\work\missing-parent\..",
             r"C:\work\missing-parent", FileNotFoundError),
            (r"\\server\share\missing-parent\..",
             r"\\server\share\missing-parent", FileNotFoundError),
            (r"\\?\C:\work\missing-parent\..",
             r"\\?\C:\work\missing-parent", FileNotFoundError),
            (r"\\?\UNC\server\share\missing-parent\..",
             r"\\?\UNC\server\share\missing-parent", FileNotFoundError),
        )
        for path, target, error_type in invalid_cases:
            with self.subTest(path=path):
                with self.assertRaises(error_type):
                    validate(path)
                self.assertEqual(checked, [ntpath.normcase(target)])

        valid_cases = (
            (r"C:\work\existing-dir\..",
             r"C:\work\existing-dir"),
            (r"existing-dir\..",
             r"C:\work\existing-dir"),
            (r"C:existing-dir\..",
             r"C:\work\existing-dir"),
            (r"\work\existing-dir\..",
             r"C:\work\existing-dir"),
            (r"\\server\share\existing-dir\..",
             r"\\server\share\existing-dir"),
            (r"\\?\C:\work\existing-dir\..",
             r"\\?\C:\work\existing-dir"),
            (r"\\?\UNC\server\share\existing-dir\..",
             r"\\?\UNC\server\share\existing-dir"),
            (r"C:\restricted-survivor\existing-dir\..",
             r"C:\restricted-survivor\existing-dir"),
        )
        for path, target in valid_cases:
            with self.subTest(path=path):
                validate(path)
                self.assertEqual(checked, [ntpath.normcase(target)])

    def test_windows_two_component_collapse_checks_each_removed_directory(self):
        checked = []
        directories = {
            ntpath.normcase(r"C:\work\a"),
            ntpath.normcase(r"C:\work\a\b"),
        }

        def fake_stat(path):
            checked.append(ntpath.normcase(path))
            _, tail = ntpath.splitdrive(path)
            self.assertNotIn(".", tail.split("\\"))
            self.assertNotIn("..", tail.split("\\"))
            normalized = ntpath.normcase(path)
            if normalized not in directories:
                raise AssertionError("surviving or unexpected path was checked")
            return os.stat_result((
                pairing.stat_module.S_IFDIR, 0, 0, 0, 0, 0, 0, 0, 0, 0))

        pairing._validate_windows_parent_components(
            r"C:\work\a\b\..\..", stat_func=fake_stat, cwd=r"C:\work")
        self.assertEqual(checked, [
            ntpath.normcase(r"C:\work\a\b"),
            ntpath.normcase(r"C:\work\a"),
        ])
        self.assertNotIn(ntpath.normcase(r"C:\work"), checked)

    def test_windows_location_validation_keeps_drive_forms(self):
        supported = (
            r"C:\folder\pairing.sqlite",
            r"C:relative.sqlite",
            r"\root-relative\pairing.sqlite",
            r"relative\pairing.sqlite",
            r"\\server\share\pairing.sqlite",
            r"\\?\C:\folder\pairing.sqlite",
            r"\\?\UNC\server\share\pairing.sqlite",
        )
        for path in supported:
            with self.subTest(path=path):
                pairing._validate_windows_location(path)
        for path in (r"::stream", "é:stream", r"1:stream"):
            with self.subTest(path=path):
                with self.assertRaises(ValueError):
                    pairing._validate_windows_location(path)

    def test_windows_path_without_dotdot_skips_incremental_stat(self):
        directory_stat = os.stat_result(
            (pairing.stat_module.S_IFDIR, 0, 0, 0, 0, 0, 0, 0, 0, 0))

        def stat_accessible_parent_only(path):
            if path != r"C:\accessible":
                raise PermissionError
            return directory_stat

        with mock.patch.object(pairing.os, "path", ntpath):
            with mock.patch.object(
                    pairing, "_validate_windows_parent_components") as validator:
                with mock.patch.object(
                        pairing.os, "stat",
                        side_effect=stat_accessible_parent_only) as stat_probe:
                    with mock.patch.object(
                            ntpath, "realpath",
                            return_value=r"C:\accessible"):
                        with mock.patch.object(
                                pairing.os, "lstat",
                                side_effect=FileNotFoundError):
                            result = pairing._normalized_store_path(
                                r"C:\accessible\pairing.sqlite")
                validator.assert_not_called()
                self.assertEqual(
                    [call.args[0] for call in stat_probe.call_args_list],
                    [r"C:\accessible", r"C:\accessible"])
        self.assertEqual(result, r"C:\accessible\pairing.sqlite")

    def test_secret_construction_requires_bounded_ascii_token(self):
        for bad in BAD_TOKENS:
            exc = _caught(Secret, bad)
            self.assertIs(type(exc), ValueError)
            self.assertEqual(str(exc), "secret value is malformed")
            self.assertIsNone(exc.__cause__)
            self.assertIsNone(exc.__context__)
            init_frames = [f for f in _frames(exc) if f.f_code.co_name == "__init__"]
            self.assertEqual(len(init_frames), 1)
            self.assertFalse("value" in init_frames[0].f_locals,
                             "presented value kept in a traceback frame")
            del exc, init_frames
        self.assertTrue(Secret("A" * 22) == Secret("A" * 22))
        self.assertFalse(Secret("A" * 22) == Secret("B" * 22))

    def test_malformed_secrets_are_refused_without_hashing(self):
        offer = self.store.create_offer()
        claim = None
        calls = []
        real_hash = pairing._hash

        def counting_hash(purpose, value):
            calls.append(purpose)
            return real_hash(purpose, value)

        pairing._hash = counting_hash
        try:
            opened = self.forbid_store_access()
            for bad in BAD_TOKENS:
                self.assertIsNone(self.store.claim(offer.pairing_id, bad, "Phone"))
            self.assertEqual(calls, [])
            self.assertEqual(opened, [])
            self.allow_store_access()
            claim = self.store.claim(offer.pairing_id, offer.code, "Phone")
            self.assertTrue(self.store.approve(offer.pairing_id))
            calls.clear()
            opened = self.forbid_store_access()
            for bad in BAD_TOKENS:
                self.assertIsNone(self.store.collect(offer.pairing_id, bad))
                self.assertEqual(self.store.lookup_credential(bad),
                                 ("unknown", None))
            self.assertEqual(calls, [])
            self.assertEqual(opened, [])
            self.allow_store_access()
        finally:
            pairing._hash = real_hash
            self.allow_store_access()
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "approved")
        self.assertIsNotNone(self.store.collect(offer.pairing_id, claim.claim_secret))

    def test_device_label_refuses_non_plain_text(self):
        offer = self.store.create_offer()
        for bad in BAD_PLAIN:
            for label in (bad, "Phone" + bad, bad + "Phone", " " + bad + " "):
                with self.assertRaises(ValueError) as ctx:
                    self.store.claim(offer.pairing_id, offer.code, label)
                self.assertIs(type(ctx.exception), ValueError)
        with self.assertRaises(ValueError):
            self.store.claim(offer.pairing_id, offer.code, "x" * 100_000)
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "offered")
        self.assertEqual(self.rows("pairing_offers")[0]["device_label"], None)
        claim = self.store.claim(offer.pairing_id, offer.code,
                                 "Caf\u00e9 phone \u00a0 2")
        self.assertIsNotNone(claim)

    def test_malformed_ids_are_refused_before_any_store_work(self):
        offer = self.store.create_offer()
        locker = sqlite3.connect(self.path, isolation_level=None)
        locker.execute("BEGIN IMMEDIATE")
        opened = self.forbid_store_access()
        try:
            started = time.monotonic()
            for bad in BAD_IDS:
                with self.subTest(kind=type(bad).__name__):
                    self.assertFalse(self.store.approve(bad))
                    self.assertFalse(self.store.approve(bad, grant_controls=True))
                    self.assertFalse(self.store.reject(bad))
                    self.assertEqual(self.store.revoke_device(bad), "unknown")
                    self.assertIsNone(self.store.device(bad))
                    self.assertEqual(self.store.device_status(bad), "unknown")
                    self.assertIsNone(self.store.pairing_state(bad))
                    self.assertIsNone(self.store.claim(bad, offer.code, "Phone"))
                    self.assertIsNone(self.store.collect(bad, offer.code))
            # Store access is stubbed to fail and the external write lock
            # was held throughout, so any store work would have failed or
            # waited.
            self.assertEqual(opened, [])
            self.assertLess(time.monotonic() - started, 5)
        finally:
            self.allow_store_access()
            locker.execute("ROLLBACK")
            locker.close()
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "offered")

    def test_payload_surrogates_and_non_plain_text_are_refused(self):
        offer = self.store.create_offer()
        body = self.body_of(encode_payload(payload_for_offer(offer, BASE_URL, LABELS)))
        cases = [dict(body, code=SURROGATE * 22),
                 dict(body, code="A" * 21 + SURROGATE),
                 dict(body, pairing_id=SURROGATE * 32),
                 dict(body, base_url="https://example.test/" + SURROGATE),
                 dict(body, labels={SURROGATE: "x"})]
        for bad in BAD_PLAIN:
            cases.append(dict(body, labels={"environment_name": "Desk" + bad}))
        for case in cases:
            text = _encode_body(case)  # JSON escapes keep surrogates as \ud800
            with self.assertRaises(PayloadError) as ctx:
                decode_payload(text)
            self.assertIs(type(ctx.exception), PayloadError)
        for bad in BAD_PLAIN:
            with self.assertRaises(PayloadError):
                payload_for_offer(offer, BASE_URL, {"environment_name": bad})

    def test_malformed_authorities_are_refused(self):
        offer = self.store.create_offer()
        body = self.body_of(encode_payload(payload_for_offer(offer, BASE_URL, {})))
        for index, url in enumerate(BAD_AUTHORITIES):
            with self.subTest(case=index):
                with self.assertRaises(PayloadError):
                    payload_for_offer(offer, url, {})
                with self.assertRaises(PayloadError):
                    decode_payload(_encode_body(dict(body, base_url=url)))
        for url in GOOD_URLS:
            text = encode_payload(payload_for_offer(offer, url, {}))
            self.assertEqual(decode_payload(text).base_url, url)

    def test_decode_error_holds_no_presented_payload(self):
        offer = self.store.create_offer()
        body = self.body_of(encode_payload(payload_for_offer(offer, BASE_URL, {})))
        text = _encode_body(dict(body, extra=offer.code.reveal()))
        exc = _caught(decode_payload, text)
        self.assertIs(type(exc), PayloadError)
        self.assertIsNone(exc.__cause__)
        self.assertIsNone(exc.__context__)
        frames = list(_frames(exc))
        names = [f.f_code.co_name for f in frames]
        # Only the public function's frame remains; the inner decoder frames
        # (which held the decoded body) are not part of the raised error.
        self.assertTrue("decode_payload" in names)
        self.assertFalse("_decode_payload" in names)
        self.assertFalse("_check_fields" in names)
        for frame in frames:
            if frame.f_code.co_name == "decode_payload":
                self.assertFalse("text" in frame.f_locals,
                                 "payload kept in a traceback frame")
        del exc, frames

    def test_label_tuples_and_falsy_labels(self):
        offer = self.store.create_offer()
        good = payload_for_offer(offer, BASE_URL, LABELS)
        bad_tuples = (
            (("environment_name", "A"), ("environment_name", "B")),
            (("environment_name",),),
            (("environment_name", "A", "extra"),),
            ("ab",),
            ((["environment_name"], "A"),),
            ((5, "A"),),
            (("environment_name", 5),),
            (None,),
        )
        for labels in bad_tuples:
            with self.assertRaises(PayloadError) as ctx:
                encode_payload(PairingPayload(good.base_url, good.pairing_id,
                                              good.code, good.expires_at, labels))
            self.assertIs(type(ctx.exception), PayloadError)
        for labels in ([], "", 0, False, (), set(), "environment_name"):
            if labels == ():
                continue  # an empty tuple is the valid "no labels" form
            with self.assertRaises(PayloadError):
                payload_for_offer(offer, BASE_URL, labels)
        self.assertEqual(payload_for_offer(offer, BASE_URL, None).labels, ())
        self.assertEqual(payload_for_offer(offer, BASE_URL, {}).labels, ())
        self.assertEqual(payload_for_offer(offer, BASE_URL, ()).labels, ())

    def test_expiry_bounded_to_safe_integer_range(self):
        offer = self.store.create_offer()
        good = payload_for_offer(offer, BASE_URL, {})
        limit = pairing.MAX_EXPIRES_AT
        self.assertEqual(limit, 2 ** 53 - 1)
        ok = PairingPayload(good.base_url, good.pairing_id, good.code, limit, ())
        self.assertEqual(decode_payload(encode_payload(ok)).expires_at, limit)
        body = self.body_of(encode_payload(ok))
        for value in (limit + 1, 2 ** 63, 2 ** 64, 10 ** 400, -1):
            with self.assertRaises(PayloadError):
                decode_payload(_encode_body(dict(body, expires_at=value)))
            with self.assertRaises(PayloadError):
                encode_payload(PairingPayload(good.base_url, good.pairing_id,
                                              good.code, value, ()))
        for value in (float("inf"), float("nan"), float(2 ** 60), 0, None, "1"):
            hand = Offer(offer.pairing_id, offer.code, offer.created_at, value,
                         "read", "offered")
            with self.assertRaises(PayloadError):
                payload_for_offer(hand, BASE_URL, {})

    def test_rollback_guard_keeps_original_exception(self):
        def run(conn, now):
            conn.execute("ROLLBACK")  # transaction already gone
            raise ZeroDivisionError("original")

        with self.assertRaises(ZeroDivisionError):
            self.store._write(run)
        offer = self.store.create_offer()
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "offered")

    def test_reject_respects_expiry_boundary(self):
        offer = self.store.create_offer()
        self.clock.advance(119.999)
        self.assertTrue(self.store.reject(offer.pairing_id))
        later = self.store.create_offer()
        self.clock.advance(120)
        self.assertFalse(self.store.reject(later.pairing_id))
        self.assertEqual(self.store.pairing_state(later.pairing_id), "expired")

    # -- authority differentials and frame hygiene (second review) --------

    def assert_url_refused(self, offer, body, url):
        with self.assertRaises(PayloadError):
            payload_for_offer(offer, url, {})
        with self.assertRaises(PayloadError):
            decode_payload(_encode_body(dict(body, base_url=url)))

    def assert_url_accepted(self, offer, url):
        text = encode_payload(payload_for_offer(offer, url, {}))
        self.assertEqual(decode_payload(text).base_url, url)

    def test_numeric_final_label_hosts_are_refused(self):
        offer = self.store.create_offer()
        body = self.body_of(encode_payload(payload_for_offer(offer, BASE_URL, {})))
        for index, url in enumerate(NUMERIC_HOSTS):
            with self.subTest(case=index):
                self.assert_url_refused(offer, body, url)
        for url in NAMED_HOSTS:
            self.assert_url_accepted(offer, url)

    def test_leading_zero_ports_are_refused(self):
        offer = self.store.create_offer()
        body = self.body_of(encode_payload(payload_for_offer(offer, BASE_URL, {})))
        for index, url in enumerate(LEADING_ZERO_PORTS):
            with self.subTest(case=index):
                self.assert_url_refused(offer, body, url)
        for url in ("https://bridge.example.test:1",
                    "https://bridge.example.test:65535",
                    "https://[2001:db8::1]:10"):
            self.assert_url_accepted(offer, url)

    def test_url_paths_are_validated(self):
        offer = self.store.create_offer()
        body = self.body_of(encode_payload(payload_for_offer(offer, BASE_URL, {})))
        for index, path in enumerate(BAD_PATHS):
            with self.subTest(case=index):
                self.assert_url_refused(offer, body, "https://bridge.example.test" + path)
                self.assert_url_refused(offer, body, "https://[2001:db8::1]:8443" + path)
        for path in GOOD_PATHS:
            self.assert_url_accepted(offer, "https://bridge.example.test" + path)

    def test_sqlite_uri_encodes_windows_unc_and_extended_paths(self):
        self.assertEqual(
            pairing._windows_sqlite_uri(
                r"\\server\share\pair #1?.sqlite", "rw"),
            "file:////server/share/pair%20%231%3F.sqlite?mode=rw")
        self.assertEqual(
            pairing._windows_sqlite_uri(
                r"\\?\UNC\server\share\pairing store.sqlite",
                "ro"),
            "file:////server/share/pairing%20store.sqlite?mode=ro")
        self.assertEqual(
            pairing._windows_sqlite_uri(
                r"\\?\C:\Program Files\pairing.sqlite",
                "rwc"),
            "file:///C:/Program%20Files/pairing.sqlite?mode=rwc")
        self.assertEqual(
            pairing._windows_sqlite_uri(
                r"C:\Program Files\Pair%1.sqlite", "rw"),
            "file:///C:/Program%20Files/Pair%251.sqlite?mode=rw")
        self.assertEqual(
            pairing._windows_sqlite_uri(
                r"\\?\unc\server\share\pairing.sqlite", "ro"),
            "file:////server/share/pairing.sqlite?mode=ro")
        for unsupported in (
                r"\\?\Volume{12345678-1234-1234-1234-123456789abc}\pairing.sqlite",
                r"\\?\GLOBALROOT\Device\HarddiskVolume1\pairing.sqlite",
                r"\\.\PhysicalDrive0",
                r"\\?\UNC\server",
                r"\\server",
                r"C:relative.sqlite",
                r"C:\folder:stream\pairing.sqlite",
                r"C:\folder\pairing:stream.sqlite",
                r"\\server:bad\share\pairing.sqlite",
                r"\\server\share:bad\pairing.sqlite",
                r"\\server\share\folder:bad\pairing.sqlite",
                r"\\server?\share\pairing.sqlite",
                r"\\server\share?\pairing.sqlite",
                r"1:stream",
                r"7:\folder\pairing.sqlite",
                r"_:stream",
                r"\\?\C:\folder.\pairing.sqlite",
                r"\\?\C:\folder \pairing.sqlite",
                r"\\?\UNC\server\share\pairing.sqlite."):
            with self.subTest(path=unsupported):
                with self.assertRaises(ValueError):
                    pairing._windows_sqlite_uri(unsupported, "ro")

    def test_stored_hashes_must_be_lowercase_hex(self):
        offer, claim, collected = self.full_pair()
        self.assertEqual(self.store.lookup_credential(collected.credential)[0], "active")
        con = sqlite3.connect(self.path)
        try:
            con.execute("UPDATE paired_devices SET credential_hash = upper(credential_hash)")
            con.commit()
        finally:
            con.close()
        self.assertEqual(self.store.lookup_credential(collected.credential),
                         ("unknown", None))
        other = self.store.create_offer()
        con = sqlite3.connect(self.path)
        try:
            con.execute("UPDATE pairing_offers SET code_hash = upper(code_hash)"
                        " WHERE pairing_id = ?", (other.pairing_id,))
            con.commit()
        finally:
            con.close()
        self.assertIsNone(self.store.claim(other.pairing_id, other.code, "Phone"))
        self.assertEqual(self.store.pairing_state(other.pairing_id), "offered")
        for stored in (None, 5, "", "a" * 63, "a" * 65, "g" * 64, "A" * 64,
                       "a" * 63 + SURROGATE, "a" * 63 + "\u0661"):
            self.assertFalse(pairing._hash_matches(stored, "code", other.code))
        good = pairing._hash("code", other.code.reveal())
        self.assertTrue(pairing._hash_matches(good, "code", other.code))

    def test_secret_equality_with_malformed_values_is_false(self):
        good = Secret("A" * 22)
        forged = []
        for value in (SURROGATE * 22, "A" * 21, "\u00e9" * 22, None, 5,
                      "A" * (pairing.MAX_SECRET_CHARS + 1)):
            item = object.__new__(Secret)
            object.__setattr__(item, "_value", value)
            forged.append(item)
        forged.append(object.__new__(Secret))  # value never set
        for item in forged:
            self.assertFalse(good == item)
            self.assertFalse(item == good)
            self.assertFalse(item == item)
            self.assertTrue(good != item)
        self.assertFalse(good == "A" * 22)
        self.assertTrue(good == Secret("A" * 22))

    def test_malformed_code_or_id_with_invalid_label_returns_none(self):
        offer = self.store.create_offer()
        opened = self.forbid_store_access()
        try:
            for label in ("", "bad\nlabel", None, 7, "\u202e", SURROGATE, "x" * 1000):
                for bad in BAD_TOKENS:
                    self.assertIsNone(self.store.claim(offer.pairing_id, bad, label))
                for bad in BAD_IDS:
                    self.assertIsNone(self.store.claim(bad, offer.code, label))
            self.assertEqual(opened, [])
        finally:
            self.allow_store_access()
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "offered")

    def test_invalid_label_error_frame_drops_the_code(self):
        offer = self.store.create_offer()
        code_text = offer.code.reveal()
        opened = self.forbid_store_access()
        try:
            for presented in (offer.code, code_text):
                for label in ("", "bad\nlabel", None, "x" * 1000):
                    exc = _caught(self.store.claim, offer.pairing_id, presented, label)
                    self.assertIs(type(exc), ValueError)
                    self.assertFalse(code_text in str(exc))
                    self.assertIsNone(exc.__cause__)
                    self.assertIsNone(exc.__context__)
                    claim_frames = [f for f in _frames(exc) if f.f_code.co_name == "claim"]
                    self.assertEqual(len(claim_frames), 1)
                    self.assertFalse("code" in claim_frames[0].f_locals,
                                     "presented code kept in a traceback frame")
                    del exc, claim_frames
            self.assertEqual(opened, [])
        finally:
            self.allow_store_access()
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "offered")

    def assert_encode_error_is_clean(self, payload, code_text):
        exc = _caught(encode_payload, payload)
        self.assertIs(type(exc), PayloadError)
        self.assertFalse(code_text in str(exc))
        self.assertIsNone(exc.__cause__)
        self.assertIsNone(exc.__context__)
        frames = list(_frames(exc))
        names = [f.f_code.co_name for f in frames]
        self.assertTrue("encode_payload" in names)
        self.assertFalse("_encode_payload" in names)
        self.assertFalse("_check_fields" in names)
        for frame in frames:
            if frame.f_code.co_name == "encode_payload":
                for name in ("payload", "result", "text", "raw", "body", "checked"):
                    self.assertFalse(name in frame.f_locals,
                                     "payload data kept in a traceback frame")
        del exc, frames

    def test_encode_errors_hold_no_payload_frames(self):
        offer = self.store.create_offer()
        code_text = offer.code.reveal()
        wide = "\U0001F600" * pairing.MAX_LABEL_CHARS
        overflow = PairingPayload(
            "https://bridge.example.test/" + "m" * 400, offer.pairing_id,
            offer.code, int(offer.expires_at),
            tuple((key, wide) for key in pairing.PAYLOAD_LABEL_KEYS))
        self.assert_encode_error_is_clean(overflow, code_text)
        good = payload_for_offer(offer, BASE_URL, {})
        bad_url = PairingPayload("https://0x7f000001", good.pairing_id, good.code,
                                 good.expires_at, ())
        self.assert_encode_error_is_clean(bad_url, code_text)
        self.assert_encode_error_is_clean(object(), code_text)
        self.assert_encode_error_is_clean(None, code_text)
        # A payload just under the limit still encodes.
        fits = PairingPayload(BASE_URL, good.pairing_id, good.code,
                              good.expires_at, (("environment_name", wide),))
        self.assertTrue(decode_payload(encode_payload(fits)) == fits,
                        "near-limit payload did not round-trip")

    # -- open_existing, touch_device, and A1 P3 follow-ups ---------------

    def test_open_existing_never_creates_or_modifies_missing_or_corrupt_store(self):
        for bad in (":memory:", " :memory: ", "", "   ", None, 5):
            with self.assertRaises(ValueError):
                PairingStore.open_existing(bad, clock=self.clock)
        missing_parent = os.path.join(
            self.tempdir.name, "missing-parent", "..", "dotdot-target.sqlite")
        with self.assertRaises(FileNotFoundError):
            PairingStore.open_existing(missing_parent, clock=self.clock)
        with self.assertRaises(FileNotFoundError):
            PairingStore(missing_parent, clock=self.clock)
        self.assertFalse(os.path.exists(
            os.path.join(self.tempdir.name, "dotdot-target.sqlite")))
        missing = os.path.join(self.tempdir.name, "does-not-exist.sqlite")
        store = PairingStore.open_existing(missing, clock=self.clock)
        with self.assertRaises(sqlite3.Error):
            store.lookup_credential("A" * 22)
        self.assertFalse(os.path.exists(missing))
        corrupt = os.path.join(self.tempdir.name, "corrupt.sqlite")
        with open(corrupt, "wb") as handle:
            handle.write(b"not a sqlite database")
        corrupt_store = PairingStore.open_existing(corrupt, clock=self.clock)
        with self.assertRaises(sqlite3.Error):
            corrupt_store.lookup_credential("A" * 22)
        with open(corrupt, "rb") as handle:
            self.assertEqual(handle.read(), b"not a sqlite database")

    def test_touch_device_updates_active_only_and_handles_readonly_store(self):
        _, _, collected = self.full_pair()
        initial = self.store.device(collected.device_id).last_seen_at
        opened = self.forbid_store_access()
        try:
            for bad in BAD_IDS:
                self.assertFalse(self.store.touch_device(bad))
            self.assertEqual(opened, [])
        finally:
            self.allow_store_access()
        self.clock.advance(42)
        existing = PairingStore.open_existing(self.path, clock=self.clock)
        self.assertTrue(existing.touch_device(collected.device_id))
        updated = existing.device(collected.device_id).last_seen_at
        self.assertEqual(updated, initial + 42)
        # Revoked and unknown devices are not updated.
        self.store.revoke_device(collected.device_id)
        self.clock.advance(10)
        self.assertFalse(existing.touch_device(collected.device_id))
        self.assertEqual(existing.device(collected.device_id).last_seen_at, updated)
        self.assertFalse(existing.touch_device("0" * 32))
        # Deterministic write failure under a held write lock (works even as root):
        # lookup_credential still succeeds while touch_device fails within the bounded timeout.
        _, _, active = self.full_pair()
        locker = sqlite3.connect(self.path, isolation_level=None)
        locker.execute("BEGIN IMMEDIATE")
        try:
            ro_store = PairingStore.open_existing(self.path, clock=self.clock)
            status, record = ro_store.lookup_credential(active.credential)
            self.assertEqual(status, "active")
            self.assertEqual(record.device_id, active.device_id)
            started = time.monotonic()
            with self.assertRaises(sqlite3.Error):
                ro_store.touch_device(active.device_id, timeout=0.1)
            self.assertLess(time.monotonic() - started, 3.0)
        finally:
            locker.execute("ROLLBACK")
            locker.close()
        if hasattr(os, "geteuid") and os.geteuid() != 0:
            os.chmod(self.path, 0o444)
            self.addCleanup(os.chmod, self.path, 0o600)
            ro_store = PairingStore.open_existing(self.path, clock=self.clock)
            status, record = ro_store.lookup_credential(active.credential)
            self.assertEqual(status, "active")
            with self.assertRaises(sqlite3.Error):
                ro_store.touch_device(active.device_id, timeout=0.1)

    def test_token_helper_rejects_forged_secret_instances(self):
        for value in (SURROGATE * 22, "A" * 21, "\u00e9" * 22, None, 5,
                      "A" * (pairing.MAX_SECRET_CHARS + 1)):
            forged = object.__new__(Secret)
            object.__setattr__(forged, "_value", value)
            self.assertIsNone(pairing._token(forged))
        empty = object.__new__(Secret)
        self.assertIsNone(pairing._token(empty))
        self.assertEqual(pairing._token(Secret("A" * 22)), "A" * 22)

    def test_payload_for_offer_errors_hold_no_offer_frames(self):
        offer = self.store.create_offer()
        code_text = offer.code.reveal()
        for args in ((offer, "https://0x7f000001", {}),
                     (offer, BASE_URL, []),
                     (object(), BASE_URL, {}),
                     (None, BASE_URL, {})):
            exc = _caught(payload_for_offer, *args)
            self.assertIs(type(exc), PayloadError)
            self.assertFalse(code_text in str(exc))
            self.assertIsNone(exc.__cause__)
            self.assertIsNone(exc.__context__)
            frames = list(_frames(exc))
            names = [f.f_code.co_name for f in frames]
            self.assertTrue("payload_for_offer" in names)
            self.assertFalse("_payload_for_offer" in names)
            self.assertFalse("_check_fields" in names)
            for frame in frames:
                if frame.f_code.co_name == "payload_for_offer":
                    for name in ("offer", "base_url", "labels", "result"):
                        self.assertFalse(name in frame.f_locals,
                                         "offer data kept in a traceback frame")
            del exc, frames

    # -- boundary with the running bridge --------------------------------

    def test_bridge_exposes_only_claim_and_collect_and_no_host_actions(self):
        with open(os.path.join(HERE, "bridge.py"), encoding="utf-8") as handle:
            source = handle.read()
        self.assertFalse("mc-pair" in source)
        self.assertFalse("PairingStore(" in source)
        for name in ("create_offer", "approve(", "reject(",
                     "/api/pairing/offer", "/api/pairing/approve",
                     "/api/pairing/reject"):
            self.assertFalse(name in source)


if __name__ == "__main__":
    unittest.main(verbosity=2)
