#!/usr/bin/env python3
"""Fixture tests for the owner-run pairing and phone-management commands."""

import io
import json
import os
import sqlite3
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import device_auth_probe as dev_support
import pairing
import pairing_cli as cli


BASE_URL = "https://fixture.example.test"


class Terminal:
    def __init__(self):
        self._text = []
        self._condition = threading.Condition()

    def isatty(self):
        return True

    def write(self, text):
        with self._condition:
            self._text.append(text)
            self._condition.notify_all()
        return len(text)

    def flush(self):
        return None

    def text(self):
        with self._condition:
            return "".join(self._text)

    def wait_for(self, text, timeout=5):
        deadline = time.monotonic() + timeout
        with self._condition:
            while text not in "".join(self._text):
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                self._condition.wait(remaining)
            return True


class Answers:
    def __init__(self, answers=()):
        self.answers = list(answers)
        self.prompts = []

    def __call__(self, prompt):
        self.prompts.append(prompt)
        if prompt.startswith("Enter the HTTPS address"):
            return BASE_URL
        if self.answers:
            answer = self.answers.pop(0)
            if isinstance(answer, BaseException):
                raise answer
            return answer
        return ""


class PairingCLIProbe(unittest.TestCase):
    def setUp(self):
        self.tempdir = tempfile.TemporaryDirectory(prefix="pairing-cli-fixture-")
        self.addCleanup(self.tempdir.cleanup)
        self.store_path = os.path.join(self.tempdir.name, "pairing.sqlite")
        self.store = pairing.PairingStore(self.store_path)
        self.guarded = []
        self.bridge = dev_support._FixtureBridge(
            self.tempdir.name,
            pairing_db=self.store_path,
            extra_env={
                "BRIDGE_PAIRING_RATE_PER_SOURCE": "500",
                "BRIDGE_PAIRING_RATE_GLOBAL": "1000",
            },
        )
        self.bridge.start()
        self.addCleanup(self._stop_bridge)

    def _stop_bridge(self):
        self.bridge.stop()
        for value in self.guarded:
            self.assertNotIn(value, self.bridge.output)
        self.assertNotIn("got_len=", self.bridge.output)

    def _guard(self, *values):
        for value in values:
            text = value.reveal() if isinstance(value, pairing.Secret) else value
            if isinstance(text, str) and text:
                self.guarded.append(text)
                for purpose in ("code", "claim", "credential"):
                    self.guarded.append(pairing._hash(purpose, text))

    def _count(self, table):
        conn = sqlite3.connect(self.store_path)
        try:
            return conn.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]
        finally:
            conn.close()

    def _payload(self, terminal):
        lines = terminal.text().splitlines()
        payloads = [line for line in lines
                    if line.startswith(pairing.PAYLOAD_PREFIX)]
        self.assertEqual(len(payloads), 1)
        self.assertEqual(terminal.text().count(payloads[0]), 1)
        return payloads[0]

    def _start_pair(self, answers, wait_seconds=2, sleep_fn=time.sleep,
                    ttl_seconds=pairing.DEFAULT_TTL_SECONDS):
        terminal = Terminal()
        result = []
        store = pairing.PairingStore.open_existing(self.store_path)

        def run():
            result.append(cli.run_pair(
                store,
                input_fn=answers,
                output=terminal,
                wait_seconds=wait_seconds,
                poll_interval=0.01,
                sleep_fn=sleep_fn,
                ttl_seconds=ttl_seconds,
            ))

        thread = threading.Thread(target=run)
        thread.start()
        return terminal, result, thread

    def _claim(self, payload_text, label="Fixture phone"):
        payload = pairing.decode_payload(payload_text)
        code = payload.code.reveal()
        self._guard(code)
        status, headers, data = self.bridge.request(
            "POST", "/api/pairing/claim",
            body={
                "pairing_id": payload.pairing_id,
                "code": code,
                "device_label": label,
            })
        body = json.loads(data)
        self.assertEqual(headers.get("Cache-Control"), "no-store")
        return payload, status, body

    def _collect(self, pairing_id, claim_secret):
        self._guard(claim_secret)
        status, headers, data = self.bridge.request(
            "POST", "/api/pairing/collect",
            body={"pairing_id": pairing_id, "claim_secret": claim_secret})
        self.assertEqual(headers.get("Cache-Control"), "no-store")
        return status, json.loads(data)

    def _finish_pair(self, answers):
        terminal, result, thread = self._start_pair(answers)
        self.assertTrue(terminal.wait_for(pairing.PAYLOAD_PREFIX))
        payload_text = self._payload(terminal)
        payload, status, claimed = self._claim(payload_text)
        self.assertEqual(status, 200)
        self._guard(claimed["claim_secret"])
        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(result, [0])
        return terminal, payload, claimed

    def test_pair_claim_approve_collect_read_only_and_transcript_redaction(self):
        terminal, payload, claimed = self._finish_pair(
            Answers(["yes", ""]))
        self.assertEqual(payload.base_url, BASE_URL)
        self.assertEqual(self._count("paired_devices"), 0)
        status, collected = self._collect(
            payload.pairing_id, claimed["claim_secret"])
        self.assertEqual(status, 200)
        self.assertEqual(collected["label"], "Fixture phone")
        self._guard(collected["credential"])
        second_status, second_body = self._collect(
            payload.pairing_id, claimed["claim_secret"])
        self.assertEqual(second_status, 401)
        self.assertNotIn("credential", second_body)
        self.assertEqual(self.store.device_status(collected["device_id"]),
                         pairing.DEVICE_ACTIVE)

        headers = [("X-Device-Credential", collected["credential"])]
        status, _, _ = self.bridge.request("GET", "/api/board", headers=headers)
        self.assertEqual(status, 200)
        dispatches = self.bridge.dispatch_calls()
        status, _, _ = self.bridge.request(
            "POST", "/api/dispatch", headers=headers)
        self.assertEqual(status, 403)
        self.assertEqual(self.bridge.dispatch_calls(), dispatches)

        transcript = terminal.text()
        self.assertEqual(transcript.count(pairing.PAYLOAD_PREFIX), 1)
        for secret in (
            claimed["claim_secret"],
            collected["credential"],
            pairing._hash("credential", collected["credential"]),
        ):
            self.assertNotIn(secret, transcript)
        redacted = transcript.replace(
            self._payload(terminal), "[TEXT PAYLOAD REDACTED]")
        for secret in (
            claimed["claim_secret"],
            collected["credential"],
            pairing._hash("credential", collected["credential"]),
        ):
            redacted = redacted.replace(secret, "[REDACTED]")
        for phrase in (
            "Connect a phone",
            "Waiting for the phone",
            "Phone: Fixture phone",
            "There is no confirmation number to compare",
            "can view the board",
        ):
            self.assertIn(phrase, redacted)
        for secret in (
            payload.code.reveal(),
            claimed["claim_secret"],
            collected["credential"],
            pairing._hash("credential", collected["credential"]),
        ):
            self.assertNotIn(secret, redacted)

        # Existing public health and legacy-token behavior remain unchanged.
        self.assertEqual(self.bridge.request("GET", "/api/health")[0], 200)
        self.assertEqual(self.bridge.request(
            "GET", "/api/board",
            headers=[("X-Bridge-Token", dev_support.LEGACY_TOKEN)])[0], 200)

    def test_controls_require_a_separate_explicit_yes(self):
        terminal, payload, claimed = self._finish_pair(
            Answers(["yes", "yes"]))
        self.assertEqual(self._count("paired_devices"), 0)
        status, collected = self._collect(
            payload.pairing_id, claimed["claim_secret"])
        self.assertEqual(status, 200)
        self._guard(collected["credential"])
        headers = [("X-Device-Credential", collected["credential"])]
        dispatches = self.bridge.dispatch_calls()
        status, _, _ = self.bridge.request(
            "POST", "/api/dispatch", headers=headers)
        self.assertEqual(status, 200)
        self.assertEqual(self.bridge.dispatch_calls(), dispatches + 1)
        self.assertIn("view the board and make changes", terminal.text())

    def test_empty_ambiguous_and_negative_approval_never_collect(self):
        cases = (
            ("empty", ""),
            ("end of input", EOFError()),
            ("short yes", "y"),
            ("extra words", "yes please"),
            ("no", "no"),
            ("cancel", KeyboardInterrupt()),
            ("cancel after view approval", ["yes", KeyboardInterrupt()]),
        )
        for answer_kind, answer in cases:
            with self.subTest(answer_kind=answer_kind):
                scripted = answer if isinstance(answer, list) else [answer]
                terminal, result, thread = self._start_pair(Answers(scripted))
                self.assertTrue(terminal.wait_for(pairing.PAYLOAD_PREFIX))
                payload_text = self._payload(terminal)
                payload, status, claimed = self._claim(payload_text)
                self.assertEqual(status, 200)
                thread.join(5)
                self.assertFalse(thread.is_alive())
                self.assertEqual(result, [0])
                self.assertEqual(
                    self.store.pairing_state(payload.pairing_id),
                    pairing.STATE_REJECTED)
                status, body = self._collect(
                    payload.pairing_id, claimed["claim_secret"])
                self.assertEqual(status, 401)
                self.assertNotIn("credential", body)

    def test_cancel_timeout_and_expired_offer_do_not_collect(self):
        # Ctrl+C while waiting closes the offer using the core rejection path.
        def interrupt_wait(_):
            raise KeyboardInterrupt

        terminal, result, thread = self._start_pair(
            Answers(), sleep_fn=interrupt_wait)
        self.assertTrue(terminal.wait_for(pairing.PAYLOAD_PREFIX))
        canceled_payload = pairing.decode_payload(self._payload(terminal))
        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(result, [0])
        self.assertEqual(
            self.store.pairing_state(canceled_payload.pairing_id),
            pairing.STATE_REJECTED)
        status, body = self._collect(canceled_payload.pairing_id, "A" * 43)
        self.assertEqual(status, 401)
        self.assertNotIn("credential", body)

        # A zero wait is a deterministic host timeout.
        terminal = Terminal()
        result = cli.run_pair(
            pairing.PairingStore.open_existing(self.store_path),
            input_fn=Answers(),
            output=terminal,
            wait_seconds=0,
        )
        expired_text = self._payload(terminal)
        expired_payload = pairing.decode_payload(expired_text)
        self.assertEqual(result, 0)
        self.assertEqual(
            self.store.pairing_state(expired_payload.pairing_id),
            pairing.STATE_REJECTED)
        status, body = self._collect(expired_payload.pairing_id, "A" * 43)
        self.assertEqual(status, 401)
        self.assertNotIn("credential", body)

        # Simulate the store clock crossing the expiry while the command waits.
        terminal = Terminal()
        result = []

        def expire_on_poll(delay):
            payload = pairing.decode_payload(self._payload(terminal))
            conn = sqlite3.connect(self.store_path)
            try:
                conn.execute(
                    "UPDATE pairing_offers SET expires_at = ? WHERE pairing_id = ?",
                    (time.time() - 1, payload.pairing_id))
                conn.commit()
            finally:
                conn.close()

        result.append(cli.run_pair(
            pairing.PairingStore.open_existing(self.store_path),
            input_fn=Answers(),
            output=terminal,
            wait_seconds=2,
            poll_interval=0,
            sleep_fn=expire_on_poll,
        ))
        expired_text = self._payload(terminal)
        expired_payload = pairing.decode_payload(expired_text)
        self.assertEqual(result, [0])
        self.assertEqual(
            self.store.pairing_state(expired_payload.pairing_id),
            pairing.STATE_EXPIRED)
        status, body = self._collect(expired_payload.pairing_id, "A" * 43)
        self.assertEqual(status, 401)
        self.assertNotIn("credential", body)

    def test_second_active_offer_is_refused_without_replacing_first(self):
        existing = self.store.create_offer()
        before = self._count("pairing_offers")
        terminal = Terminal()
        result = cli.run_pair(
            pairing.PairingStore.open_existing(self.store_path),
            input_fn=Answers(),
            output=terminal,
        )
        self.assertEqual(result, 1)
        self.assertEqual(self._count("pairing_offers"), before)
        self.assertEqual(
            self.store.pairing_state(existing.pairing_id), pairing.STATE_OFFERED)
        self.assertNotIn(pairing.PAYLOAD_PREFIX, terminal.text())

    def test_simultaneous_pair_starts_create_only_one_active_offer(self):
        barrier = threading.Barrier(2)
        results = [None, None]

        def create(index):
            store = pairing.PairingStore.open_existing(self.store_path)
            barrier.wait(timeout=5)
            results[index] = store.create_offer(refuse_if_active=True)

        workers = [threading.Thread(target=create, args=(index,))
                   for index in range(2)]
        for worker in workers:
            worker.start()
        for worker in workers:
            worker.join(10)
        self.assertFalse(any(worker.is_alive() for worker in workers))
        created = [offer for offer in results if offer is not None]
        self.assertEqual(len(created), 1)
        self.assertEqual(sum(offer is None for offer in results), 1)
        self.assertEqual(self._count("pairing_offers"), 1)
        self.assertEqual(
            self.store.pairing_state(created[0].pairing_id), pairing.STATE_OFFERED)

    def test_racing_phone_claims_do_not_mint_a_device_before_approval(self):
        terminal, result, thread = self._start_pair(Answers(["no"]))
        self.assertTrue(terminal.wait_for(pairing.PAYLOAD_PREFIX))
        payload_text = self._payload(terminal)
        payload = pairing.decode_payload(payload_text)
        barrier = threading.Barrier(8)
        results = [None] * 8

        def claim(index):
            barrier.wait()
            status, _, body = self.bridge.request(
                "POST", "/api/pairing/claim",
                body={"pairing_id": payload.pairing_id,
                      "code": payload.code.reveal(),
                      "device_label": f"Phone {index}"})
            results[index] = (status, json.loads(body))

        threads = [threading.Thread(target=claim, args=(i,)) for i in range(8)]
        for worker in threads:
            worker.start()
        for worker in threads:
            worker.join(10)
        self.assertFalse(any(worker.is_alive() for worker in threads))
        winners = [body for status, body in results if status == 200]
        self.assertEqual(len(winners), 1)
        self.assertEqual(sum(status == 401 for status, _ in results), 7)
        self._guard(winners[0]["claim_secret"])
        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(result, [0])
        status, body = self._collect(
            payload.pairing_id, winners[0]["claim_secret"])
        self.assertEqual(status, 401)
        self.assertNotIn("credential", body)
        self.assertEqual(self._count("paired_devices"), 0)

    def test_payload_display_failure_does_not_burn_offer(self):
        class FailingPayloadTerminal(Terminal):
            def write(self, text):
                if text.startswith(pairing.PAYLOAD_PREFIX):
                    raise OSError("synthetic terminal write failure")
                return super().write(text)

        terminal = FailingPayloadTerminal()
        result = cli.run_pair(
            pairing.PairingStore.open_existing(self.store_path),
            input_fn=Answers(),
            output=terminal,
        )
        self.assertEqual(result, 1)
        self.assertEqual(self._count("pairing_offers"), 1)
        conn = sqlite3.connect(self.store_path)
        try:
            row = conn.execute(
                "SELECT pairing_id, state FROM pairing_offers").fetchone()
        finally:
            conn.close()
        self.assertEqual(row[1], pairing.STATE_OFFERED)
        self.assertIn("unused request remains", terminal.text())
        self.assertNotIn(pairing.PAYLOAD_PREFIX, terminal.text())

    def test_devices_and_revoke_use_safe_records_and_existing_auth(self):
        offer = self.store.create_offer()
        claim = self.store.claim(offer.pairing_id, offer.code, "Desk phone")
        self.assertTrue(self.store.approve(offer.pairing_id, grant_controls=True))
        collected = self.store.collect(offer.pairing_id, claim.claim_secret)
        self.assertIsNotNone(collected)
        self._guard(offer.code, claim.claim_secret, collected.credential)
        record = self.store.device(collected.device_id)
        self.assertIsNotNone(record)
        conn = sqlite3.connect(self.store_path)
        try:
            stored_hash = conn.execute(
                "SELECT credential_hash FROM paired_devices WHERE device_id = ?",
                (collected.device_id,)).fetchone()[0]
        finally:
            conn.close()
        self.guarded.append(stored_hash)

        listing = Terminal()
        self.assertEqual(cli.main(
            ["devices"], output=listing,
            environ={"BRIDGE_PAIRING_DB": self.store_path}), 0)
        text = listing.text()
        for expected in (
            collected.device_id,
            "Phone: Desk phone",
            "Can view the board and make changes",
            "Created:",
            "Last seen:",
            "State: Connected",
        ):
            self.assertIn(expected, text)
        for forbidden in ("credential", "hash", "scope", "token", "handshake",
                          offer.code.reveal(),
                          claim.claim_secret.reveal(),
                          collected.credential.reveal(), stored_hash,
                          pairing._hash("credential", collected.credential.reveal())):
            self.assertNotIn(forbidden.lower(), text.lower())

        before = self.store.device(collected.device_id)
        prompts = []
        unknown_status = cli._revoke_device(
            self.store, "0" * pairing.ID_CHARS,
            lambda prompt: prompts.append(prompt), Terminal())
        self.assertEqual(unknown_status, 1)
        self.assertEqual(prompts, [])
        self.assertEqual(self.store.device(collected.device_id), before)

        revoke_output = Terminal()
        with mock.patch.object(sys, "stdin", Terminal()):
            result = cli.main(
                ["revoke", collected.device_id],
                input_fn=lambda _: "yes",
                output=revoke_output,
                environ={"BRIDGE_PAIRING_DB": self.store_path},
            )
        self.assertEqual(result, 0)
        self.assertIn("Phone: Desk phone", revoke_output.text())
        self.assertIn("Desk phone is now turned off.", revoke_output.text())
        self.assertEqual(self.store.device_status(collected.device_id),
                         pairing.DEVICE_REVOKED)
        headers = [("X-Device-Credential", collected.credential.reveal())]
        self.assertEqual(self.bridge.request(
            "GET", "/api/board", headers=headers)[0], 401)
        self.assertEqual(self.bridge.request(
            "POST", "/api/dispatch", headers=headers)[0], 401)

        revoked_at = self.store.device(collected.device_id).revoked_at
        prompts = []
        already_status = cli._revoke_device(
            self.store, collected.device_id,
            lambda prompt: prompts.append(prompt), Terminal())
        self.assertEqual(already_status, 1)
        self.assertEqual(prompts, [])
        self.assertEqual(self.store.device(collected.device_id).revoked_at,
                         revoked_at)

        revoked_listing = Terminal()
        self.assertEqual(cli.main(
            ["devices"], output=revoked_listing,
            environ={"BRIDGE_PAIRING_DB": self.store_path}), 0)
        self.assertIn("State: Turned off", revoked_listing.text())

    def test_store_location_errors_are_plain_and_creation_is_explicit(self):
        out = Terminal()
        self.assertEqual(cli.main(["devices"], output=out, environ={}), 1)
        self.assertIn("BRIDGE_PAIRING_DB", out.text())
        self.assertNotIn("Traceback", out.text())

        missing = os.path.join(self.tempdir.name, "missing.sqlite")
        out = Terminal()
        self.assertEqual(cli.main(
            ["devices"], output=out,
            environ={"BRIDGE_PAIRING_DB": missing}), 1)
        self.assertFalse(os.path.exists(missing))
        self.assertIn("init-store", out.text())
        self.assertNotIn("Traceback", out.text())

        create_path = os.path.join(self.tempdir.name, "explicit.sqlite")
        out = Terminal()
        self.assertEqual(cli.main(
            ["init-store"], output=out,
            environ={"BRIDGE_PAIRING_DB": create_path}), 0)
        self.assertTrue(os.path.isfile(create_path))
        with open(create_path, "rb") as handle:
            original = handle.read()
        self.assertEqual(cli.main(
            ["init-store"], output=Terminal(),
            environ={"BRIDGE_PAIRING_DB": create_path}), 1)
        with open(create_path, "rb") as handle:
            self.assertEqual(handle.read(), original)

        corrupt = os.path.join(self.tempdir.name, "corrupt.sqlite")
        with open(corrupt, "wb") as handle:
            handle.write(b"synthetic corrupt data")
        out = Terminal()
        self.assertEqual(cli.main(
            ["devices"], output=out,
            environ={"BRIDGE_PAIRING_DB": corrupt}), 1)
        self.assertNotIn("Traceback", out.text())
        with open(corrupt, "rb") as handle:
            self.assertEqual(handle.read(), b"synthetic corrupt data")

        folder = os.path.join(self.tempdir.name, "store-folder")
        os.mkdir(folder)
        out = Terminal()
        self.assertEqual(cli.main(
            ["devices"], output=out,
            environ={"BRIDGE_PAIRING_DB": folder}), 1)
        self.assertIn("folder", out.text().lower())

        out = Terminal()
        with mock.patch.object(cli, "pairing", None):
            self.assertEqual(cli.main(
                ["devices"], output=out,
                environ={"BRIDGE_PAIRING_DB": self.store_path}), 1)
        self.assertIn("Pairing support is unavailable", out.text())
        self.assertNotIn("Traceback", out.text())

    def test_typed_corruption_prevents_approval_and_revocation_changes(self):
        offer = self.store.create_offer()
        claim = self.store.claim(offer.pairing_id, offer.code, "Corrupt phone")
        conn = sqlite3.connect(self.store_path)
        try:
            conn.execute(
                "UPDATE pairing_offers SET expires_at = ? WHERE pairing_id = ?",
                ("not numeric", offer.pairing_id))
            conn.commit()
        finally:
            conn.close()
        before = self._count("pairing_offers")
        out = Terminal()
        result = cli.run_pair(
            pairing.PairingStore.open_existing(self.store_path),
            input_fn=Answers(),
            output=out,
        )
        self.assertEqual(result, 1)
        self.assertEqual(self._count("pairing_offers"), before)
        self.assertEqual(
            self.store.pairing_state(offer.pairing_id), pairing.STATE_CLAIMED)
        self.assertNotIn("Traceback", out.text())

        device_offer = self.store.create_offer()
        device_claim = self.store.claim(
            device_offer.pairing_id, device_offer.code, "Bad record")
        self.assertTrue(self.store.approve(device_offer.pairing_id))
        device = self.store.collect(
            device_offer.pairing_id, device_claim.claim_secret)
        self.assertIsNotNone(device)
        conn = sqlite3.connect(self.store_path)
        try:
            conn.execute(
                "UPDATE paired_devices SET label = ? WHERE device_id = ?",
                (sqlite3.Binary(b"bad label"), device.device_id))
            conn.commit()
        finally:
            conn.close()
        out = Terminal()
        with mock.patch.object(sys, "stdin", Terminal()):
            result = cli.main(
                ["revoke", device.device_id], input_fn=lambda _: "yes",
                output=out, environ={"BRIDGE_PAIRING_DB": self.store_path})
        self.assertEqual(result, 1)
        self.assertEqual(self.store.device_status(device.device_id),
                         pairing.DEVICE_ACTIVE)
        self.assertIn("invalid device record", out.text())
        self.assertNotIn("Traceback", out.text())

    def test_cli_prompts_require_terminal_and_handle_cancel_without_mutation(self):
        out = Terminal()
        with mock.patch.object(sys, "stdin", io.StringIO("")):
            result = cli.main(
                ["pair"], input_fn=Answers(), output=out,
                environ={"BRIDGE_PAIRING_DB": self.store_path})
        self.assertEqual(result, 1)
        self.assertEqual(self._count("pairing_offers"), 0)
        self.assertIn("interactive terminal", out.text())


if __name__ == "__main__":
    unittest.main(verbosity=2)
