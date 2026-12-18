#!/usr/bin/env python3
"""Fixture tests for the owner-run pairing and phone-management commands."""

import io
import json
import os
import posixpath
import re
import shutil
import sqlite3
import struct
import subprocess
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


class SafeTranscript(str):
    _ANSI = re.compile(r"\x1b\[([0-9;]*)m")
    _PAIRING_TEXT = re.compile(
        r"mc-pair:v1:[A-Za-z0-9_-]+={0,2}")

    def __new__(cls, value):
        safe_lines = []
        in_qr_art = False
        for line in value.splitlines():
            is_qr_row = False
            for match in cls._ANSI.finditer(line):
                try:
                    codes = {int(code) for code in match.group(1).split(";")
                             if code}
                except ValueError:
                    continue
                if 40 in codes or any(100 <= code <= 107 for code in codes):
                    is_qr_row = True
                    break
            if is_qr_row:
                if not in_qr_art:
                    safe_lines.append("[QR image redacted]")
                in_qr_art = True
                continue
            if not line and in_qr_art:
                continue
            in_qr_art = False
            safe_lines.append(cls._PAIRING_TEXT.sub(
                "[pairing text redacted]", line))
        safe = "\n".join(safe_lines)
        if value.endswith("\n"):
            safe += "\n"
        return super().__new__(cls, safe)

    def __repr__(self):
        # The stored string is already sanitized, so repr/str/replace and
        # unittest membership assertions all operate on safe content.
        return super().__repr__()


class Terminal:
    encoding = "utf-8"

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
            return SafeTranscript("".join(self._text))

    def raw_text(self):
        with self._condition:
            return "".join(self._text)

    def chunks(self):
        with self._condition:
            return tuple(self._text)

    def wait_for(self, text, timeout=5):
        if text == pairing.PAYLOAD_PREFIX:
            return self.wait_for_any((
                "Point your phone at this code:",
                "Enter this text on the phone:",
            ), timeout=timeout)
        deadline = time.monotonic() + timeout
        with self._condition:
            while text not in "".join(self._text):
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                self._condition.wait(remaining)
            return True

    def wait_for_any(self, texts, timeout=5):
        deadline = time.monotonic() + timeout
        with self._condition:
            while True:
                output = "".join(self._text)
                if any(text in output for text in texts):
                    return True
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                self._condition.wait(remaining)

    def wait_for_pairing_display(self, timeout=5):
        deadline = time.monotonic() + timeout
        with self._condition:
            while True:
                transcript = "".join(self._text)
                text_start = transcript.find(
                    "Enter this text on the phone:\n")
                if (text_start >= 0
                        and pairing.PAYLOAD_PREFIX
                        in transcript[text_start:]):
                    return True
                if any(
                        chunk.startswith(cli.QR_PROMPT)
                        and chunk.endswith(cli._QR_RESET + "\n")
                        for chunk in self._text):
                    return True
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                self._condition.wait(remaining)

    def wait_for_typed_payload(self, timeout=5):
        deadline = time.monotonic() + timeout
        marker = "Enter this text on the phone:\n"
        with self._condition:
            while True:
                transcript = "".join(self._text)
                start = transcript.find(marker)
                if start >= 0:
                    payload_start = start + len(marker)
                    newline = transcript.find("\n", payload_start)
                    if (newline >= 0
                            and transcript[payload_start:newline].startswith(
                                pairing.PAYLOAD_PREFIX)):
                        return True
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                self._condition.wait(remaining)


class AsciiTerminal(Terminal):
    encoding = "ascii"

    def write(self, text):
        text.encode(self.encoding)
        return super().write(text)


class NoEncodingTerminal(Terminal):
    encoding = None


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


class DeferredStatusStore:
    def __init__(self, store):
        self.store = store
        self.waiting = threading.Event()
        self.resume = threading.Event()
        self._first_status = True

    def __getattr__(self, name):
        return getattr(self.store, name)

    def pairing_status(self, pairing_id):
        if self._first_status:
            self._first_status = False
            self.waiting.set()
            if not self.resume.wait(5):
                raise RuntimeError("fixture status gate timed out")
        return self.store.pairing_status(pairing_id)


class PairingCLIProbe(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which("cc") or shutil.which("gcc")
        if compiler is None:
            raise RuntimeError(
                "An available C compiler is required for the QR fixture decoder.")
        cls.qr_decoder_temp, cls.qr_decoder_path = cls._build_qr_decoder(
            compiler)

    @classmethod
    def _build_qr_decoder(cls, compiler):
        temp_dir = tempfile.TemporaryDirectory(
            prefix="pairing-qr-decoder-fixture-")
        decoder_path = os.path.join(temp_dir.name, "decode-fixture")
        vendor = os.path.join(HERE, "tests", "vendor", "quirc")
        sources = [
            os.path.join(HERE, "tests", "qr_decode_fixture.c"),
            *(os.path.join(vendor, name) for name in (
                "decode.c", "identify.c", "quirc.c", "version_db.c")),
        ]
        try:
            compiled = subprocess.run(
                [compiler, "-std=c99", "-O2", "-I", vendor,
                 *sources, "-o", decoder_path],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
            if compiled.returncode != 0:
                raise RuntimeError(
                    "The independent QR fixture decoder did not build.")
        except BaseException:
            temp_dir.cleanup()
            raise
        return temp_dir, decoder_path

    @classmethod
    def tearDownClass(cls):
        if hasattr(cls, "qr_decoder_temp"):
            cls.qr_decoder_temp.cleanup()

    def assertIn(self, member, container, msg=None):
        self.assertTrue(
            member in container,
            "Expected fixture content was not present.")

    def assertNotIn(self, member, container, msg=None):
        self.assertFalse(
            member in container,
            "Unexpected fixture content was present.")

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
            self.assertFalse(
                value in self.bridge.output,
                "Sensitive fixture material appeared in bridge output.")
        self.assertFalse(
            "got_len=" in self.bridge.output,
            "Bridge output contained a forbidden length diagnostic.")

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

    def _decode_terminal_qr(self, art):
        pixel_rows = []
        pattern = re.compile(r"\x1b\[([0-9;]+)m( {2})")
        lines = art.splitlines()
        self.assertTrue(lines, "The terminal QR image was empty.")
        expected_width = None
        for line in lines:
            if line.endswith("\x1b[0m"):
                line = line[:-4]
            row = bytearray()
            position = 0
            for match in pattern.finditer(line):
                self.assertEqual(
                    match.start(), position,
                    "The terminal QR image contained an invalid cell.")
                codes = {int(code) for code in match.group(1).split(";")}
                shade = 0 if 40 in codes else 255 if 107 in codes else None
                self.assertIsNotNone(
                    shade, "A terminal QR cell lacked explicit contrast.")
                row.append(shade)
                position = match.end()
            self.assertEqual(
                position, len(line),
                "The terminal QR image contained an invalid cell.")
            if expected_width is None:
                expected_width = len(row)
            self.assertEqual(
                len(row), expected_width,
                "The terminal QR rows had inconsistent widths.")
            pixel_rows.append(bytes(row))

        width = expected_width
        height = len(pixel_rows)
        self.assertGreater(width, 0, "The terminal QR image had no modules.")
        self.assertGreater(height, 0, "The terminal QR image had no rows.")
        quiet = bytes([255]) * 4
        self.assertTrue(
            all(row[:4] == quiet and row[-4:] == quiet for row in pixel_rows),
            "The terminal QR image did not preserve its side quiet zone.")
        self.assertTrue(
            all(row == bytes([255]) * width for row in pixel_rows[:4])
            and all(row == bytes([255]) * width for row in pixel_rows[-4:]),
            "The terminal QR image did not preserve its top and bottom quiet zone.")
        image = b"".join(pixel_rows)
        decoded = subprocess.run(
            [self.qr_decoder_path],
            input=struct.pack("<II", width, height) + image,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
        self.assertEqual(
            decoded.returncode, 0,
            "The independent QR decoder could not read the terminal image.")
        try:
            return decoded.stdout.decode("utf-8")
        except UnicodeError:
            self.fail("The independent QR decoder returned invalid fixture text.")

    def _payload(self, terminal):
        qr_marker = cli.QR_PROMPT
        text_marker = "Enter this text on the phone:\n"
        self.assertTrue(
            terminal.wait_for_pairing_display(),
            "The pairing request was not displayed.")
        transcript = terminal.raw_text()
        qr_chunk = next(
            (chunk for chunk in terminal.chunks()
             if chunk.startswith(qr_marker)
             and chunk.endswith(cli._QR_RESET + "\n")),
            None,
        )
        if qr_chunk is not None:
            self.assertTrue(
                transcript.count(qr_marker) == 1,
                "The terminal displayed more than one QR code.")
            art = qr_chunk[len(qr_marker):]
            self.assertTrue(art, "The terminal QR image was empty.")
            return self._decode_terminal_qr(art)

        self.assertTrue(
            transcript.count(text_marker) == 1,
            "The typed pairing text was not displayed exactly once.")
        remainder = transcript.split(text_marker, 1)[1]
        lines = remainder.splitlines()
        payload = lines[0] if lines else ""
        self.assertTrue(
            payload.startswith(pairing.PAYLOAD_PREFIX),
            "The typed fallback did not contain a pairing request.")
        self.assertTrue(
            transcript.count(payload) == 1,
            "The typed pairing request was displayed more than once.")
        return payload

    def _typed_payload(self, terminal):
        self.assertTrue(
            terminal.wait_for_typed_payload(),
            "The typed pairing fallback was not displayed.")
        transcript = terminal.raw_text()
        marker = "Enter this text on the phone:\n"
        remainder = transcript.split(marker, 1)[1]
        lines = remainder.splitlines()
        payload = lines[0] if lines else ""
        self.assertTrue(
            payload.startswith(pairing.PAYLOAD_PREFIX),
            "The typed fallback did not contain the offer text.")
        self.assertTrue(
            transcript.count(payload) == 1,
            "The typed fallback was not displayed exactly once.")
        return payload

    def _start_pair(self, answers, wait_seconds=2, sleep_fn=time.sleep,
                    ttl_seconds=pairing.DEFAULT_TTL_SECONDS, store=None,
                    monotonic=time.monotonic, terminal=None,
                    terminal_dimensions=(220, 120)):
        terminal = Terminal() if terminal is None else terminal
        result = []
        if store is None:
            store = pairing.PairingStore.open_existing(self.store_path)

        def run():
            if terminal_dimensions is None:
                result.append(cli.run_pair(
                    store,
                    input_fn=answers,
                    output=terminal,
                    wait_seconds=wait_seconds,
                    poll_interval=0.01,
                    sleep_fn=sleep_fn,
                    ttl_seconds=ttl_seconds,
                    monotonic=monotonic,
                ))
            else:
                with mock.patch.object(
                        cli, "_terminal_dimensions",
                        return_value=terminal_dimensions):
                    result.append(cli.run_pair(
                        store,
                        input_fn=answers,
                        output=terminal,
                        wait_seconds=wait_seconds,
                        poll_interval=0.01,
                        sleep_fn=sleep_fn,
                        ttl_seconds=ttl_seconds,
                        monotonic=monotonic,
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
        self.assertTrue(
            headers.get("Cache-Control") == "no-store",
            "Claim response cache policy was not protected.")
        return payload, status, body

    def _collect(self, pairing_id, claim_secret):
        self._guard(claim_secret)
        status, headers, data = self.bridge.request(
            "POST", "/api/pairing/collect",
            body={"pairing_id": pairing_id, "claim_secret": claim_secret})
        self.assertTrue(
            headers.get("Cache-Control") == "no-store",
            "Collection response cache policy was not protected.")
        return status, json.loads(data)

    def _seed_device(self, label, store=None):
        store = self.store if store is None else store
        offer = store.create_offer()
        claim = store.claim(offer.pairing_id, offer.code, label)
        self.assertIsNotNone(claim)
        self.assertTrue(store.approve(offer.pairing_id, grant_controls=True))
        collected = store.collect(offer.pairing_id, claim.claim_secret)
        self.assertIsNotNone(collected)
        self._guard(offer.code, claim.claim_secret, collected.credential)
        return collected

    def _finish_pair(self, answers, terminal=None, terminal_dimensions=None,
                     store=None):
        terminal, result, thread = self._start_pair(
            answers, terminal=terminal, terminal_dimensions=terminal_dimensions,
            store=store)
        self.assertTrue(terminal.wait_for_any((
            "Point your phone at this code:",
            "Enter this text on the phone:",
        )))
        payload_text = self._payload(terminal)
        payload, status, claimed = self._claim(payload_text)
        self.assertEqual(status, 200)
        self._guard(claimed["claim_secret"])
        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(result, [0])
        return terminal, payload, claimed

    def test_terminal_qr_decodes_exact_fixture_payload(self):
        synthetic_payload = "fixture-only pairing request text"
        art, visible_width, visible_height = cli._terminal_qr(synthetic_payload)
        self.assertIsNotNone(art, "The fixture QR was not rendered.")
        decoded = self._decode_terminal_qr(art)
        self.assertTrue(
            decoded == synthetic_payload,
            "Independent decoding did not recover the exact fixture text.")
        self.assertEqual(visible_width, visible_height * 2)
        self.assertTrue(
            "▀" not in art,
            "The renderer used an ambiguous-width glyph.")

    def test_safe_transcript_redacts_qr_rows_without_prompt_or_reset(self):
        colored_row = "\x1b[40m  \x1b[107m  "
        raw = ("Changed instructions\n" + colored_row + "\n\n" + colored_row
               + "\n" + pairing.PAYLOAD_PREFIX + "synthetic\n")
        transcript = SafeTranscript(raw)
        views = (
            transcript,
            str(transcript),
            transcript.replace("Changed instructions", "Different wording"),
        )
        for view in views:
            self.assertFalse(
                "\x1b[" in view,
                "Terminal transcript retained QR controls.")
            self.assertFalse(
                pairing.PAYLOAD_PREFIX in view,
                "Terminal transcript retained pairing text.")
            self.assertFalse(
                "synthetic" in view,
                "Terminal transcript retained fixture text.")
        transcript_repr = repr(transcript)
        self.assertFalse(
            r"\x1b" in transcript_repr,
            "Terminal transcript representation retained escaped QR controls.")
        self.assertFalse(
            pairing.PAYLOAD_PREFIX in transcript_repr,
            "Terminal transcript representation retained pairing text.")
        self.assertFalse(
            "synthetic" in transcript_repr,
            "Terminal transcript representation retained fixture text.")
        self.assertTrue(
            "[QR image redacted]" in transcript,
            "Terminal transcript did not mark the removed QR art.")
        self.assertEqual(transcript.count("[QR image redacted]"), 1)

    def test_decoder_build_failure_cleans_temporary_directory(self):
        class TemporaryDirectoryFixture:
            name = "decoder-fixture"

            def __init__(self):
                self.cleaned = False

            def cleanup(self):
                self.cleaned = True

        temporary = TemporaryDirectoryFixture()
        with mock.patch.object(
                tempfile, "TemporaryDirectory", return_value=temporary), \
                mock.patch.object(
                    subprocess, "run", return_value=type(
                        "CompileResult", (), {"returncode": 1})()):
            with self.assertRaisesRegex(
                    RuntimeError, "independent QR fixture decoder"):
                self._build_qr_decoder("fixture-compiler")
        self.assertTrue(
            temporary.cleaned,
            "Decoder build failure left its temporary directory behind.")

    def test_full_offer_cli_qr_branch_decodes_exact_pairing_text(self):
        class RecordingStore:
            def __init__(self, wrapped):
                self.wrapped = wrapped
                self.offer = None

            def create_offer(self, *args, **kwargs):
                self.offer = self.wrapped.create_offer(*args, **kwargs)
                return self.offer

            def __getattr__(self, name):
                return getattr(self.wrapped, name)

        terminal = Terminal()
        recording_store = RecordingStore(
            pairing.PairingStore.open_existing(self.store_path))
        with mock.patch.object(
                cli, "_supports_terminal_qr", return_value=True):
            terminal, payload, claimed = self._finish_pair(
                Answers(["yes", ""]),
                terminal=terminal,
                terminal_dimensions=(500, 160),
                store=recording_store,
            )
        transcript = terminal.text()
        qr_shown = "Point your phone at this code:" in transcript
        text_shown = "Enter this text on the phone:" in transcript
        self.assertTrue(
            qr_shown and not text_shown,
            "The full-offer QR branch was not taken exclusively.")
        decoded_text = self._payload(terminal)
        original_offer_text = pairing.payload_for_offer(
            recording_store.offer, BASE_URL)
        expected_text = pairing.encode_payload(original_offer_text)
        self.assertTrue(
            decoded_text == expected_text,
            "The decoded QR did not match the exact live offer text.")
        chunks = [chunk for chunk in terminal.chunks()
                  if cli.QR_PROMPT in chunk]
        self.assertTrue(
            len(chunks) == 1
            and chunks[0].startswith(cli.QR_PROMPT)
            and len(chunks[0]) > len(cli.QR_PROMPT)
            and chunks[0].endswith(cli._QR_RESET + "\n"),
            "The QR prompt and image were not written once in one call.")
        safe_repr = repr(transcript)
        self.assertTrue(
            "[QR image redacted]" in safe_repr
            and "\x1b[" not in transcript
            and r"\x1b[" not in safe_repr
            and pairing.PAYLOAD_PREFIX not in safe_repr,
            "The terminal transcript representation was not safely redacted.")
        status, collected = self._collect(
            payload.pairing_id, claimed["claim_secret"])
        self.assertEqual(status, 200)
        self._guard(collected["credential"])

    def test_narrow_and_short_terminals_fall_back_without_burning_offer(self):
        cases = (
            (Terminal(), (20, 120), "too narrow"),
            (Terminal(), (500, 20), "too short"),
        )
        for terminal, dimensions, reason in cases:
            with self.subTest(reason=reason):
                with mock.patch.object(
                        cli, "_supports_terminal_qr", return_value=True):
                    terminal, payload, claimed = self._finish_pair(
                        Answers(["yes", ""]),
                        terminal=terminal,
                        terminal_dimensions=dimensions,
                    )
                transcript = terminal.text()
                self.assertTrue(
                    reason in transcript,
                    "The expected terminal fallback reason was not shown.")
                self.assertTrue(
                    transcript.count("[pairing text redacted]") == 1,
                    "The text fallback was not shown exactly once.")
                self.assertTrue(
                    "Point your phone at this code:" not in transcript,
                    "The QR code was shown despite a fallback condition.")
                self.assertEqual(
                    self.store.pairing_state(payload.pairing_id),
                    pairing.STATE_APPROVED)
                status, collected = self._collect(
                    payload.pairing_id, claimed["claim_secret"])
                self.assertEqual(status, 200)
                self._guard(collected["credential"])

    def test_terminal_without_encoding_falls_back_and_keeps_offer_usable(self):
        with mock.patch.dict(
                cli.os.environ, {"TERM": "xterm-256color"}, clear=True), \
                mock.patch.object(
                    cli, "_windows_vt_processing_enabled", return_value=True):
            terminal, payload, claimed = self._finish_pair(
                Answers(["yes", ""]),
                terminal=NoEncodingTerminal(),
                terminal_dimensions=(500, 160),
            )
        transcript = terminal.text()
        self.assertTrue(
            "This terminal cannot show a QR code." in transcript,
            "Unknown terminal encoding did not fail closed to text.")
        self.assertTrue(
            transcript.count("[pairing text redacted]") == 1,
            "The typed fallback was not shown exactly once.")
        self.assertEqual(
            self.store.pairing_state(payload.pairing_id), pairing.STATE_APPROVED)
        status, collected = self._collect(
            payload.pairing_id, claimed["claim_secret"])
        self.assertEqual(status, 200)
        self._guard(collected["credential"])

    def test_qr_capability_checks_fail_closed(self):
        terminal = Terminal()
        with mock.patch.object(cli.os, "name", "posix"), \
                mock.patch.dict(cli.os.environ, {}, clear=True), \
                mock.patch.object(
                    cli, "_windows_vt_processing_enabled", return_value=True):
            self.assertFalse(
                cli._supports_terminal_qr(terminal),
                "QR support was assumed when TERM was unset.")
        for term in ("dumb", "vt100", "vt220", "linux", "xterm"):
            with self.subTest(term=term), mock.patch.dict(
                    cli.os.environ, {"TERM": term}, clear=True), \
                    mock.patch.object(cli.os, "name", "posix"), \
                    mock.patch.object(
                        cli, "_windows_vt_processing_enabled",
                        return_value=True):
                self.assertFalse(
                    cli._supports_terminal_qr(terminal),
                    "QR support was assumed without bright background colors.")
        with mock.patch.dict(
                cli.os.environ, {"TERM": "xterm-256color"}, clear=True), \
                mock.patch.object(cli.os, "name", "posix"), \
                mock.patch.object(
                    cli, "_windows_vt_processing_enabled", return_value=True):
            self.assertTrue(
                cli._supports_terminal_qr(terminal),
                "A supported 256-color terminal was rejected.")
            self.assertFalse(
                cli._supports_terminal_qr(NoEncodingTerminal()),
                "QR support was assumed with an unknown output encoding.")
        self.assertFalse(cli._windows_mode_supports_qr(0))
        self.assertFalse(cli._windows_mode_supports_qr(0x0001))
        self.assertFalse(cli._windows_mode_supports_qr(0x0004))
        self.assertTrue(cli._windows_mode_supports_qr(0x0005))

    def test_windows_qr_allows_unset_term_only_with_both_console_flags(self):
        terminal = Terminal()
        with mock.patch.object(cli.os, "name", "nt"), \
                mock.patch.dict(cli.os.environ, {}, clear=True):
            for mode, expected in (
                    (0x0005, True), (0x0001, False),
                    (0x0004, False), (0, False)):
                with self.subTest(mode=mode), mock.patch.object(
                        cli, "_windows_vt_processing_enabled",
                        return_value=cli._windows_mode_supports_qr(mode)):
                    self.assertEqual(
                        cli._supports_terminal_qr(terminal), expected)
            with mock.patch.dict(
                    cli.os.environ, {"TERM": "vt100"}, clear=True), \
                    mock.patch.object(
                        cli, "_windows_vt_processing_enabled",
                        return_value=True):
                self.assertFalse(
                    cli._supports_terminal_qr(terminal),
                    "An explicit unsupported TERM enabled QR output.")

    def test_terminal_qr_height_boundary_reserves_final_newline(self):
        synthetic_payload = "fixture-only pairing request text"
        art, width, height = cli._terminal_qr(synthetic_payload)
        self.assertIsNotNone(art, "The fixture QR was not rendered.")
        wrapped_address = "https://" + "x" * 140 + ".example.test"
        cases = []
        for columns, row_extra, expected in (
                (width, 1, "text"),
                (width + 1, 0, "text"),
                (width + 1, 1, "qr")):
            self.assertGreater(
                len(cli.PAIRING_ADDRESS_PROMPT) + len(wrapped_address),
                columns, "The terminal address fixture did not wrap.")
            preceding = cli._qr_preceding_lines(wrapped_address, columns)
            self.assertGreater(preceding, 5,
                               "The wrapped address was not counted.")
            cases.append((columns, height + preceding + row_extra, expected))

        for columns, available_rows, expected in cases:
            terminal = Terminal()
            with self.subTest(expected=expected), \
                    mock.patch.object(
                        cli, "_supports_terminal_qr", return_value=True), \
                    mock.patch.object(
                        cli, "_terminal_dimensions",
                        return_value=(columns, available_rows)):
                result = cli._display_offer(
                    synthetic_payload, time.time() + 60,
                    terminal, wrapped_address)
            self.assertEqual(
                result, expected,
                "The QR height boundary did not preserve preceding lines.")

    def test_pair_claim_approve_collect_read_only_and_transcript_redaction(self):
        terminal, payload, claimed = self._finish_pair(
            Answers(["yes", ""]))
        self.assertTrue(
            payload.base_url == BASE_URL,
            "The pairing address did not match the fixture address.")
        self.assertEqual(self._count("paired_devices"), 0)
        status, collected = self._collect(
            payload.pairing_id, claimed["claim_secret"])
        self.assertEqual(status, 200)
        self.assertTrue(
            collected["label"] == "Fixture phone",
            "The collected device label did not match the fixture label.")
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
        qr_shown = "Point your phone at this code:" in transcript
        text_shown = "Enter this text on the phone:" in transcript
        self.assertTrue(qr_shown != text_shown)
        if qr_shown:
            self.assertTrue(
                "[pairing text redacted]" not in transcript,
                "The typed pairing text appeared alongside the QR code.")
        else:
            self.assertTrue(
                transcript.count("[pairing text redacted]") == 1,
                "The typed request was not displayed exactly once.")
        self.assertTrue(transcript.count("This request expires ") == 1)
        for secret in (
            claimed["claim_secret"],
            collected["credential"],
            pairing._hash("credential", collected["credential"]),
        ):
            self.assertFalse(
                secret in transcript,
                "Sensitive fixture material appeared in the terminal output.")
        redacted = transcript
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
            self.assertFalse(
                secret in redacted,
                "Sensitive fixture material appeared in the transcript.")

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

    def test_claim_first_seen_after_expiry_is_not_prompted_for_approval(self):
        answers = Answers()
        deferred = DeferredStatusStore(
            pairing.PairingStore.open_existing(self.store_path))
        terminal, result, thread = self._start_pair(
            answers, store=deferred, wait_seconds=2)
        self.assertTrue(terminal.wait_for(pairing.PAYLOAD_PREFIX))
        payload, status, claimed = self._claim(self._payload(terminal))
        self.assertEqual(status, 200)
        self.assertTrue(deferred.waiting.wait(5))

        conn = sqlite3.connect(self.store_path)
        try:
            conn.execute(
                "UPDATE pairing_offers SET expires_at = ? WHERE pairing_id = ?",
                (time.time() - 1, payload.pairing_id))
            conn.commit()
        finally:
            conn.close()
        deferred.resume.set()

        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(result, [0])
        self.assertEqual(len(answers.prompts), 1)
        self.assertEqual(
            self.store.pairing_state(payload.pairing_id), pairing.STATE_EXPIRED)
        self.assertIn("expired before approval", terminal.text())
        status, body = self._collect(payload.pairing_id, claimed["claim_secret"])
        self.assertEqual(status, 401)
        self.assertNotIn("credential", body)

    def test_expired_status_has_specific_message_and_non_success_exit(self):
        answers = Answers()
        deferred = DeferredStatusStore(
            pairing.PairingStore.open_existing(self.store_path))
        terminal, result, thread = self._start_pair(
            answers, store=deferred, wait_seconds=2)
        self.assertTrue(terminal.wait_for(pairing.PAYLOAD_PREFIX))
        payload = pairing.decode_payload(self._payload(terminal))
        self.assertTrue(deferred.waiting.wait(5))

        conn = sqlite3.connect(self.store_path)
        try:
            conn.execute(
                "UPDATE pairing_offers SET state = ?, expires_at = ?"
                " WHERE pairing_id = ?",
                (pairing.STATE_EXPIRED, time.time() - 1, payload.pairing_id))
            conn.commit()
        finally:
            conn.close()
        deferred.resume.set()

        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(result, [1])
        self.assertEqual(len(answers.prompts), 1)
        self.assertIn("expired before a phone connected", terminal.text())
        self.assertNotIn("ended before the phone connected", terminal.text())
        self.assertEqual(
            self.store.pairing_state(payload.pairing_id), pairing.STATE_EXPIRED)
        self.assertEqual(self._count("paired_devices"), 0)

    def test_wall_expiry_unconfirmed_after_concurrent_approval_fails(self):
        answers = Answers()
        deferred = DeferredStatusStore(
            pairing.PairingStore.open_existing(self.store_path))
        terminal, result, thread = self._start_pair(
            answers, store=deferred, wait_seconds=2)
        self.assertTrue(terminal.wait_for(pairing.PAYLOAD_PREFIX))
        payload, status, claimed = self._claim(self._payload(terminal))
        self.assertEqual(status, 200)
        self._guard(claimed["claim_secret"])
        self.assertTrue(deferred.waiting.wait(5))
        self.assertTrue(self.store.approve(payload.pairing_id))

        conn = sqlite3.connect(self.store_path)
        try:
            conn.execute(
                "UPDATE pairing_offers SET expires_at = ? WHERE pairing_id = ?",
                (time.time() - 1, payload.pairing_id))
            conn.commit()
        finally:
            conn.close()
        deferred.resume.set()

        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(result, [1])
        self.assertEqual(len(answers.prompts), 1)
        self.assertIn("could not be confirmed closed", terminal.text())
        self.assertIn("may remain until its time limit ends", terminal.text())
        self.assertEqual(
            self.store.pairing_state(payload.pairing_id), pairing.STATE_APPROVED)
        self.assertEqual(self._count("paired_devices"), 0)

    def test_monotonic_wait_limit_does_not_hide_an_unexpired_claim(self):
        answers = Answers(["yes", ""])
        deferred = DeferredStatusStore(
            pairing.PairingStore.open_existing(self.store_path))
        clock = [0.0]
        terminal, result, thread = self._start_pair(
            answers, store=deferred, wait_seconds=0.1,
            monotonic=lambda: clock[0])
        self.assertTrue(terminal.wait_for(pairing.PAYLOAD_PREFIX))
        payload, status, claimed = self._claim(self._payload(terminal))
        self.assertEqual(status, 200)
        self.assertTrue(deferred.waiting.wait(5))
        clock[0] = 10.0
        deferred.resume.set()

        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(result, [0])
        self.assertEqual(
            self.store.pairing_state(payload.pairing_id), pairing.STATE_APPROVED)
        self.assertEqual(self._count("paired_devices"), 0)
        status, collected = self._collect(payload.pairing_id, claimed["claim_secret"])
        self.assertEqual(status, 200)
        self._guard(collected["credential"])

    def test_typed_corruption_during_poll_stops_before_owner_prompt(self):
        answers = Answers()
        deferred = DeferredStatusStore(
            pairing.PairingStore.open_existing(self.store_path))
        terminal, result, thread = self._start_pair(
            answers, store=deferred, wait_seconds=2)
        self.assertTrue(terminal.wait_for(pairing.PAYLOAD_PREFIX))
        payload, status, claimed = self._claim(
            self._payload(terminal), label="Poll phone")
        self.assertEqual(status, 200)
        self._guard(claimed["claim_secret"])
        self.assertTrue(deferred.waiting.wait(5))

        conn = sqlite3.connect(self.store_path)
        try:
            conn.execute(
                "UPDATE pairing_offers SET device_label = ? WHERE pairing_id = ?",
                (sqlite3.Binary(b"bad label"), payload.pairing_id))
            conn.commit()
        finally:
            conn.close()
        deferred.resume.set()

        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(result, [1])
        self.assertEqual(len(answers.prompts), 1)
        self.assertEqual(
            self.store.pairing_state(payload.pairing_id), pairing.STATE_CLAIMED)
        self.assertIn("invalid data", terminal.text())
        self.assertNotIn("Traceback", terminal.text())
        self.assertEqual(self._count("paired_devices"), 0)

    def test_typed_corruption_at_approval_refuses_without_commit(self):
        class CorruptExpiryAtApprove:
            def __init__(self, store, store_path):
                self.store = store
                self.store_path = store_path

            def __getattr__(self, name):
                return getattr(self.store, name)

            def approve(self, pairing_id, grant_controls=False):
                conn = sqlite3.connect(self.store_path)
                try:
                    conn.execute(
                        "UPDATE pairing_offers SET expires_at = ?"
                        " WHERE pairing_id = ?",
                        ("not numeric", pairing_id))
                    conn.commit()
                finally:
                    conn.close()
                return self.store.approve(pairing_id, grant_controls)

        answers = Answers(["yes", ""])
        wrapper = CorruptExpiryAtApprove(
            pairing.PairingStore.open_existing(self.store_path), self.store_path)
        terminal, result, thread = self._start_pair(
            answers, store=wrapper, wait_seconds=2)
        self.assertTrue(terminal.wait_for(pairing.PAYLOAD_PREFIX))
        payload, status, claimed = self._claim(
            self._payload(terminal), label="Approval phone")
        self.assertEqual(status, 200)
        self._guard(claimed["claim_secret"])
        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(result, [1])
        self.assertEqual(
            self.store.pairing_state(payload.pairing_id), pairing.STATE_CLAIMED)
        self.assertIn("No phone was approved", terminal.text())
        self.assertNotIn("Traceback", terminal.text())
        self.assertEqual(self._count("paired_devices"), 0)

    def test_unconfirmed_cancel_is_reported_in_every_pair_exit_branch(self):
        cases = ("timeout", "wait interrupt", "owner declines",
                 "approval prompt interrupt", "changes prompt interrupt")
        for case in cases:
            with self.subTest(case=case):
                store = pairing.PairingStore.open_existing(self.store_path)
                scripted_answers = {
                    "changes prompt interrupt": ["yes"],
                }.get(case, [])
                answers = Answers(scripted_answers)
                ready = threading.Event()
                pairing_id = [None]
                advanced = []

                def corrupt_expiry():
                    conn = sqlite3.connect(self.store_path)
                    try:
                        conn.execute(
                            "UPDATE pairing_offers SET expires_at = ?"
                            " WHERE pairing_id = ?",
                            ("not numeric", pairing_id[0]))
                        conn.commit()
                    finally:
                        conn.close()

                def interrupt_wait(_):
                    ready.wait(5)
                    if case == "wait interrupt":
                        conn = sqlite3.connect(self.store_path)
                        try:
                            conn.execute(
                                "DELETE FROM pairing_offers WHERE pairing_id = ?",
                                (pairing_id[0],))
                            conn.commit()
                        finally:
                            conn.close()
                    raise KeyboardInterrupt

                def monotonic():
                    if case != "timeout":
                        return time.monotonic()
                    monotonic.calls += 1
                    if monotonic.calls == 1:
                        return 0.0
                    ready.wait(5)
                    corrupt_expiry()
                    return 1.0

                monotonic.calls = 0

                def input_with_store_change(prompt):
                    if case == "owner declines" and prompt.startswith("Approve"):
                        corrupt_expiry()
                        return "no"
                    if case == "approval prompt interrupt" and prompt.startswith(
                            "Approve"):
                        corrupt_expiry()
                        raise KeyboardInterrupt
                    if case == "changes prompt interrupt" and prompt.startswith(
                            "Also allow"):
                        advanced.append(store.approve(
                            pairing_id[0], grant_controls=False))
                        raise KeyboardInterrupt
                    return answers(prompt)

                wait_seconds = 0 if case == "timeout" else 2
                sleep_fn = interrupt_wait if case == "wait interrupt" else time.sleep
                terminal, result, thread = self._start_pair(
                    input_with_store_change, wait_seconds=wait_seconds,
                    sleep_fn=sleep_fn, store=store, monotonic=monotonic)
                self.assertTrue(terminal.wait_for(pairing.PAYLOAD_PREFIX))
                payload = pairing.decode_payload(self._payload(terminal))
                pairing_id[0] = payload.pairing_id
                if case not in ("timeout", "wait interrupt"):
                    _, status, _ = self._claim(self._payload(terminal))
                    self.assertEqual(status, 200)
                ready.set()
                thread.join(5)
                self.assertFalse(thread.is_alive())
                self.assertEqual(result, [1])
                self.assertIn("could not be confirmed closed", terminal.text())
                self.assertIn("may remain until its time limit ends",
                              terminal.text())
                expected_state = {
                    "timeout": pairing.STATE_OFFERED,
                    "wait interrupt": None,
                    "owner declines": pairing.STATE_CLAIMED,
                    "approval prompt interrupt": pairing.STATE_CLAIMED,
                    "changes prompt interrupt": pairing.STATE_APPROVED,
                }[case]
                self.assertEqual(
                    self.store.pairing_state(payload.pairing_id), expected_state)
                if case == "changes prompt interrupt":
                    self.assertEqual(advanced, [True])
                self.assertEqual(self._count("paired_devices"), 0)

                if case == "wait interrupt":
                    continue
                if case == "changes prompt interrupt":
                    conn = sqlite3.connect(self.store_path)
                    try:
                        conn.execute(
                            "DELETE FROM pairing_offers WHERE pairing_id = ?",
                            (payload.pairing_id,))
                        conn.commit()
                    finally:
                        conn.close()
                    continue
                conn = sqlite3.connect(self.store_path)
                try:
                    conn.execute(
                        "UPDATE pairing_offers SET expires_at = ?"
                        " WHERE pairing_id = ?",
                        (time.time() + 300, payload.pairing_id))
                    conn.commit()
                finally:
                    conn.close()
                self.assertTrue(store.reject(payload.pairing_id))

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
        self.assertTrue(
            pairing.PAYLOAD_PREFIX not in terminal.raw_text(),
            "The refused start displayed pairing text.")

    def test_fresh_start_after_expiry_opens_new_request(self):
        previous = self.store.create_offer()
        conn = sqlite3.connect(self.store_path)
        try:
            conn.execute(
                "UPDATE pairing_offers SET expires_at = ? WHERE pairing_id = ?",
                (time.time() - 1, previous.pairing_id))
            conn.commit()
        finally:
            conn.close()

        terminal = Terminal()
        result = cli.run_pair(
            pairing.PairingStore.open_existing(self.store_path),
            input_fn=Answers(),
            output=terminal,
            wait_seconds=0,
        )
        payload = pairing.decode_payload(self._payload(terminal))
        self.assertEqual(result, 0)
        self.assertNotEqual(payload.pairing_id, previous.pairing_id)
        self.assertEqual(
            self.store.pairing_state(previous.pairing_id), pairing.STATE_EXPIRED)
        self.assertEqual(
            self.store.pairing_state(payload.pairing_id), pairing.STATE_REJECTED)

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

    def test_qr_write_and_flush_failures_reset_fall_back_and_continue(self):
        class FailingQRTerminal(Terminal):
            def __init__(self, fail_stage):
                super().__init__()
                self.fail_stage = fail_stage
                self.failed_display = False
                self.qr_write_seen = False
                self.partial_qr_written = False

            def write(self, text):
                if text.startswith(cli.QR_PROMPT):
                    self.qr_write_seen = True
                    if self.fail_stage == "write" and not self.failed_display:
                        self.failed_display = True
                        partial = text[:len(cli.QR_PROMPT) + 24]
                        super().write(partial)
                        self.partial_qr_written = (
                            "\x1b[40m" in partial or "\x1b[107m" in partial)
                        raise OSError("synthetic terminal display failure")
                return super().write(text)

            def flush(self):
                if (self.fail_stage == "flush" and self.qr_write_seen
                        and not self.failed_display):
                    self.failed_display = True
                    self.partial_qr_written = any(
                        chunk.startswith(cli.QR_PROMPT)
                        and ("\x1b[40m" in chunk or "\x1b[107m" in chunk)
                        for chunk in self.chunks())
                    raise UnicodeError("synthetic terminal flush failure")
                return super().flush()

        for stage in ("write", "flush"):
            with self.subTest(stage=stage):
                terminal = FailingQRTerminal(stage)
                class RecordingStore:
                    def __init__(self, wrapped):
                        self.wrapped = wrapped
                        self.offer = None

                    def create_offer(self, *args, **kwargs):
                        self.offer = self.wrapped.create_offer(*args, **kwargs)
                        return self.offer

                    def __getattr__(self, name):
                        return getattr(self.wrapped, name)

                recording_store = RecordingStore(
                    pairing.PairingStore.open_existing(self.store_path))
                with mock.patch.object(
                        cli, "_supports_terminal_qr", return_value=True):
                    terminal, result, thread = self._start_pair(
                        Answers(["yes", ""]),
                        terminal=terminal,
                        terminal_dimensions=(500, 160),
                        store=recording_store,
                    )
                    fallback_text = self._typed_payload(terminal)
                    expected_text = pairing.encode_payload(
                        pairing.payload_for_offer(recording_store.offer, BASE_URL))
                    self.assertTrue(
                        fallback_text == expected_text,
                        "The typed fallback did not match the active offer.")
                    payload, status, claimed = self._claim(fallback_text)
                    self.assertEqual(status, 200)
                    thread.join(5)
                self.assertFalse(thread.is_alive())
                self.assertEqual(result, [0])
                transcript = terminal.text()
                self.assertTrue(
                    terminal.failed_display,
                    "The QR display failure was not exercised.")
                self.assertTrue(
                    terminal.partial_qr_written,
                    "The QR display failed before emitting image data.")
                chunks = terminal.chunks()
                qr_index = next(
                    (index for index, chunk in enumerate(chunks)
                     if chunk.startswith(cli.QR_PROMPT)), -1)
                recovery_index = next(
                    (index for index, chunk in enumerate(chunks)
                     if chunk == cli._QR_RESET + "\n"), -1)
                fallback_index = next(
                    (index for index, chunk in enumerate(chunks)
                     if "Enter this text on the phone:" in chunk), -1)
                self.assertTrue(
                    qr_index >= 0
                    and recovery_index > qr_index
                    and fallback_index > recovery_index,
                    "The interrupted QR was not reset onto a fresh line before fallback.")
                self.assertTrue(
                    "The QR code could not be shown." in transcript,
                    "The QR display failure did not select the text fallback.")
                self.assertTrue(
                    transcript.count("Enter this text on the phone:") == 1
                    and transcript.count("[pairing text redacted]") == 1,
                    "The text fallback was not written exactly once.")
                self.assertEqual(
                    self.store.pairing_state(payload.pairing_id),
                    pairing.STATE_APPROVED)
                status, collected = self._collect(
                    payload.pairing_id, claimed["claim_secret"])
                self.assertEqual(status, 200)
                self._guard(collected["credential"])

    def test_keyboard_interrupt_during_qr_display_and_recovery_closes_offer(self):
        class InterruptingQRTerminal(Terminal):
            def __init__(self, interrupt_stage):
                super().__init__()
                self.interrupt_stage = interrupt_stage
                self.qr_write_seen = False
                self.partial_qr_written = False
                self.recovery_write_count = 0
                self.recovery_flush_interrupted = False

            def write(self, text):
                if text.startswith(cli.QR_PROMPT):
                    self.qr_write_seen = True
                    if self.interrupt_stage in ("write", "recovery"):
                        partial = text[:len(cli.QR_PROMPT) + 24]
                        super().write(partial)
                        self.partial_qr_written = (
                            "\x1b[40m" in partial or "\x1b[107m" in partial)
                        if self.interrupt_stage == "write":
                            raise KeyboardInterrupt
                        raise OSError("synthetic terminal write failure")
                if text == cli._QR_RESET + "\n":
                    self.recovery_write_count += 1
                return super().write(text)

            def flush(self):
                if (self.interrupt_stage == "flush" and self.qr_write_seen
                        and not self.partial_qr_written):
                    self.partial_qr_written = any(
                        chunk.startswith(cli.QR_PROMPT)
                        and ("\x1b[40m" in chunk or "\x1b[107m" in chunk)
                        for chunk in self.chunks())
                    raise KeyboardInterrupt
                if (self.interrupt_stage == "recovery"
                        and self.recovery_write_count == 1
                        and not self.recovery_flush_interrupted):
                    self.recovery_flush_interrupted = True
                    raise KeyboardInterrupt
                return super().flush()

        for stage in ("generation", "write", "flush", "recovery"):
            with self.subTest(stage=stage):
                terminal = (Terminal() if stage == "generation"
                            else InterruptingQRTerminal(stage))
                patches = [
                    mock.patch.object(
                        cli, "_supports_terminal_qr", return_value=True),
                ]
                if stage == "generation":
                    patches.append(mock.patch.object(
                        cli, "_terminal_qr", side_effect=KeyboardInterrupt))
                with patches[0]:
                    if stage == "generation":
                        with patches[1]:
                            terminal, result, thread = self._start_pair(
                                Answers(), terminal=terminal,
                                terminal_dimensions=(500, 160))
                            thread.join(5)
                    else:
                        terminal, result, thread = self._start_pair(
                            Answers(), terminal=terminal,
                            terminal_dimensions=(500, 160))
                        thread.join(5)
                self.assertFalse(thread.is_alive())
                self.assertEqual(result, [0])
                conn = sqlite3.connect(self.store_path)
                try:
                    row = conn.execute(
                        "SELECT pairing_id, state FROM pairing_offers"
                        " ORDER BY rowid DESC LIMIT 1").fetchone()
                finally:
                    conn.close()
                self.assertIsNotNone(row)
                self.assertEqual(row[1], pairing.STATE_REJECTED)
                if stage != "generation":
                    chunks = terminal.chunks()
                    qr_index = next(
                        (index for index, chunk in enumerate(chunks)
                         if chunk.startswith(cli.QR_PROMPT)), -1)
                    reset_index = next(
                        (index for index, chunk in enumerate(chunks)
                         if chunk == cli._QR_RESET + "\n"), -1)
                    closed_index = next(
                        (index for index, chunk in enumerate(chunks)
                         if "Pairing canceled. The request was closed."
                         in chunk), -1)
                    self.assertTrue(
                        terminal.partial_qr_written,
                        "The interrupted QR did not emit partial image data.")
                    self.assertTrue(
                        qr_index >= 0 and reset_index > qr_index
                        and closed_index > reset_index,
                        "Display reset did not precede confirmed cancellation.")
                    if stage == "recovery":
                        self.assertTrue(
                            terminal.recovery_write_count == 2,
                            "The interrupted recovery reset was not retried.")
                self.assertTrue(
                    "Pairing canceled. The request was closed."
                    in terminal.text(),
                    "The interrupted request was not confirmed closed.")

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
            self.assertTrue(
                expected in text,
                "The device list omitted an expected safe field.")
        for forbidden in ("credential", "hash", "scope", "token", "handshake",
                          offer.code.reveal(),
                          claim.claim_secret.reveal(),
                          collected.credential.reveal(), stored_hash,
                          pairing._hash("credential", collected.credential.reveal())):
            self.assertFalse(
                forbidden.lower() in text.lower(),
                "The device list exposed pairing material.")

        before = self.store.device(collected.device_id)
        prompts = []
        unknown_output = Terminal()
        unknown_status = cli._revoke_device(
            self.store, "0" * pairing.ID_CHARS,
            lambda prompt: prompts.append(prompt), unknown_output)
        self.assertEqual(unknown_status, 1)
        self.assertTrue(
            "No phone matches" in unknown_output.text(),
            "Unknown-device feedback was missing.")
        self.assertEqual(prompts, [])
        self.assertTrue(
            self.store.device(collected.device_id) == before,
            "Unknown-device handling changed the stored device.")

        cancel_output = Terminal()
        with mock.patch.object(sys, "stdin", Terminal()):
            cancel_result = cli.main(
                ["revoke", collected.device_id],
                input_fn=lambda _: "no",
                output=cancel_output,
                environ={"BRIDGE_PAIRING_DB": self.store_path},
            )
        self.assertEqual(cancel_result, 0)
        self.assertTrue(
            "No change made." in cancel_output.text(),
            "Cancellation feedback was missing.")
        self.assertTrue(
            self.store.device(collected.device_id) == before,
            "Canceled revocation changed the stored device.")

        revoke_output = Terminal()
        with mock.patch.object(sys, "stdin", Terminal()):
            result = cli.main(
                ["revoke", collected.device_id],
                input_fn=lambda _: "yes",
                output=revoke_output,
                environ={"BRIDGE_PAIRING_DB": self.store_path},
            )
        self.assertEqual(result, 0)
        self.assertTrue(
            "Phone: Desk phone" in revoke_output.text(),
            "Revocation did not identify the selected phone.")
        self.assertTrue(
            "Desk phone is now turned off." in revoke_output.text(),
            "Revocation confirmation was missing.")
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

    def test_unicode_label_is_safe_in_pair_devices_and_revoke(self):
        answers = Answers(["yes", ""])
        terminal = AsciiTerminal()
        result = []

        def run_pair_ascii():
            result.append(cli.run_pair(
                pairing.PairingStore.open_existing(self.store_path),
                input_fn=answers,
                output=terminal,
                wait_seconds=2,
                poll_interval=0.01,
            ))

        thread = threading.Thread(target=run_pair_ascii)
        thread.start()
        self.assertTrue(terminal.wait_for(pairing.PAYLOAD_PREFIX))
        payload_text = self._payload(terminal)
        payload, status, claimed = self._claim(
            payload_text, label="Phone 📱")
        self.assertEqual(status, 200)
        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(result, [0])
        escaped_label = r"Phone \U0001f4f1"
        self.assertIn(escaped_label, terminal.text())

        status, collected = self._collect(payload.pairing_id, claimed["claim_secret"])
        self.assertEqual(status, 200)
        self._guard(collected["credential"])

        listing = AsciiTerminal()
        self.assertEqual(cli.main(
            ["devices"], output=listing,
            environ={"BRIDGE_PAIRING_DB": self.store_path}), 0)
        self.assertIn(escaped_label, listing.text())

        revoked = AsciiTerminal()
        with mock.patch.object(sys, "stdin", AsciiTerminal()):
            result = cli.main(
                ["revoke", collected["device_id"]],
                input_fn=lambda _: "yes",
                output=revoked,
                environ={"BRIDGE_PAIRING_DB": self.store_path},
            )
        self.assertEqual(result, 0)
        self.assertIn(escaped_label, revoked.text())
        self.assertEqual(self.store.device_status(collected["device_id"]),
                         pairing.DEVICE_REVOKED)

    def test_out_of_range_timestamp_does_not_partially_print_device_list(self):
        normal = self._seed_device("Earlier phone")
        invalid_time = self._seed_device("Later phone")
        conn = sqlite3.connect(self.store_path)
        try:
            conn.execute(
                "UPDATE paired_devices SET created_at = ? WHERE device_id = ?",
                (time.time() - 100, normal.device_id))
            conn.execute(
                "UPDATE paired_devices SET created_at = ? WHERE device_id = ?",
                (1e100, invalid_time.device_id))
            conn.commit()
        finally:
            conn.close()

        output = Terminal()
        result = cli.main(
            ["devices"], output=output,
            environ={"BRIDGE_PAIRING_DB": self.store_path})
        self.assertEqual(result, 1)
        self.assertIn("invalid device time", output.text())
        self.assertNotIn("Phone:", output.text())
        self.assertNotIn("Traceback", output.text())

    def test_missing_isatty_streams_fail_without_mutating_store(self):
        class WriteOnly:
            encoding = "ascii"

            def __init__(self):
                self.value = ""

            def write(self, text):
                self.value += text
                return len(text)

            def flush(self):
                return None

        before = self._count("pairing_offers")
        output = WriteOnly()
        with mock.patch.object(sys, "stdin", Terminal()):
            result = cli.main(
                ["pair"], input_fn=Answers(), output=output,
                environ={"BRIDGE_PAIRING_DB": self.store_path})
        self.assertEqual(result, 1)
        self.assertIn("interactive terminal", output.value)
        self.assertEqual(self._count("pairing_offers"), before)
        input_missing_output = Terminal()
        with mock.patch.object(sys, "stdin", None):
            self.assertEqual(cli.main(
                ["pair"], input_fn=Answers(), output=input_missing_output,
                environ={"BRIDGE_PAIRING_DB": self.store_path}), 1)
        self.assertIn("interactive terminal", input_missing_output.text())
        with mock.patch.object(sys, "stdout", None):
            self.assertEqual(cli.main(
                ["pair"], environ={"BRIDGE_PAIRING_DB": self.store_path}), 1)

        device = self._seed_device("Stream phone")
        before_status = self.store.device_status(device.device_id)
        output = WriteOnly()
        with mock.patch.object(sys, "stdin", Terminal()):
            result = cli.main(
                ["revoke", device.device_id], input_fn=lambda _: "yes",
                output=output, environ={"BRIDGE_PAIRING_DB": self.store_path})
        self.assertEqual(result, 1)
        self.assertIn("interactive terminal", output.value)
        self.assertEqual(self.store.device_status(device.device_id), before_status)

    def test_store_probe_matches_pairing_vs_device_commands(self):
        for variant in ("missing offers", "incomplete offers"):
            with self.subTest(variant=variant):
                path = os.path.join(
                    self.tempdir.name, variant.replace(" ", "-") + ".sqlite")
                store = pairing.PairingStore(path)
                device = self._seed_device(
                    f"{variant} phone", store=store)
                conn = sqlite3.connect(path)
                try:
                    conn.execute("DROP TABLE pairing_offers")
                    if variant == "incomplete offers":
                        conn.execute(
                            "CREATE TABLE pairing_offers (pairing_id TEXT)")
                    conn.commit()
                finally:
                    conn.close()

                prompts = []
                pair_output = Terminal()
                with mock.patch.object(sys, "stdin", Terminal()):
                    result = cli.main(
                        ["pair"],
                        input_fn=lambda prompt: prompts.append(prompt),
                        output=pair_output,
                        environ={"BRIDGE_PAIRING_DB": path},
                    )
                self.assertEqual(result, 1)
                self.assertEqual(prompts, [])
                self.assertIn("corrupt, incomplete, or unreadable",
                              pair_output.text())
                self.assertNotIn("Traceback", pair_output.text())
                status, record = store.lookup_credential(device.credential)
                self.assertEqual(status, pairing.DEVICE_ACTIVE)
                self.assertIsNotNone(record)

                listing = Terminal()
                self.assertEqual(cli.main(
                    ["devices"], output=listing,
                    environ={"BRIDGE_PAIRING_DB": path}), 0)
                self.assertIn(device.device_id, listing.text())
                self.assertIn(variant + " phone", listing.text())

                revoke_output = Terminal()
                with mock.patch.object(sys, "stdin", Terminal()):
                    result = cli.main(
                        ["revoke", device.device_id],
                        input_fn=lambda _: "yes",
                        output=revoke_output,
                        environ={"BRIDGE_PAIRING_DB": path},
                    )
                self.assertEqual(result, 0)
                self.assertEqual(
                    store.device_status(device.device_id),
                    pairing.DEVICE_REVOKED)
                self.assertIn("is now turned off", revoke_output.text())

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

        missing_parent = os.path.join(
            self.tempdir.name, "missing-parent", "..", "dotdot-target.sqlite")
        out = Terminal()
        self.assertEqual(cli.main(
            ["devices"], output=out,
            environ={"BRIDGE_PAIRING_DB": missing_parent}), 1)
        self.assertIn("missing", out.text().lower())
        self.assertNotIn("not a valid file location", out.text())
        out = Terminal()
        self.assertEqual(cli.main(
            ["init-store"], output=out,
            environ={"BRIDGE_PAIRING_DB": missing_parent}), 1)
        self.assertIn("missing", out.text().lower())
        self.assertFalse(os.path.exists(
            os.path.join(self.tempdir.name, "dotdot-target.sqlite")))
        self.assertFalse(any(
            name.startswith(".pairing-init-")
            for name in os.listdir(self.tempdir.name)))

        out = Terminal()
        self.assertEqual(cli.main(
            ["devices"], output=out,
            environ={"BRIDGE_PAIRING_DB": ":memory:"}), 1)
        self.assertIn("not a valid file location", out.text())
        self.assertNotIn("missing", out.text().lower())

        for command in (["devices"], ["init-store"]):
            out = Terminal()
            with mock.patch.object(
                    pairing, "_normalized_store_path",
                    side_effect=NotADirectoryError):
                self.assertEqual(cli.main(
                    command, output=out,
                    environ={"BRIDGE_PAIRING_DB": "fixture.sqlite"}), 1)
            self.assertIn("not a folder", out.text())
            self.assertNotIn("missing", out.text().lower())
            self.assertNotIn("Traceback", out.text())

        schema_less = os.path.join(self.tempdir.name, "schema-less.sqlite")
        sqlite3.connect(schema_less).close()
        with open(schema_less, "rb") as handle:
            schema_less_before = handle.read()
        prompts = []
        out = Terminal()
        with mock.patch.object(sys, "stdin", Terminal()):
            self.assertEqual(cli.main(
                ["pair"], input_fn=lambda prompt: prompts.append(prompt),
                output=out,
                environ={"BRIDGE_PAIRING_DB": schema_less}), 1)
        self.assertEqual(prompts, [])
        self.assertIn("corrupt, incomplete, or unreadable", out.text())
        self.assertNotIn("Traceback", out.text())
        with open(schema_less, "rb") as handle:
            self.assertEqual(handle.read(), schema_less_before)

        current_directory = os.getcwd()
        try:
            os.chdir(self.tempdir.name)
            self.assertFalse(os.path.lexists(":memory:"))
            out = Terminal()
            self.assertEqual(cli.main(
                ["init-store"], output=out,
                environ={"BRIDGE_PAIRING_DB": ":memory:"}), 1)
            self.assertIn("not a valid file location", out.text())
            self.assertFalse(os.path.lexists(":memory:"))
            self.assertFalse(any(
                name.startswith(".pairing-init-")
                for name in os.listdir(self.tempdir.name)))
        finally:
            os.chdir(current_directory)

        create_path = os.path.join(self.tempdir.name, "explicit.sqlite")
        out = Terminal()
        initialized_paths = []
        original_init = pairing.PairingStore.__init__

        def record_initialized_path(store, path, clock=None):
            initialized_paths.append(os.path.abspath(path))
            return original_init(store, path, clock)

        with mock.patch.object(
                pairing.PairingStore, "__init__", new=record_initialized_path):
            with mock.patch.object(
                    cli, "_publish_staged",
                    side_effect=cli._copy_staged_no_replace):
                self.assertEqual(cli.main(
                    ["init-store"], output=out,
                    environ={"BRIDGE_PAIRING_DB": create_path}), 0)
        self.assertTrue(os.path.isfile(create_path))
        self.assertNotIn(os.path.abspath(create_path), initialized_paths)
        self.assertEqual(
            out.text(), "Pairing storage is ready at the configured location.\n")
        self.assertNotIn(create_path, out.text())
        with open(create_path, "rb") as handle:
            original = handle.read()
        for suffix in ("-journal", "-wal", "-shm"):
            self.assertFalse(os.path.exists(create_path + suffix))
        self.assertFalse(any(
            name.startswith(".pairing-init-")
            for name in os.listdir(self.tempdir.name)))
        self.assertEqual(cli.main(
            ["init-store"], output=Terminal(),
            environ={"BRIDGE_PAIRING_DB": create_path}), 1)
        with open(create_path, "rb") as handle:
            self.assertEqual(handle.read(), original)

        preexisting = os.path.join(self.tempdir.name, "preexisting.sqlite")
        with open(preexisting, "wb") as handle:
            handle.write(b"synthetic existing bytes")
        out = Terminal()
        self.assertEqual(cli.main(
            ["init-store"], output=out,
            environ={"BRIDGE_PAIRING_DB": preexisting}), 1)
        self.assertIn("left unchanged", out.text())
        with open(preexisting, "rb") as handle:
            self.assertEqual(handle.read(), b"synthetic existing bytes")

        raced = os.path.join(self.tempdir.name, "raced.sqlite")
        publication_barrier = threading.Barrier(2)
        actual_publish = cli._publish_staged
        results = []
        outputs = [Terminal(), Terminal()]

        def synchronized_publish(staging_path, path):
            publication_barrier.wait(timeout=5)
            return actual_publish(staging_path, path)

        def initialize(index):
            results.append(cli.main(
                ["init-store"], output=outputs[index],
                environ={"BRIDGE_PAIRING_DB": raced}))

        with mock.patch.object(
                cli, "_publish_staged", side_effect=synchronized_publish):
            threads = [
                threading.Thread(target=initialize, args=(index,))
                for index in range(2)
            ]
            for thread in threads:
                thread.start()
            for thread in threads:
                thread.join(5)
                self.assertFalse(thread.is_alive())
        self.assertEqual(sorted(results), [0, 1])
        self.assertEqual(sum("Pairing storage is ready" in out.text()
                             for out in outputs), 1)
        self.assertEqual(sum("left unchanged" in out.text()
                             for out in outputs), 1)
        pairing.PairingStore.open_existing(raced).probe()
        self.assertFalse(any(
            name.startswith(".pairing-init-")
            for name in os.listdir(self.tempdir.name)))
        for suffix in ("-journal", "-wal", "-shm"):
            self.assertFalse(os.path.exists(raced + suffix))

        appeared = os.path.join(self.tempdir.name, "appeared.sqlite")
        appeared_bytes = b"synthetic concurrent store"
        actual_init = pairing.PairingStore.__init__

        def create_destination_before_schema(self, path, clock=None):
            if os.path.abspath(path) != os.path.abspath(appeared):
                with open(appeared, "xb") as handle:
                    handle.write(appeared_bytes)
            return actual_init(self, path, clock)

        out = Terminal()
        with mock.patch.object(
                pairing.PairingStore, "__init__",
                new=create_destination_before_schema):
            self.assertEqual(cli.main(
                ["init-store"], output=out,
                environ={"BRIDGE_PAIRING_DB": appeared}), 1)
        self.assertIn("left unchanged", out.text())
        self.assertNotIn("Pairing storage is ready", out.text())
        with open(appeared, "rb") as handle:
            self.assertEqual(handle.read(), appeared_bytes)
        self.assertFalse(any(
            name.startswith(".pairing-init-")
            or name.startswith("appeared.sqlite-")
            for name in os.listdir(self.tempdir.name)))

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
        self.assertEqual(cli.main(
            ["init-store"], output=out,
            environ={"BRIDGE_PAIRING_DB": folder}), 1)
        self.assertIn("folder", out.text().lower())
        out = Terminal()
        self.assertEqual(cli.main(
            ["devices"], output=out,
            environ={"BRIDGE_PAIRING_DB": folder + os.sep}), 1)
        self.assertIn("not a valid file location", out.text())

        out = Terminal()
        with mock.patch.object(cli, "pairing", None):
            self.assertEqual(cli.main(
                ["devices"], output=out,
                environ={"BRIDGE_PAIRING_DB": self.store_path}), 1)
        self.assertIn("Pairing support is unavailable", out.text())
        self.assertNotIn("Traceback", out.text())

    def test_init_store_refuses_existing_sidecars_unchanged(self):
        for suffix in ("-journal", "-wal", "-shm"):
            with self.subTest(suffix=suffix):
                destination = os.path.join(
                    self.tempdir.name, "orphan" + suffix.replace("-", "_")
                    + ".sqlite")
                sidecar = destination + suffix
                content = ("synthetic " + suffix).encode("ascii")
                with open(sidecar, "wb") as handle:
                    handle.write(content)
                before = set(os.listdir(self.tempdir.name))
                out = Terminal()

                result = cli.main(
                    ["init-store"], output=out,
                    environ={"BRIDGE_PAIRING_DB": destination})

                self.assertEqual(result, 1)
                self.assertIn("leftover pairing-storage file", out.text())
                self.assertNotIn("Pairing storage is ready", out.text())
                self.assertFalse(os.path.lexists(destination))
                with open(sidecar, "rb") as handle:
                    self.assertEqual(handle.read(), content)
                self.assertEqual(set(os.listdir(self.tempdir.name)), before)

        existing = os.path.join(self.tempdir.name, "already-present.sqlite")
        pairing.PairingStore(existing).probe()
        with open(existing, "rb") as handle:
            existing_bytes = handle.read()
        existing_sidecar = existing + "-wal"
        with open(existing_sidecar, "wb") as handle:
            handle.write(b"preserve existing sidecar")
        sidecar_bytes = b"preserve existing sidecar"
        out = Terminal()
        self.assertEqual(cli.main(
            ["init-store"], output=out,
            environ={"BRIDGE_PAIRING_DB": existing}), 1)
        self.assertIn("already exists", out.text())
        self.assertIn("left unchanged", out.text())
        self.assertNotIn("leftover pairing-storage file", out.text())
        with open(existing, "rb") as handle:
            self.assertEqual(handle.read(), existing_bytes)
        with open(existing_sidecar, "rb") as handle:
            self.assertEqual(handle.read(), sidecar_bytes)

    def test_store_paths_resolve_parent_but_refuse_final_symlinks(self):
        physical_parent = os.path.join(self.tempdir.name, "physical")
        linked_parent = os.path.join(self.tempdir.name, "linked")
        os.mkdir(physical_parent)
        try:
            os.symlink(physical_parent, linked_parent, target_is_directory=True)
        except (AttributeError, NotImplementedError, OSError):
            self.skipTest("Symlinks are unavailable in this fixture environment")

        resolved_physical_parent = os.path.realpath(physical_parent)
        if os.path is posixpath:
            nested_parent = os.path.join(resolved_physical_parent, "nested")
            os.mkdir(nested_parent)
            nested_link = os.path.join(self.tempdir.name, "nested-link")
            os.symlink(nested_parent, nested_link, target_is_directory=True)
            dotdot_destination = os.path.join(
                nested_link, "..", "through-link-parent.sqlite")
            resolved_dotdot = os.path.join(
                os.path.realpath(physical_parent), "through-link-parent.sqlite")
            self.assertEqual(
                pairing._normalized_store_path(dotdot_destination),
                resolved_dotdot)
            out = Terminal()
            self.assertEqual(cli.main(
                ["init-store"], output=out,
                environ={"BRIDGE_PAIRING_DB": dotdot_destination}), 0)
            pairing.PairingStore.open_existing(dotdot_destination).probe()
            self.assertTrue(os.path.isfile(resolved_dotdot))

        alias_destination = os.path.join(linked_parent, "normalized.sqlite")
        out = Terminal()
        self.assertEqual(cli.main(
            ["init-store"], output=out,
            environ={"BRIDGE_PAIRING_DB": alias_destination}), 0)
        resolved_destination = os.path.join(
            resolved_physical_parent, "normalized.sqlite")
        self.assertTrue(os.path.isfile(resolved_destination))
        store = pairing.PairingStore.open_existing(alias_destination)
        self.assertEqual(store._path, resolved_destination)
        store.probe()
        self.assertFalse(any(
            name.startswith(".pairing-init-")
            for name in os.listdir(physical_parent)))

        target = os.path.join(resolved_physical_parent, "target.sqlite")
        pairing.PairingStore(target).probe()
        target_store = pairing.PairingStore.open_existing(target)
        with open(target, "rb") as handle:
            target_before = handle.read()
        final_link = os.path.join(physical_parent, "final-link.sqlite")
        try:
            os.symlink(target, final_link)
        except (AttributeError, NotImplementedError, OSError):
            self.skipTest("File symlinks are unavailable in this fixture environment")

        with self.assertRaisesRegex(ValueError, "symbolic link"):
            pairing.PairingStore.open_existing(final_link)
        hop_dir = os.path.join(physical_parent, "hop")
        os.mkdir(hop_dir)
        hop_dotdot_link = os.path.join(
            hop_dir, os.pardir, "final-link.sqlite")
        with mock.patch.object(
                pairing, "_validate_windows_parent_components",
                wraps=pairing._validate_windows_parent_components) as validator:
            with self.assertRaisesRegex(ValueError, "symbolic link"):
                pairing.PairingStore.open_existing(hop_dotdot_link)
        if os.path is pairing.ntpath:
            validator.assert_called_once()
        else:
            validator.assert_not_called()
        with mock.patch.object(pairing.os, "name", "nt"):
            with mock.patch.object(pairing, "_windows_sqlite_uri") as formatter:
                with mock.patch.object(
                        pairing, "_validate_windows_parent_components") as validator:
                    with self.assertRaisesRegex(ValueError, "symbolic link"):
                        pairing._sqlite_uri(final_link, "ro")
            formatter.assert_not_called()
            validator.assert_not_called()
        moved_target = target + ".moved"
        os.rename(target, moved_target)
        try:
            os.symlink(moved_target, target)
            with self.assertRaises(ValueError):
                target_store.probe()
        finally:
            if os.path.lexists(target):
                os.unlink(target)
            os.rename(moved_target, target)

        out = Terminal()
        self.assertEqual(cli.main(
            ["devices"], output=out,
            environ={"BRIDGE_PAIRING_DB": final_link}), 1)
        self.assertIn("not a valid file location", out.text())
        self.assertNotIn("Traceback", out.text())
        out = Terminal()
        self.assertEqual(cli.main(
            ["init-store"], output=out,
            environ={"BRIDGE_PAIRING_DB": final_link}), 1)
        self.assertNotIn("Pairing storage is ready", out.text())
        with open(target, "rb") as handle:
            self.assertEqual(handle.read(), target_before)
        self.assertFalse(any(
            name.startswith(".pairing-init-")
            for name in os.listdir(physical_parent)))

    def test_windows_unsupported_locations_fail_before_store_access(self):
        invalid_paths = (
            r"C:\folder\pairing.sqlite:stream",
            r"C:",
            r"1:stream",
            r"7:\folder\pairing.sqlite",
            r"_:stream",
            r"\\server:bad\share\pairing.sqlite",
            r"\\server\share:bad\pairing.sqlite",
            r"\\server\share\folder:stream\pairing.sqlite",
            r"\\server?\share\pairing.sqlite",
            r"\\server\share?\pairing.sqlite",
            r"\\?\C:\folder.\pairing.sqlite",
            r"\\?\C:\folder \pairing.sqlite",
            r"\\?\UNC\server\share\pairing.sqlite.",
            r"\\?\C:\work\\pairing.sqlite",
            r"\\?\C:\work\\sub\pairing.sqlite",
            r"\\?\UNC\server\share\\pairing.sqlite",
        )
        real_stat = pairing.os.stat
        touched_windows_paths = []

        def guarded_stat(path, *args, **kwargs):
            if path.startswith(("C:", "1:", "7:", "_:", "\\\\")):
                touched_windows_paths.append(path)
                raise AssertionError("filesystem access happened")
            return real_stat(path, *args, **kwargs)

        with mock.patch.object(pairing.os, "path", pairing.ntpath):
            with mock.patch.object(
                    pairing.os, "stat", side_effect=guarded_stat):
                with self.assertRaisesRegex(ValueError, "must name a file"):
                    pairing._normalized_store_path(r"C:")
                for path in invalid_paths:
                    with self.subTest(path=path):
                        with self.assertRaises(ValueError):
                            pairing._normalized_store_path(path)
                        with self.assertRaises(ValueError):
                            pairing.PairingStore.open_existing(path)
                        for command in (["devices"], ["init-store"]):
                            output = Terminal()
                            self.assertEqual(cli.main(
                                command, output=output,
                                environ={"BRIDGE_PAIRING_DB": path}), 1)
                            self.assertIn(
                                "not a valid file location", output.text())
                            self.assertNotIn("Traceback", output.text())
        self.assertEqual(touched_windows_paths, [])

    def test_windows_multicomponent_collapse_reports_parent_error_plainly(self):
        cases = (
            (r"C:\work\existing-file\child\..\..\pairing.sqlite",
             r"C:\work\existing-file\child", FileNotFoundError,
             "missing"),
            (r"C:missing-parent\..\pairing.sqlite",
             r"C:\work\missing-parent", FileNotFoundError,
             "missing"),
        )
        real_stat = pairing.os.stat
        checked = []

        def windows_component_stat(candidate):
            checked.append(candidate)
            for _, target, error_type, _ in cases:
                if candidate == target:
                    raise error_type
            raise AssertionError("unexpected Windows component lookup")

        def guarded_stat(candidate, *args, **kwargs):
            if candidate.startswith("C:"):
                raise AssertionError("destination filesystem lookup happened")
            return real_stat(candidate, *args, **kwargs)

        real_validator = pairing._validate_windows_parent_components

        def validate_components(parent):
            return real_validator(
                parent, stat_func=windows_component_stat, cwd=r"C:\work")

        with mock.patch.object(pairing.os, "path", pairing.ntpath):
            with mock.patch.object(
                    pairing, "_validate_windows_parent_components",
                    side_effect=validate_components) as validator:
                with mock.patch.object(pairing.os, "stat", side_effect=guarded_stat):
                    for path, target, error_type, message in cases:
                        with self.subTest(path=path):
                            with self.assertRaises(error_type):
                                pairing.PairingStore.open_existing(path)
                            for command in (["devices"], ["init-store"]):
                                output = Terminal()
                                self.assertEqual(cli.main(
                                    command, output=output,
                                    environ={"BRIDGE_PAIRING_DB": path}), 1)
                                self.assertIn(message, output.text())
                                self.assertNotIn("Traceback", output.text())
        self.assertEqual(validator.call_count, 6)
        self.assertEqual(
            checked,
            [target for _, target, _, _ in cases for _ in range(3)])

    def test_copy_fallback_identity_check_rejects_path_change(self):
        source = os.path.join(self.tempdir.name, "copy-source.sqlite")
        destination = os.path.join(self.tempdir.name, "copy-destination.sqlite")
        replacement_path = os.path.join(self.tempdir.name, "replacement.sqlite")
        with open(source, "wb") as handle:
            handle.write(b"x" * 131072)
        replacement = b"synthetic replacement bytes"
        with open(replacement_path, "wb") as handle:
            handle.write(replacement)
        same_file = cli._same_file
        replaced = []

        def move_coexisting_replacement(path, identity):
            if path == destination and not replaced:
                if os.name == "posix":
                    os.replace(replacement_path, destination)
                replaced.append(True)
                if os.name != "posix":
                    return False
            return same_file(path, identity)

        with mock.patch.object(
                cli, "_same_file", new=move_coexisting_replacement):
            with self.assertRaises(cli.PairingCLIError) as raised:
                cli._copy_staged_no_replace(source, destination)

        self.assertIn("changed during setup", str(raised.exception))
        self.assertEqual(replaced, [True])
        if os.name == "posix":
            self.assertFalse(os.path.exists(replacement_path))
            with open(destination, "rb") as handle:
                self.assertEqual(handle.read(), replacement)
        else:
            self.assertFalse(os.path.exists(destination))
            with open(replacement_path, "rb") as handle:
                self.assertEqual(handle.read(), replacement)

    def test_post_publish_cleanup_failure_has_distinct_message(self):
        destination = os.path.join(self.tempdir.name, "cleanup.sqlite")
        remove_staging_files = cli._remove_staging_files
        cleanup_calls = []

        def fail_once_after_publication(staging_path):
            cleanup_calls.append(staging_path)
            if len(cleanup_calls) == 1:
                raise OSError("synthetic cleanup failure")
            return remove_staging_files(staging_path)

        out = Terminal()
        with mock.patch.object(
                cli, "_publish_staged",
                side_effect=cli._copy_staged_no_replace):
            with mock.patch.object(
                    cli, "_remove_staging_files",
                    new=fail_once_after_publication):
                result = cli.main(
                    ["init-store"], output=out,
                    environ={"BRIDGE_PAIRING_DB": destination})

        self.assertEqual(result, 1)
        self.assertIn("Pairing storage was created", out.text())
        self.assertIn("Do not retry initialization", out.text())
        self.assertNotIn("could not be created", out.text())
        self.assertTrue(os.path.isfile(destination))
        pairing.PairingStore.open_existing(destination).probe()
        self.assertGreaterEqual(len(cleanup_calls), 2)
        self.assertFalse(any(
            name.startswith(".pairing-init-")
            for name in os.listdir(self.tempdir.name)))

    def test_init_store_mid_schema_failure_leaves_no_files(self):
        destination = os.path.join(self.tempdir.name, "partial.sqlite")
        before = set(os.listdir(self.tempdir.name))

        def fail_during_schema(store, path, clock=None):
            store._init_common(path, clock, existing_only=False)
            conn = store._connect()
            try:
                conn.execute("CREATE TABLE partial_schema (value TEXT)")
                conn.commit()
            finally:
                conn.close()
            for suffix in ("-journal", "-wal", "-shm"):
                with open(path + suffix, "wb") as handle:
                    handle.write(b"synthetic sidecar")
            raise sqlite3.DatabaseError("synthetic mid-schema failure")

        out = Terminal()
        with mock.patch.object(
                pairing.PairingStore, "__init__", new=fail_during_schema):
            result = cli.main(
                ["init-store"], output=out,
                environ={"BRIDGE_PAIRING_DB": destination})
        self.assertEqual(result, 1)
        self.assertIn("could not be created", out.text())
        self.assertNotIn("Pairing storage is ready", out.text())
        self.assertFalse(os.path.exists(destination))
        self.assertEqual(set(os.listdir(self.tempdir.name)), before)

    def test_init_store_descriptor_stat_failure_preserves_replaced_empty_file(self):
        destination = os.path.join(self.tempdir.name, "stat-failure.sqlite")
        before = set(os.listdir(self.tempdir.name))
        out = Terminal()
        copy_publish = cli._copy_staged_no_replace
        create_exclusive = cli._create_exclusive

        def replace_with_empty_file(path):
            descriptor = create_exclusive(path)
            os.close(descriptor)
            os.unlink(path)
            with open(path, "xb"):
                pass
            return descriptor

        def fail_descriptor_stat(staging_path, path):
            with mock.patch.object(
                    cli, "_create_exclusive", new=replace_with_empty_file):
                return copy_publish(staging_path, path)

        def fail_fstat(staging_path, path):
            with mock.patch.object(
                    cli.os, "fstat",
                    side_effect=OSError("synthetic descriptor-stat failure")):
                return fail_descriptor_stat(staging_path, path)

        with mock.patch.object(
                cli, "_publish_staged",
                side_effect=fail_fstat):
            result = cli.main(
                ["init-store"], output=out,
                environ={"BRIDGE_PAIRING_DB": destination})

        self.assertEqual(result, 1)
        self.assertIn("cleanup could not be verified", out.text())
        self.assertNotIn("Pairing storage is ready", out.text())
        self.assertTrue(os.path.isfile(destination))
        with open(destination, "rb") as handle:
            self.assertEqual(handle.read(), b"")
        self.assertEqual(
            set(os.listdir(self.tempdir.name)),
            before | {os.path.basename(destination)})
        self.assertFalse(any(
            name.startswith(".pairing-init-")
            for name in os.listdir(self.tempdir.name)))
        for suffix in ("-journal", "-wal", "-shm"):
            self.assertFalse(os.path.exists(destination + suffix))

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

        unrelated_bad = self._seed_device("Unrelated broken phone")
        selected_bad = self._seed_device("Selected broken phone")
        healthy = self._seed_device("Healthy phone")
        conn = sqlite3.connect(self.store_path)
        try:
            conn.execute(
                "UPDATE paired_devices SET last_seen_at = ? WHERE device_id = ?",
                ("not numeric", unrelated_bad.device_id))
            conn.execute(
                "UPDATE paired_devices SET label = ? WHERE device_id = ?",
                (sqlite3.Binary(b"bad label"), selected_bad.device_id))
            conn.commit()
        finally:
            conn.close()

        healthy_output = Terminal()
        with mock.patch.object(sys, "stdin", Terminal()):
            healthy_result = cli.main(
                ["revoke", healthy.device_id], input_fn=lambda _: "yes",
                output=healthy_output,
                environ={"BRIDGE_PAIRING_DB": self.store_path})
        self.assertEqual(healthy_result, 0)
        self.assertIn("Healthy phone is now turned off", healthy_output.text())
        self.assertEqual(self.store.device_status(healthy.device_id),
                         pairing.DEVICE_REVOKED)

        out = Terminal()
        with mock.patch.object(sys, "stdin", Terminal()):
            result = cli.main(
                ["revoke", selected_bad.device_id], input_fn=lambda _: "yes",
                output=out, environ={"BRIDGE_PAIRING_DB": self.store_path})
        self.assertEqual(result, 1)
        self.assertEqual(self.store.device_status(selected_bad.device_id),
                         pairing.DEVICE_ACTIVE)
        self.assertIn("saved details are invalid", out.text())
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

        device = self._seed_device("Terminal phone")
        before = self.store.device(device.device_id)
        non_tty_output = Terminal()
        with mock.patch.object(sys, "stdin", io.StringIO("")):
            result = cli.main(
                ["revoke", device.device_id],
                input_fn=lambda _: "yes",
                output=non_tty_output,
                environ={"BRIDGE_PAIRING_DB": self.store_path},
            )
        self.assertEqual(result, 1)
        self.assertIn("interactive terminal", non_tty_output.text())
        self.assertEqual(self.store.device(device.device_id), before)

        cancel_output = Terminal()
        with mock.patch.object(sys, "stdin", Terminal()):
            result = cli.main(
                ["revoke", device.device_id],
                input_fn=lambda _: "no",
                output=cancel_output,
                environ={"BRIDGE_PAIRING_DB": self.store_path},
            )
        self.assertEqual(result, 0)
        self.assertIn("No change made.", cancel_output.text())
        self.assertEqual(self.store.device(device.device_id), before)

    def test_pair_pre_offer_cancel_and_revoke_interrupt_do_not_mutate(self):
        before_offers = self._count("pairing_offers")

        def interrupt(_):
            raise KeyboardInterrupt

        pair_output = Terminal()
        result = cli.run_pair(
            pairing.PairingStore.open_existing(self.store_path),
            input_fn=interrupt,
            output=pair_output,
        )
        self.assertEqual(result, 0)
        self.assertTrue(
            pairing.PAYLOAD_PREFIX not in pair_output.raw_text(),
            "The canceled start displayed pairing text.")
        self.assertIn("No phone was connected", pair_output.text())
        self.assertEqual(self._count("pairing_offers"), before_offers)

        device = self._seed_device("Interrupted revoke phone")
        before = self.store.device(device.device_id)
        revoke_output = Terminal()
        with mock.patch.object(sys, "stdin", Terminal()):
            result = cli.main(
                ["revoke", device.device_id],
                input_fn=interrupt,
                output=revoke_output,
                environ={"BRIDGE_PAIRING_DB": self.store_path},
            )
        self.assertEqual(result, 0)
        self.assertIn("No change made.", revoke_output.text())
        self.assertEqual(self.store.device(device.device_id), before)


if __name__ == "__main__":
    unittest.main(verbosity=2)
