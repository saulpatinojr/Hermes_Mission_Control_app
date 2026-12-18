#!/usr/bin/env python3
"""Fixture tests for the bridge pairing claim and collect routes (A3).

Standard library only. Spawns the real bridge.py against a throwaway
kanban.db, a stub `hermes` CLI, and a pairing store seeded host-side
strictly through pairing.PairingStore APIs. Secrets are generated in
memory and never printed; assertions avoid echoing codes, claim secrets,
or credentials.
"""

import http.client
import json
import os
import shutil
import socket
import sqlite3
import sys
import tempfile
import threading
import time
import unittest
from email.message import Message
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import bridge as bridge_mod
import device_auth_probe as dev_support
import pairing

LEGACY_TOKEN = dev_support.LEGACY_TOKEN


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
    for t in threads:
        t.start()
    for t in threads:
        t.join(30)
    finished = not any(t.is_alive() for t in threads)
    return results, errors, finished


class PairingRoutesProbe(unittest.TestCase):
    def setUp(self):
        self.tempdir = tempfile.TemporaryDirectory(prefix="pairing-routes-fixture-")
        self.addCleanup(self.tempdir.cleanup)
        self.pairing_db = os.path.join(self.tempdir.name, "pairing.sqlite")
        self.store = pairing.PairingStore(self.pairing_db)
        self.secrets_to_guard = []
        self.bridge = dev_support._FixtureBridge(
            self.tempdir.name,
            pairing_db=self.pairing_db,
            extra_env={
                "BRIDGE_PAIRING_RATE_PER_SOURCE": "500",
                "BRIDGE_PAIRING_RATE_GLOBAL": "1000",
            },
        )
        self.bridge.start()
        self.addCleanup(self._stop_and_check_logs, self.bridge)

    def _guard(self, *values):
        for v in values:
            text = v.reveal() if isinstance(v, pairing.Secret) else v
            if isinstance(text, str) and text:
                self.secrets_to_guard.append(text)
                for purpose in ("code", "claim", "credential"):
                    self.secrets_to_guard.append(
                        pairing._hash(purpose, text))

    def _stop_and_check_logs(self, br):
        br.stop()
        for secret in self.secrets_to_guard:
            self.assertFalse(
                secret in br.output,
                "pairing secret leaked into bridge stdout/stderr")
        self.assertFalse("got_len=" in br.output,
                         "unexpected got_len in pairing probe bridge logs")

    def _post_raw(self, br, path, raw_bytes, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", br.port, timeout=5)
        try:
            conn.putrequest("POST", path)
            for key, value in (headers or ()):
                conn.putheader(key, value)
            conn.endheaders(raw_bytes)
            resp = conn.getresponse()
            data = resp.read()
            return resp.status, dict(resp.getheaders()), data
        finally:
            conn.close()

    def _post_wire(self, br, path, raw_bytes, headers):
        sock = socket.create_connection(("127.0.0.1", br.port), timeout=5)
        try:
            lines = [
                f"POST {path} HTTP/1.1",
                "Host: fixture",
                "Connection: close",
            ]
            lines.extend(f"{key}: {value}" for key, value in headers)
            sock.sendall(("\r\n".join(lines) + "\r\n\r\n").encode("ascii")
                         + raw_bytes)
            response = bytearray()
            while b"\r\n\r\n" not in response:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                response.extend(chunk)
            head, body = bytes(response).split(b"\r\n\r\n", 1)
            parsed_headers = {}
            for line in head.split(b"\r\n")[1:]:
                key, value = line.split(b":", 1)
                parsed_headers[key.decode("ascii").lower()] = value.decode(
                    "ascii").strip()
            length = int(parsed_headers.get("content-length", "0"))
            while len(body) < length:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                body += chunk
            status = int(head.split(b" ", 2)[1])
            return status, parsed_headers, body
        finally:
            sock.close()

    def _json_of(self, data):
        return json.loads(data.decode("utf-8"))

    def _row(self, table, col, val):
        con = sqlite3.connect(self.pairing_db)
        con.row_factory = sqlite3.Row
        try:
            row = con.execute(
                f"SELECT * FROM {table} WHERE {col} = ?", (val,)).fetchone()
            return dict(row) if row is not None else None
        finally:
            con.close()

    def _count(self, table):
        con = sqlite3.connect(self.pairing_db)
        try:
            return con.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]
        finally:
            con.close()

    # -- happy paths + A2 end-to-end -------------------------------------

    def test_happy_claim_approve_collect_read_and_controls_devices(self):
        for grant_controls, expected_scope in ((False, "read"), (True, "controls")):
            with self.subTest(scope=expected_scope):
                offer = self.store.create_offer(
                    requested_scope="controls" if grant_controls else "read")
                self._guard(offer.code)

                # 1. Claim over HTTP (unauthenticated).
                st, hdrs, data = self.bridge.request(
                    "POST", "/api/pairing/claim",
                    body={
                        "pairing_id": offer.pairing_id,
                        "code": offer.code.reveal(),
                        "device_label": f"Phone {expected_scope}",
                    })
                self.assertEqual(st, 200)
                self.assertEqual(hdrs.get("Cache-Control"), "no-store")
                body = self._json_of(data)
                self.assertTrue(body.get("ok") is True)
                self.assertEqual(body.get("pairing_id"), offer.pairing_id)
                self.assertEqual(body.get("state"), "claimed")
                self.assertTrue("claim_secret" in body)
                self.assertFalse("credential" in body)
                self.assertFalse("scope" in body)
                claim_secret = body["claim_secret"]
                self._guard(claim_secret)
                self.assertEqual(
                    self.store.pairing_state(offer.pairing_id), "claimed")

                # 2. Host-side approval in fixture store.
                self.assertTrue(self.store.approve(
                    offer.pairing_id, grant_controls=grant_controls))

                # 3. Collect over HTTP (bound to claim_secret).
                st, hdrs, data = self.bridge.request(
                    "POST", "/api/pairing/collect",
                    body={
                        "pairing_id": offer.pairing_id,
                        "claim_secret": claim_secret,
                    })
                self.assertEqual(st, 200)
                self.assertEqual(hdrs.get("Cache-Control"), "no-store")
                col = self._json_of(data)
                self.assertTrue(col.get("ok") is True)
                self.assertEqual(col.get("scope"), expected_scope)
                self.assertEqual(col.get("label"), f"Phone {expected_scope}")
                device_id = col["device_id"]
                credential = col["credential"]
                self._guard(credential)
                self.assertEqual(
                    self.store.pairing_state(offer.pairing_id), "collected")
                self.assertEqual(self.store.device_status(device_id), "active")

                # 4. Resulting credential works under A2 header auth with its scope.
                dev_hdr = [("X-Device-Credential", credential)]
                st, _, _ = self.bridge.request("GET", "/api/board", headers=dev_hdr)
                self.assertEqual(st, 200)
                dispatches_before = self.bridge.dispatch_calls()
                st, _, disp_data = self.bridge.request(
                    "POST", "/api/dispatch", headers=dev_hdr, body={})
                if grant_controls:
                    self.assertEqual(st, 200)
                    self.assertTrue(self._json_of(disp_data).get("ok") is True)
                    self.assertEqual(
                        self.bridge.dispatch_calls(), dispatches_before + 1)
                else:
                    self.assertEqual(st, 403)
                    self.assertEqual(
                        self.bridge.dispatch_calls(), dispatches_before)

                # 5. Plaintext secrets never appear in the SQLite file.
                with open(self.pairing_db, "rb") as handle:
                    raw_db = handle.read()
                for secret in (offer.code.reveal(), claim_secret, credential):
                    self.assertFalse(
                        secret.encode("utf-8") in raw_db,
                        "plaintext secret persisted in pairing DB")

    # -- replay, racing, expiry, rejection, wrong secrets ----------------

    def test_replay_claim_and_second_collect_fail_generically(self):
        offer = self.store.create_offer()
        self._guard(offer.code)
        st, _, data = self.bridge.request(
            "POST", "/api/pairing/claim",
            body={"pairing_id": offer.pairing_id,
                  "code": offer.code.reveal(),
                  "device_label": "First"})
        self.assertEqual(st, 200)
        claim_secret = self._json_of(data)["claim_secret"]
        self._guard(claim_secret)
        first_hash = self._row("pairing_offers", "pairing_id", offer.pairing_id)["claim_secret_hash"]

        # Replay claim fails with generic 401 and does not alter claim_secret_hash.
        st, hdrs, data = self.bridge.request(
            "POST", "/api/pairing/claim",
            body={"pairing_id": offer.pairing_id,
                  "code": offer.code.reveal(),
                  "device_label": "Second"})
        self.assertEqual(st, 401)
        self.assertEqual(hdrs.get("Cache-Control"), "no-store")
        self.assertEqual(self._json_of(data), {"ok": False, "error": "pairing claim refused"})
        self.assertEqual(
            self._row("pairing_offers", "pairing_id", offer.pairing_id)["claim_secret_hash"],
            first_hash)

        # Unapproved collect fails generically and creates no device.
        devices_before = self._count("paired_devices")
        st, _, data = self.bridge.request(
            "POST", "/api/pairing/collect",
            body={"pairing_id": offer.pairing_id, "claim_secret": claim_secret})
        self.assertEqual(st, 401)
        self.assertEqual(self._json_of(data), {"ok": False, "error": "pairing collect refused"})
        self.assertEqual(self._count("paired_devices"), devices_before)
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "claimed")

        # Approve, then try wrong claim_secret (must not burn the approved pairing).
        self.assertTrue(self.store.approve(offer.pairing_id))
        st, _, data = self.bridge.request(
            "POST", "/api/pairing/collect",
            body={"pairing_id": offer.pairing_id, "claim_secret": "A" * 43})
        self.assertEqual(st, 401)
        self.assertEqual(self._json_of(data), {"ok": False, "error": "pairing collect refused"})
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "approved")

        # Real collect succeeds once.
        st, _, data = self.bridge.request(
            "POST", "/api/pairing/collect",
            body={"pairing_id": offer.pairing_id, "claim_secret": claim_secret})
        self.assertEqual(st, 200)
        self._guard(self._json_of(data)["credential"])
        self.assertEqual(self._count("paired_devices"), devices_before + 1)

    def test_racing_collect_has_one_winner_and_one_minted_device(self):
        offer = self.store.create_offer()
        self._guard(offer.code)
        st, _, data = self.bridge.request(
            "POST", "/api/pairing/claim",
            body={"pairing_id": offer.pairing_id,
                  "code": offer.code.reveal(),
                  "device_label": "Racing collect"})
        self.assertEqual(st, 200)
        claim_secret = self._json_of(data)["claim_secret"]
        self._guard(claim_secret)
        self.assertTrue(self.store.approve(offer.pairing_id))
        before = self._count("paired_devices")

        def attempt(_):
            st, _, data = self.bridge.request(
                "POST", "/api/pairing/collect",
                body={"pairing_id": offer.pairing_id,
                      "claim_secret": claim_secret})
            body = self._json_of(data)
            return st, body

        results, errors, finished = _race(attempt, count=8)
        self.assertTrue(finished, "racing collect threads did not finish")
        self.assertEqual(errors, [])
        winners = [body for status, body in results if status == 200]
        losers = [(status, body) for status, body in results if status != 200]
        self.assertEqual(len(winners), 1)
        self.assertEqual(len(losers), 7)
        for status, body in losers:
            self.assertEqual(status, 401)
            self.assertEqual(body, {
                "ok": False, "error": "pairing collect refused"})
        self._guard(winners[0]["credential"])
        self.assertEqual(self._count("paired_devices"), before + 1)
        self.assertEqual(
            self.store.pairing_state(offer.pairing_id), "collected")

    def test_racing_claims_have_exactly_one_winner(self):
        offer = self.store.create_offer()
        self._guard(offer.code)

        def attempt(i):
            st, _, data = self.bridge.request(
                "POST", "/api/pairing/claim",
                body={"pairing_id": offer.pairing_id,
                      "code": offer.code.reveal(),
                      "device_label": f"Racer {i}"})
            return st, self._json_of(data)

        results, errors, finished = _race(attempt, count=8)
        self.assertTrue(finished, "a racing claim thread did not finish")
        self.assertEqual(errors, [])
        winners = [(i, res[1]) for i, res in enumerate(results) if res[0] == 200]
        losers = [res for res in results if res[0] != 200]
        self.assertEqual(len(winners), 1)
        self.assertEqual(len(losers), 7)
        for st, body in losers:
            self.assertEqual(st, 401)
            self.assertEqual(body, {"ok": False, "error": "pairing claim refused"})
        winner_idx, winner_body = winners[0]
        self._guard(winner_body["claim_secret"])
        row = self._row("pairing_offers", "pairing_id", offer.pairing_id)
        self.assertEqual(row["state"], "claimed")
        self.assertEqual(row["device_label"], f"Racer {winner_idx}")

    def test_expired_rejected_and_wrong_code_or_id_give_identical_generic_refusal(self):
        # 1. Wrong code / unknown id on live offer -> generic 401, does not burn offer.
        live = self.store.create_offer()
        self._guard(live.code)
        for body in (
            {"pairing_id": live.pairing_id, "code": "B" * 22, "device_label": "Phone"},
            {"pairing_id": "0" * 32, "code": live.code.reveal(), "device_label": "Phone"},
            {"pairing_id": "not-hex", "code": live.code.reveal(), "device_label": "Phone"},
            # Valid legacy header must not bypass pairing checks.
        ):
            st, _, data = self.bridge.request(
                "POST", "/api/pairing/claim",
                headers=[("X-Bridge-Token", LEGACY_TOKEN)],
                body=body)
            self.assertEqual(st, 401)
            self.assertEqual(self._json_of(data), {"ok": False, "error": "pairing claim refused"})
        self.assertEqual(self.store.pairing_state(live.pairing_id), "offered")

        # 2. Expired offer at claim -> generic 401 and transitions to expired.
        exp_claim = self.store.create_offer()
        self._guard(exp_claim.code)
        con = sqlite3.connect(self.pairing_db)
        try:
            con.execute(
                "UPDATE pairing_offers SET expires_at = ? WHERE pairing_id = ?",
                (time.time() - 5, exp_claim.pairing_id))
            con.commit()
        finally:
            con.close()
        st, _, data = self.bridge.request(
            "POST", "/api/pairing/claim",
            body={"pairing_id": exp_claim.pairing_id,
                  "code": exp_claim.code.reveal(),
                  "device_label": "Phone"})
        self.assertEqual(st, 401)
        self.assertEqual(self._json_of(data), {"ok": False, "error": "pairing claim refused"})
        self.assertEqual(self.store.pairing_state(exp_claim.pairing_id), "expired")

        # 3. Rejected offer at claim and rejected claimed offer at collect.
        rej_offer = self.store.create_offer()
        self._guard(rej_offer.code)
        self.assertTrue(self.store.reject(rej_offer.pairing_id))
        st, _, data = self.bridge.request(
            "POST", "/api/pairing/claim",
            body={"pairing_id": rej_offer.pairing_id,
                  "code": rej_offer.code.reveal(),
                  "device_label": "Phone"})
        self.assertEqual(st, 401)
        self.assertEqual(self._json_of(data), {"ok": False, "error": "pairing claim refused"})

        rej_claimed = self.store.create_offer()
        self._guard(rej_claimed.code)
        cl = self.store.claim(rej_claimed.pairing_id, rej_claimed.code, "Phone")
        self._guard(cl.claim_secret)
        self.assertTrue(self.store.reject(rej_claimed.pairing_id))
        devices_before = self._count("paired_devices")
        st, _, data = self.bridge.request(
            "POST", "/api/pairing/collect",
            body={"pairing_id": rej_claimed.pairing_id,
                  "claim_secret": cl.claim_secret.reveal()})
        self.assertEqual(st, 401)
        self.assertEqual(self._json_of(data), {"ok": False, "error": "pairing collect refused"})
        self.assertEqual(self._count("paired_devices"), devices_before)

        # 4. Expired approved offer at collect -> generic 401, transitions to expired, no device.
        exp_col = self.store.create_offer()
        self._guard(exp_col.code)
        cl2 = self.store.claim(exp_col.pairing_id, exp_col.code, "Phone")
        self._guard(cl2.claim_secret)
        self.assertTrue(self.store.approve(exp_col.pairing_id))
        con = sqlite3.connect(self.pairing_db)
        try:
            con.execute(
                "UPDATE pairing_offers SET expires_at = ? WHERE pairing_id = ?",
                (time.time() - 5, exp_col.pairing_id))
            con.commit()
        finally:
            con.close()
        st, _, data = self.bridge.request(
            "POST", "/api/pairing/collect",
            body={"pairing_id": exp_col.pairing_id,
                  "claim_secret": cl2.claim_secret.reveal()})
        self.assertEqual(st, 401)
        self.assertEqual(self._json_of(data), {"ok": False, "error": "pairing collect refused"})
        self.assertEqual(self.store.pairing_state(exp_col.pairing_id), "expired")
        self.assertEqual(self._count("paired_devices"), devices_before)

    # -- strict body, content-type, query refusal, unknown routes/methods -

    def test_malformed_oversized_unknown_fields_and_query_secrets_refused(self):
        offer = self.store.create_offer()
        self._guard(offer.code)
        good_claim = {
            "pairing_id": offer.pairing_id,
            "code": offer.code.reveal(),
            "device_label": "Phone",
        }
        # Query-form secrets refused on both routes.
        for path in (
            f"/api/pairing/claim?code={offer.code.reveal()}",
            f"/api/pairing/claim?token={LEGACY_TOKEN}",
            "/api/pairing/claim?",
            f"/api/pairing/collect?claim_secret={'A' * 43}",
            "/api/pairing/collect?x=1",
        ):
            st, hdrs, _ = self.bridge.request("POST", path, body=good_claim)
            self.assertEqual(st, 400)
            self.assertEqual(hdrs.get("Cache-Control"), "no-store")

        # Bad JSON bodies on claim.
        bad_claim_bodies = (
            ({}, 400),
            ({"pairing_id": offer.pairing_id, "code": offer.code.reveal()}, 400),
            (dict(good_claim, extra="nope"), 400),
            (dict(good_claim, scope="controls"), 400),
            (dict(good_claim, device_label=""), 401),
            (dict(good_claim, device_label="bad\nlabel"), 401),
            (dict(good_claim, device_label="x" * 65), 401),
            (dict(good_claim, device_label=123), 400),
            (dict(good_claim, code=123), 400),
            (dict(good_claim, pairing_id=None), 400),
        )
        for body, expected in bad_claim_bodies:
            st, _, _ = self.bridge.request("POST", "/api/pairing/claim", body=body)
            self.assertEqual(st, expected)

        # Bad JSON bodies on collect.
        for body in (
            {},
            {"pairing_id": offer.pairing_id},
            {"pairing_id": offer.pairing_id, "claim_secret": "A" * 43, "extra": "x"},
            {"pairing_id": offer.pairing_id, "claim_secret": 123},
        ):
            st, _, _ = self.bridge.request("POST", "/api/pairing/collect", body=body)
            self.assertEqual(st, 400)

        # Oversized (> 2048 bytes), malformed JSON, duplicate key, non-object, wrong content-type.
        oversized = json.dumps(dict(good_claim, device_label="x" * 2100)).encode("utf-8")
        self.assertGreater(len(oversized), bridge_mod.MAX_PAIRING_BODY_BYTES)
        raw_cases = (
            (oversized, [("Content-Type", "application/json"),
                         ("Content-Length", str(len(oversized)))]),
            (b"{not-json", [("Content-Type", "application/json"),
                            ("Content-Length", "9")]),
            (b'["list"]', [("Content-Type", "application/json"),
                           ("Content-Length", "8")]),
            (b'{"pairing_id":"a","pairing_id":"b","code":"c","device_label":"d"}',
             [("Content-Type", "application/json"), ("Content-Length", "65")]),
            (json.dumps(good_claim).encode("utf-8"),
             [("Content-Type", "text/plain"),
              ("Content-Length", str(len(json.dumps(good_claim))))]),
        )
        for raw, hdrs in raw_cases:
            st, _, _ = self._post_raw(self.bridge, "/api/pairing/claim", raw, hdrs)
            self.assertEqual(st, 400)

        # Offer must still be untouched and offered.
        self.assertEqual(self.store.pairing_state(offer.pairing_id), "offered")

        # Non-POST methods and host-side pairing paths fail closed per A2.
        dev = dev_support._seed_device(self.store, "Existing phone", grant_controls=True)
        self._guard(dev.credential)
        dev_hdr = [("X-Device-Credential", dev.credential.reveal())]
        leg_hdr = [("X-Bridge-Token", LEGACY_TOKEN)]
        for method, path in (
            ("GET", "/api/pairing/claim"),
            ("PUT", "/api/pairing/claim"),
            ("DELETE", "/api/pairing/claim"),
            ("GET", "/api/pairing/collect"),
            ("POST", "/api/pairing/offer"),
            ("POST", "/api/pairing/approve"),
            ("POST", "/api/pairing/reject"),
        ):
            st, _, _ = self.bridge.request(method, path, headers=dev_hdr)
            self.assertEqual(st, 403)
            st, _, _ = self.bridge.request(method, path, headers=leg_hdr)
            self.assertEqual(st, 404)
        st, _, _ = self.bridge.request("PATCH", "/api/pairing/claim", headers=dev_hdr)
        self.assertEqual(st, 501)

    def test_pairing_url_must_be_exact_origin_form(self):
        claim_offer = self.store.create_offer()
        self._guard(claim_offer.code)
        claim_body = json.dumps({
            "pairing_id": claim_offer.pairing_id,
            "code": claim_offer.code.reveal(),
            "device_label": "Exact path",
        }).encode("utf-8")
        collect_offer = self.store.create_offer()
        collect = self.store.claim(
            collect_offer.pairing_id, collect_offer.code, "Collect target")
        self._guard(collect_offer.code, collect.claim_secret)
        self.assertTrue(self.store.approve(collect_offer.pairing_id))
        collect_body = json.dumps({
            "pairing_id": collect_offer.pairing_id,
            "claim_secret": collect.claim_secret.reveal(),
        }).encode("utf-8")
        cases = (
            ("/api/pairing/claim?x=1", claim_body),
            ("/api/pairing/claim?code=ignored", claim_body),
            ("/api/pairing/claim;v=1", claim_body),
            ("/api/pairing/claim#fragment", claim_body),
            ("http://fixture.invalid/api/pairing/claim",
             claim_body),
            ("//api/pairing/claim", claim_body),
            ("///api/pairing/claim", claim_body),
            ("/api/pairing/collect?x=1", collect_body),
            ("/api/pairing/collect;v=1", collect_body),
            ("/api/pairing/collect#fragment", collect_body),
            ("http://fixture.invalid/api/pairing/collect",
             collect_body),
            ("//api/pairing/collect", collect_body),
            ("///api/pairing/collect", collect_body),
        )
        for path, body in cases:
            with self.subTest(path=path):
                status, headers, _ = self._post_wire(
                    self.bridge, path, body,
                    [("Content-Type", "application/json"),
                     ("Content-Length", str(len(body)))])
                self.assertEqual(status, 400)
                self.assertEqual(headers.get("cache-control"), "no-store")
        self.assertEqual(
            self.store.pairing_state(claim_offer.pairing_id), "offered")
        self.assertEqual(
            self.store.pairing_state(collect_offer.pairing_id), "approved")

    def test_pairing_body_framing_requires_single_strict_headers(self):
        offer = self.store.create_offer()
        self._guard(offer.code)
        raw = json.dumps({
            "pairing_id": offer.pairing_id,
            "code": offer.code.reveal(),
            "device_label": "Framing",
        }).encode("utf-8")
        good = [("Content-Type", "application/json"),
                ("Content-Length", str(len(raw)))]
        bad_headers = (
            good + [("Content-Length", str(len(raw)))],
            [("Content-Type", "application/json"),
             ("Content-Type", "application/json"),
             ("Content-Length", str(len(raw)))],
            [("Content-Type", "application/json"),
             ("Content-Length", "+" + str(len(raw)))],
            [("Content-Type", "application/json"),
             ("Content-Length", str(len(raw)) + ".0")],
            [("Content-Type", "application/json"),
             ("Content-Length", "9" * 5000)],
            [("Content-Type", "application/json"),
             ("Content-Length", "0")],
            [("Content-Type", "application/json"),
             ("Content-Length", str(len(raw))),
             ("Transfer-Encoding", "identity")],
        )
        for index, headers in enumerate(bad_headers):
            status, _, _ = self._post_raw(
                self.bridge, "/api/pairing/claim", raw, headers)
            with self.subTest(framing_case=index):
                self.assertEqual(status, 400)
        self.assertEqual(
            self.store.pairing_state(offer.pairing_id), "offered")

        collect_offer = self.store.create_offer()
        collect = self.store.claim(
            collect_offer.pairing_id, collect_offer.code, "Collect framing")
        self._guard(collect_offer.code, collect.claim_secret)
        self.assertTrue(self.store.approve(collect_offer.pairing_id))
        collect_raw = json.dumps({
            "pairing_id": collect_offer.pairing_id,
            "claim_secret": collect.claim_secret.reveal(),
        }).encode("utf-8")
        collect_bad_headers = (
            [("Content-Type", "application/json"),
             ("Content-Length", str(len(collect_raw))),
             ("Content-Length", str(len(collect_raw)))],
            [("Content-Type", "application/json"),
             ("Content-Type", "application/json"),
             ("Content-Length", str(len(collect_raw)))],
            [("Content-Type", "application/json"),
             ("Content-Length", "+" + str(len(collect_raw)))],
            [("Content-Type", "application/json"),
             ("Content-Length", "9" * 5000)],
        )
        for index, headers in enumerate(collect_bad_headers):
            status, response_headers, _ = self._post_raw(
                self.bridge, "/api/pairing/collect", collect_raw, headers)
            with self.subTest(collect_framing_case=index):
                self.assertEqual(status, 400)
                self.assertEqual(response_headers.get("Cache-Control"), "no-store")
        self.assertEqual(
            self.store.pairing_state(collect_offer.pairing_id), "approved")

        # An incomplete request must time out and close its connection.
        sock = socket.create_connection(
            ("127.0.0.1", self.bridge.port), timeout=4)
        try:
            head = (
                "POST /api/pairing/claim HTTP/1.1\r\n"
                "Host: fixture\r\n"
                "Content-Type: application/json\r\n"
                f"Content-Length: {len(raw)}\r\n"
                "Connection: keep-alive\r\n\r\n"
            ).encode("ascii")
            sock.sendall(head + raw[:8])
            response = b""
            while b"\r\n\r\n" not in response:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                response += chunk
            head, body = response.split(b"\r\n\r\n", 1)
            self.assertIn(b"400", head.split(b"\r\n", 1)[0])
            content_length = next(
                int(line.split(b":", 1)[1].strip())
                for line in head.split(b"\r\n")
                if line.lower().startswith(b"content-length:"))
            while len(body) < content_length:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                body += chunk
            self.assertEqual(len(body), content_length)
            self.assertEqual(sock.recv(1), b"")
        finally:
            sock.close()
        self.assertEqual(
            self.store.pairing_state(offer.pairing_id), "offered")

    def test_slow_drip_body_cannot_extend_total_deadline(self):
        class FakeConnection:
            def __init__(self):
                self.timeouts = []

            def gettimeout(self):
                return 7.0

            def settimeout(self, value):
                self.timeouts.append(value)

        class DrippingReader:
            def __init__(self, clock):
                self.clock = clock
                self.reads = 0

            def read1(self, size):
                self.reads += 1
                # Model a successful slow-drip read that makes progress,
                # but takes longer than the remaining total deadline.
                self.clock[0] += 1.1
                return b"x"

        clock = [0.0]
        headers = Message()
        headers["Content-Type"] = "application/json"
        headers["Content-Length"] = "5"
        connection = FakeConnection()
        reader = DrippingReader(clock)
        handler = type("FakeHandler", (), {})()
        handler.headers = headers
        handler.connection = connection
        handler.rfile = reader
        handler.close_connection = False

        with mock.patch.object(bridge_mod.time, "monotonic",
                               side_effect=lambda: clock[0]):
            result = bridge_mod.H._read_pairing_json(handler)
        self.assertIsNone(result)
        self.assertTrue(handler.close_connection)
        self.assertEqual(reader.reads, 2)
        self.assertEqual(connection.timeouts[0], 2.0)
        self.assertAlmostEqual(connection.timeouts[1], 0.9)

    def test_accepts_parameterized_type_and_bounded_ows_lengths(self):
        # Parameterized JSON media types, zero-padded lengths, and trailing
        # HTTP OWS remain valid. Each request gets its own one-time offer.
        accept_cases = (
            ("application/json; charset=utf-8", lambda n: str(n)),
            ("application/json", lambda n: "000" + str(n)),
            ("application/json", lambda n: str(n) + " \t"),
        )
        for media_type, length_value in accept_cases:
            accepted_offer = self.store.create_offer()
            self._guard(accepted_offer.code)
            accepted_body = json.dumps({
                "pairing_id": accepted_offer.pairing_id,
                "code": accepted_offer.code.reveal(),
                "device_label": "Accepted framing",
            }).encode("utf-8")
            status, _, response = self._post_raw(
                self.bridge, "/api/pairing/claim", accepted_body,
                [("Content-Type", media_type),
                 ("Content-Length", length_value(len(accepted_body)))])
            self.assertEqual(status, 200)
            self._guard(self._json_of(response)["claim_secret"])
            self.assertEqual(
                self.store.pairing_state(accepted_offer.pairing_id), "claimed")

    def test_typed_corrupt_store_rows_fail_closed_without_consuming_pairing(self):
        # Corrupt expiry types fail claims generically instead of TypeError.
        for bad_expiry in ("not numeric", sqlite3.Binary(b"bad")):
            offer = self.store.create_offer()
            self._guard(offer.code)
            con = sqlite3.connect(self.pairing_db)
            try:
                con.execute(
                    "UPDATE pairing_offers SET expires_at = ? WHERE pairing_id = ?",
                    (bad_expiry, offer.pairing_id))
                con.commit()
            finally:
                con.close()
            status, _, data = self.bridge.request(
                "POST", "/api/pairing/claim",
                body={"pairing_id": offer.pairing_id,
                      "code": offer.code.reveal(),
                      "device_label": "Typed corruption"})
            self.assertEqual(status, 401)
            self.assertEqual(self._json_of(data), {
                "ok": False, "error": "pairing claim refused"})
            self.assertEqual(
                self.store.pairing_state(offer.pairing_id), "offered")

        # Corrupt typed values and a non-canonical label must be rejected
        # before the collect transition or paired_devices insert.
        for column, value in (
            ("expires_at", "not numeric"),
            ("expires_at", sqlite3.Binary(b"bad")),
            ("device_label", sqlite3.Binary(b"bad label")),
            ("device_label", "  Stored label  "),
            ("claim_secret_hash", sqlite3.Binary(b"bad hash")),
            ("approved_scope", sqlite3.Binary(b"bad scope")),
        ):
            offer = self.store.create_offer()
            self._guard(offer.code)
            claimed = self.store.claim(
                offer.pairing_id, offer.code, "Stored label")
            self._guard(claimed.claim_secret)
            self.assertTrue(self.store.approve(offer.pairing_id))
            con = sqlite3.connect(self.pairing_db)
            try:
                if column == "approved_scope":
                    con.execute("PRAGMA ignore_check_constraints=ON")
                con.execute(
                    f"UPDATE pairing_offers SET {column} = ? WHERE pairing_id = ?",
                    (value, offer.pairing_id))
                con.commit()
            finally:
                con.close()
            before = self._count("paired_devices")
            status, _, data = self.bridge.request(
                "POST", "/api/pairing/collect",
                body={"pairing_id": offer.pairing_id,
                      "claim_secret": claimed.claim_secret.reveal()})
            self.assertEqual(status, 401)
            self.assertEqual(self._json_of(data), {
                "ok": False, "error": "pairing collect refused"})
            self.assertEqual(self._count("paired_devices"), before)
            self.assertEqual(
                self.store.pairing_state(offer.pairing_id), "approved")

    # -- availability: unset / absent / corrupt / dir / standalone -------

    def test_store_unavailable_and_standalone_fail_closed_without_creating_store(self):
        self._guard("synthetic-code", "synthetic-secret")
        sample_claim = {"pairing_id": "0" * 32, "code": "A" * 22, "device_label": "Phone"}
        sample_collect = {"pairing_id": "0" * 32, "claim_secret": "A" * 43}
        invalid_baseline = []

        def assert_closed(br):
            for path, body, expected_err in (
                ("/api/pairing/claim", sample_claim, "pairing claim refused"),
                ("/api/pairing/collect", sample_collect, "pairing collect refused"),
            ):
                st, headers, data = br.request("POST", path, body=body)
                self.assertEqual(st, 401)
                self.assertEqual(headers.get("Cache-Control"), "no-store")
                self.assertEqual(self._json_of(data), {"ok": False, "error": expected_err})

            invalid_cases = (
                ("/api/pairing/claim",
                 {"pairing_id": "0" * 32, "code": "synthetic-code",
                  "device_label": "fixture", "extra": "unknown"}),
                ("/api/pairing/claim",
                 {"pairing_id": "0" * 32, "code": "synthetic-code"}),
                ("/api/pairing/claim",
                 {"pairing_id": "0" * 32, "code": 7,
                  "device_label": "fixture"}),
                ("/api/pairing/collect",
                 {"pairing_id": "0" * 32, "claim_secret": "synthetic-secret",
                  "extra": "unknown"}),
                ("/api/pairing/collect",
                 {"pairing_id": "0" * 32}),
                ("/api/pairing/collect",
                 {"pairing_id": "0" * 32, "claim_secret": 7}),
            )
            signatures = []
            for path, body in invalid_cases:
                status, headers, data = br.request("POST", path, body=body)
                self.assertEqual(headers.get("Cache-Control"), "no-store")
                signatures.append(
                    (status, data, headers.get("Cache-Control")))
            for path, raw, headers in (
                ("/api/pairing/claim", b"{broken", [
                    ("Content-Type", "application/json"),
                    ("Content-Length", "7")]),
                ("/api/pairing/collect", b'{"x":1,"x":2}', [
                    ("Content-Type", "application/json"),
                    ("Content-Length", "13")]),
                ("/api/pairing/claim", b"{}", [
                    ("Content-Type", "application/json"),
                    ("Content-Length", "2"),
                    ("Content-Length", "2")]),
            ):
                status, headers_out, data = self._post_wire(
                    br, path, raw, headers)
                self.assertEqual(headers_out.get("cache-control"), "no-store")
                signatures.append(
                    (status, data, headers_out.get("cache-control")))
            expected = (
                400, b'{"ok": false, "error": "invalid request body"}',
                "no-store")
            for signature in signatures:
                self.assertEqual(signature, expected)
            if not invalid_baseline:
                invalid_baseline.extend(signatures)
            else:
                self.assertEqual(signatures, invalid_baseline)

            st, _, _ = br.request("GET", "/api/health")
            self.assertEqual(st, 200)
            st, _, _ = br.request("GET", "/api/board",
                                  headers=[("X-Bridge-Token", LEGACY_TOKEN)])
            self.assertEqual(st, 200)

        # 0. Configured store behaves the same for all invalid body shapes.
        assert_closed(self.bridge)

        # 1. Unset BRIDGE_PAIRING_DB
        with tempfile.TemporaryDirectory(prefix="pair-unset-") as d:
            br = dev_support._FixtureBridge(d, pairing_db=None)
            br.start()
            try:
                assert_closed(br)
            finally:
                self._stop_and_check_logs(br)

        # 2. Absent file — must never be created implicitly.
        with tempfile.TemporaryDirectory(prefix="pair-absent-") as d:
            missing = os.path.join(d, "never-created.sqlite")
            br = dev_support._FixtureBridge(d, pairing_db=missing)
            br.start()
            try:
                assert_closed(br)
                self.assertFalse(os.path.exists(missing))
            finally:
                self._stop_and_check_logs(br)

        # 3. Corrupt file — must stay untouched.
        with tempfile.TemporaryDirectory(prefix="pair-corrupt-") as d:
            corrupt = os.path.join(d, "corrupt.sqlite")
            with open(corrupt, "wb") as handle:
                handle.write(b"not sqlite")
            br = dev_support._FixtureBridge(d, pairing_db=corrupt)
            br.start()
            try:
                assert_closed(br)
                with open(corrupt, "rb") as handle:
                    self.assertEqual(handle.read(), b"not sqlite")
            finally:
                self._stop_and_check_logs(br)

        # 4. Directory path (unreadable as SQLite DB).
        with tempfile.TemporaryDirectory(prefix="pair-dir-") as d:
            store_dir = os.path.join(d, "dir-store")
            os.mkdir(store_dir)
            br = dev_support._FixtureBridge(d, pairing_db=store_dir)
            br.start()
            try:
                assert_closed(br)
                self.assertTrue(os.path.isdir(store_dir))
            finally:
                self._stop_and_check_logs(br)

        # 5. Standalone bridge.py without pairing.py.
        with tempfile.TemporaryDirectory(prefix="pair-standalone-") as d:
            alone_dir = os.path.join(d, "alone")
            os.mkdir(alone_dir)
            alone_bridge = os.path.join(alone_dir, "bridge.py")
            shutil.copy2(os.path.join(HERE, "bridge.py"), alone_bridge)
            # bridge.py needs settings.py beside it; only pairing.py is left out.
            shutil.copy2(
                os.path.join(HERE, "settings.py"),
                os.path.join(alone_dir, "settings.py"),
            )
            run_dir = os.path.join(d, "run")
            os.mkdir(run_dir)
            br = dev_support._FixtureBridge(
                run_dir, pairing_db=self.pairing_db, script_path=alone_bridge)
            br.start()
            try:
                assert_closed(br)
            finally:
                self._stop_and_check_logs(br)

    # -- rate limiting ---------------------------------------------------

    def test_rate_limit_allows_legitimate_pairing_blocks_burst_and_recovers(self):
        with tempfile.TemporaryDirectory(prefix="pair-rate-") as d:
            rate_db = os.path.join(d, "pairing.sqlite")
            rate_store = pairing.PairingStore(rate_db)
            offer = rate_store.create_offer()
            self._guard(offer.code)
            br = dev_support._FixtureBridge(
                d,
                pairing_db=rate_db,
                extra_env={
                    "BRIDGE_PAIRING_RATE_WINDOW_SECONDS": "60",
                    "BRIDGE_PAIRING_RATE_PER_SOURCE": "3",
                    "BRIDGE_PAIRING_RATE_GLOBAL": "10",
                },
            )
            br.start()
            try:
                # 1st + 2nd requests: legitimate claim + collect succeed.
                st, _, data = br.request(
                    "POST", "/api/pairing/claim",
                    body={"pairing_id": offer.pairing_id,
                          "code": offer.code.reveal(),
                          "device_label": "Rate phone"})
                self.assertEqual(st, 200)
                claim_secret = self._json_of(data)["claim_secret"]
                self._guard(claim_secret)
                self.assertTrue(rate_store.approve(offer.pairing_id))
                st, _, data = br.request(
                    "POST", "/api/pairing/collect",
                    body={"pairing_id": offer.pairing_id,
                          "claim_secret": claim_secret})
                self.assertEqual(st, 200)
                self._guard(self._json_of(data)["credential"])

                # 3rd request still within limit (returns 401 for bad code).
                st, _, _ = br.request(
                    "POST", "/api/pairing/claim",
                    body={"pairing_id": "0" * 32, "code": "A" * 22, "device_label": "X"})
                self.assertEqual(st, 401)

                # 4th request exceeds per-source limit -> 429 with Retry-After.
                st, hdrs, data = br.request(
                    "POST", "/api/pairing/claim",
                    body={"pairing_id": "0" * 32, "code": "A" * 22, "device_label": "X"})
                self.assertEqual(st, 429)
                self.assertEqual(hdrs.get("Cache-Control"), "no-store")
                self.assertTrue(int(hdrs.get("Retry-After", "0")) >= 1)
                self.assertEqual(
                    self._json_of(data),
                    {"ok": False, "error": "too many pairing requests"})

            finally:
                self._stop_and_check_logs(br)

    def test_rate_limiter_memory_is_bounded_and_stores_no_secrets(self):
        now = [100.0]
        limiter = bridge_mod._PairingRateLimiter(
            window_seconds=60.0, per_source=2, global_limit=100,
            max_sources=4, clock=lambda: now[0])
        for i in range(20):
            now[0] += 61
            allowed, retry = limiter.allow(f"192.0.2.{i}")
            self.assertTrue(allowed)
            self.assertEqual(retry, 0)
            self.assertLessEqual(len(limiter._by_source), 4)
        # Global limit triggers when exhausted.
        small = bridge_mod._PairingRateLimiter(
            window_seconds=60.0, per_source=10, global_limit=2,
            max_sources=4, clock=lambda: now[0])
        self.assertEqual(small.allow("192.0.2.1")[0], True)
        self.assertEqual(small.allow("192.0.2.2")[0], True)
        allowed, retry = small.allow("192.0.2.3")
        self.assertFalse(allowed)
        self.assertGreaterEqual(retry, 1)
        self.assertLessEqual(len(small._by_source), 4)

        # Live source buckets are never evicted to admit a fifth source;
        # expired buckets are purged and the limiter recovers by time.
        full = bridge_mod._PairingRateLimiter(
            window_seconds=10.0, per_source=5, global_limit=100,
            max_sources=2, clock=lambda: now[0])
        self.assertTrue(full.allow("192.0.2.1")[0])
        self.assertTrue(full.allow("192.0.2.2")[0])
        self.assertFalse(full.allow("192.0.2.3")[0])
        self.assertEqual(set(full._by_source), {"192.0.2.1", "192.0.2.2"})
        now[0] += 11
        self.assertTrue(full.allow("192.0.2.3")[0])
        self.assertEqual(set(full._by_source), {"192.0.2.3"})

        # When a live source table is full, retry reflects the most recent
        # event in the soonest-expiring bucket, not its oldest event.
        multi_now = [0.0]
        multi = bridge_mod._PairingRateLimiter(
            window_seconds=10.0, per_source=3, global_limit=100,
            max_sources=1, clock=lambda: multi_now[0])
        self.assertTrue(multi.allow("source-a")[0])
        multi_now[0] = 5.0
        self.assertTrue(multi.allow("source-a")[0])
        allowed, retry = multi.allow("source-b")
        self.assertFalse(allowed)
        self.assertEqual(retry, 11)
        self.assertEqual(list(multi._by_source["source-a"]), [0.0, 5.0])

        # The table keeps exactly the supplied source keys and numeric
        # timestamp queues, with no request-derived contents.
        self.assertEqual(set(limiter._by_source), {
            "192.0.2.16", "192.0.2.17", "192.0.2.18", "192.0.2.19"})
        self.assertEqual(set(small._by_source), {"192.0.2.1", "192.0.2.2"})
        for bucket in list(limiter._by_source.values()) + list(small._by_source.values()):
            self.assertTrue(all(type(value) in (int, float) for value in bucket))
        self.assertTrue(all(type(value) in (int, float) for value in small._global))

    def test_limiter_samples_clock_inside_lock(self):
        entered = threading.Event()
        release = threading.Event()
        calls = []

        def clock():
            calls.append(threading.current_thread().name)
            if threading.current_thread().name == "first":
                entered.set()
                release.wait(2)
            return 100.0

        limiter = bridge_mod._PairingRateLimiter(
            window_seconds=10.0, per_source=1, global_limit=10,
            max_sources=4, clock=clock)
        result1 = []
        result2 = []
        t1 = threading.Thread(
            name="first", target=lambda: result1.append(limiter.allow("same")))
        t2 = threading.Thread(
            name="second", target=lambda: result2.append(limiter.allow("same")))
        t1.start()
        self.assertTrue(entered.wait(1))
        t2.start()
        time.sleep(0.05)
        # Second caller cannot sample the clock until the first releases
        # the limiter lock, avoiding out-of-order timestamp insertion.
        self.assertEqual(calls, ["first"])
        release.set()
        t1.join(2)
        t2.join(2)
        self.assertFalse(t1.is_alive())
        self.assertFalse(t2.is_alive())
        self.assertEqual(result1, [(True, 0)])
        self.assertEqual(result2, [(False, 11)])
        self.assertEqual(calls, ["first", "second"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
