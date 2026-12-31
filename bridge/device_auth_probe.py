#!/usr/bin/env python3
"""Fixture matrix for bridge device-credential auth (A2).

Standard library only. Spawns the real bridge.py against a throwaway
kanban.db, a stub `hermes` CLI, and a pairing store seeded strictly
through pairing.PairingStore APIs. Credentials are generated in memory
and never printed; assertions avoid echoing any credential or token.
"""

import http.client
import json
import os
import shutil
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import closing

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import pairing
import run_fixture_probe as fixture_support

LEGACY_TOKEN = "fixture-legacy-token-only"


def _free_port():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def _seed_device(store, label, grant_controls=False, revoke=False):
    offer = store.create_offer(
        requested_scope=pairing.SCOPE_CONTROLS if grant_controls else pairing.SCOPE_READ)
    claim = store.claim(offer.pairing_id, offer.code, label)
    if claim is None:
        raise RuntimeError("fixture claim failed")
    if not store.approve(offer.pairing_id, grant_controls=grant_controls):
        raise RuntimeError("fixture approve failed")
    collected = store.collect(offer.pairing_id, claim.claim_secret)
    if collected is None:
        raise RuntimeError("fixture collect failed")
    if revoke:
        store.revoke_device(collected.device_id)
    return collected


class _FixtureBridge:
    """Managed real bridge.py process on an ephemeral local port."""

    def __init__(self, tmp, pairing_db=None, script_path=None, extra_env=None):
        self.tmp = tmp
        self.port = _free_port()
        self.db, self.bin_dir, self.roots = fixture_support.make_fixture(tmp)
        self.dispatch_log = os.path.join(tmp, "dispatch-calls.log")
        self.push_db = os.path.join(tmp, "bridge-push.db")
        self.pairing_db = pairing_db
        self.script_path = script_path or os.path.join(HERE, "bridge.py")
        self.extra_env = dict(extra_env or {})
        self.proc = None
        self.output = ""

    def start(self):
        env = dict(os.environ)
        env["BRIDGE_PORT"] = str(self.port)
        env["BRIDGE_TOKEN"] = LEGACY_TOKEN
        env["BRIDGE_DB"] = self.db
        env["BRIDGE_PUSH_DB"] = self.push_db
        env["FIXTURE_DISPATCH_LOG"] = self.dispatch_log
        env.update(self.roots)
        env["PATH"] = self.bin_dir + os.pathsep + env.get("PATH", "")
        env.pop("BRIDGE_TAILNET_IP", None)
        if self.pairing_db is None:
            env.pop("BRIDGE_PAIRING_DB", None)
        else:
            env["BRIDGE_PAIRING_DB"] = self.pairing_db
        env.update(self.extra_env)
        self.proc = subprocess.Popen(
            [sys.executable, "-B", self.script_path],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        deadline = time.time() + 10
        while time.time() < deadline:
            if self.proc.poll() is not None:
                self.output = self.proc.stdout.read()
                raise RuntimeError("fixture bridge exited early")
            try:
                status, _, _ = self.request("GET", "/api/health")
                if status == 200:
                    return
            except OSError:
                time.sleep(0.05)
        self.stop()
        raise RuntimeError("fixture bridge did not become healthy")

    def stop(self):
        if self.proc is None:
            return
        self.proc.terminate()
        try:
            self.output, _ = self.proc.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.output, _ = self.proc.communicate(timeout=5)
        self.proc = None

    def request(self, method, path, headers=None, body=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            conn.putrequest(method, path)
            raw = b""
            if body is not None:
                raw = json.dumps(body).encode("utf-8")
                conn.putheader("Content-Type", "application/json")
                conn.putheader("Content-Length", str(len(raw)))
            elif method in ("POST", "PUT", "DELETE"):
                conn.putheader("Content-Length", "0")
            for key, value in (headers or ()):
                conn.putheader(key, value)
            conn.endheaders(raw)
            resp = conn.getresponse()
            data = resp.read()
            resp_headers = dict(resp.getheaders())
            return resp.status, resp_headers, data
        finally:
            conn.close()

    def stream_first_event(self, path, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            conn.putrequest("GET", path)
            for key, value in (headers or ()):
                conn.putheader(key, value)
            conn.endheaders()
            resp = conn.getresponse()
            if resp.status != 200:
                return resp.status, resp.read().decode("utf-8", "replace")
            lines = []
            for _ in range(10):
                line = resp.fp.readline().decode("utf-8", "replace")
                if not line:
                    break
                lines.append(line)
                if line == "\n":
                    break
            return resp.status, "".join(lines)
        finally:
            conn.close()

    def dispatch_calls(self):
        if not os.path.exists(self.dispatch_log):
            return 0
        with open(self.dispatch_log, encoding="utf-8") as handle:
            return sum(1 for line in handle if line.strip())


class DeviceAuthProbe(unittest.TestCase):
    def setUp(self):
        self.tempdir = tempfile.TemporaryDirectory(prefix="device-auth-fixture-")
        self.addCleanup(self.tempdir.cleanup)
        self.pairing_db = os.path.join(self.tempdir.name, "pairing.sqlite")
        self.store = pairing.PairingStore(self.pairing_db)
        self.read_dev = _seed_device(self.store, "Read phone", grant_controls=False)
        self.ctrl_dev = _seed_device(self.store, "Control phone", grant_controls=True)
        self.revoked_dev = _seed_device(
            self.store, "Revoked phone", grant_controls=True, revoke=True)
        self.secrets_to_guard = (
            self.read_dev.credential.reveal(),
            self.ctrl_dev.credential.reveal(),
            self.revoked_dev.credential.reveal(),
        )
        self.bridge = _FixtureBridge(self.tempdir.name, pairing_db=self.pairing_db)
        self.bridge.start()
        self.addCleanup(self._stop_and_check_logs, self.bridge)

    def _stop_and_check_logs(self, br):
        br.stop()
        for secret in self.secrets_to_guard:
            self.assertFalse(
                secret in br.output,
                "device credential leaked into bridge stdout/stderr")

    def _dev_hdr(self, device):
        return [("X-Device-Credential", device.credential.reveal())]

    def _legacy_hdr(self):
        return [("X-Bridge-Token", LEGACY_TOKEN)]

    def _assert_no_secret_in_body(self, data):
        text = data.decode("utf-8", "replace")
        for secret in self.secrets_to_guard:
            self.assertFalse(secret in text, "device credential echoed in response")

    # -- public and CORS -------------------------------------------------

    def test_public_routes_and_cors_header(self):
        status, headers, body = self.bridge.request("OPTIONS", "/api/board")
        self.assertEqual(status, 204)
        self.assertIn("X-Device-Credential", headers.get("Access-Control-Allow-Headers", ""))
        self.assertIn("X-Bridge-Token", headers.get("Access-Control-Allow-Headers", ""))
        for hdrs in ((), self._dev_hdr(self.revoked_dev), [("X-Device-Credential", "bad")]):
            st, _, data = self.bridge.request("GET", "/api/health", headers=hdrs)
            self.assertEqual(st, 200)
            self._assert_no_secret_in_body(data)

    # -- every read route ------------------------------------------------

    def test_all_read_routes_allow_read_and_controls_devices(self):
        # Discover a real output id from the fixture store so both output
        # content and provenance return 200 (not 404).
        st, _, out_raw = self.bridge.request(
            "GET", "/api/task/t_seed0001/outputs", headers=self._legacy_hdr())
        self.assertEqual(st, 200)
        outputs = json.loads(out_raw.decode("utf-8"))["outputs"]
        output_id = next(item["id"] for item in outputs if item.get("available"))
        read_paths = (
            "/api/board",
            "/api/agents",
            "/api/events",
            "/api/outputs",
            "/api/pressure",
            "/api/addons",
            "/api/spine/snapshot",
            "/api/spine/events?after=0",
            "/api/task/t_seed0001",
            "/api/task/t_seed0001/runs",
            "/api/task/t_seed0001/events",
            "/api/task/t_seed0001/comments",
            "/api/task/t_seed0001/outputs",
            f"/api/task/t_seed0001/outputs/{output_id}",
            f"/api/task/t_seed0001/outputs/{output_id}/provenance",
        )
        for device in (self.read_dev, self.ctrl_dev):
            for path in read_paths:
                with self.subTest(scope=device.scope, path=path):
                    status, _, data = self.bridge.request(
                        "GET", path, headers=self._dev_hdr(device))
                    self.assertEqual(status, 200)
                    self._assert_no_secret_in_body(data)
            status, chunk = self.bridge.stream_first_event(
                "/api/spine/stream", headers=self._dev_hdr(device))
            self.assertEqual(status, 200)
            self.assertIn("event: hello", chunk)

    # -- every write/controls route --------------------------------------

    def test_every_write_route_denies_read_and_allows_controls(self):
        # Seed a running task so /stop exercises a real running-task flow.
        con = sqlite3.connect(self.bridge.db)
        try:
            now = int(time.time())
            con.execute(
                "INSERT INTO tasks (id, title, assignee, status, tenant, created_at)"
                " VALUES ('t_run', 'Running fixture', 'alpha', 'running', 'default', ?)",
                (now,))
            con.execute(
                "INSERT INTO task_runs (task_id, profile, outcome, status, started_at)"
                " VALUES ('t_run', 'default', NULL, 'running', ?)",
                (now,))
            con.commit()
        finally:
            con.close()

        writes = (
            ("/api/dispatch", {}),
            ("/api/tasks", {"title": "Created by controls", "assignee": "alpha",
                            "idempotency_key": "dev-auth-create-1"}),
            ("/api/tasks/t_seed0001/comment", {"text": "device comment"}),
            ("/api/tasks/t_seed0001/block", {"reason": "device hold"}),
            ("/api/tasks/t_seed0001/unblock", {}),
            ("/api/tasks/t_seed0001/assign", {"assignee": "beta"}),
            ("/api/tasks/t_seed0001/archive", {}),
            ("/api/tasks/t_run/stop", {}),
        )
        # 1. Read-scoped device gets 403 on every write route with zero side effects.
        dispatches_before = self.bridge.dispatch_calls()
        con = sqlite3.connect(self.bridge.db)
        try:
            tasks_before = con.execute("SELECT COUNT(*) FROM tasks").fetchone()[0]
            comments_before = con.execute("SELECT COUNT(*) FROM task_comments").fetchone()[0]
            seed_before = con.execute(
                "SELECT status, assignee FROM tasks WHERE id = 't_seed0001'").fetchone()
            run_before = con.execute(
                "SELECT status FROM tasks WHERE id = 't_run'").fetchone()[0]
        finally:
            con.close()

        review_answers = tuple(
            (f"/api/tasks/t_seed0001/{verb}", {"text": "device answer"})
            for verb in ("approve", "send-back"))
        for path, body in writes + review_answers:
            with self.subTest(role="read", path=path):
                status, _, data = self.bridge.request(
                    "POST", path, headers=self._dev_hdr(self.read_dev), body=body)
                self.assertEqual(status, 403)
                self._assert_no_secret_in_body(data)
        self.assertEqual(self.bridge.dispatch_calls(), dispatches_before)
        con = sqlite3.connect(self.bridge.db)
        try:
            self.assertEqual(con.execute("SELECT COUNT(*) FROM tasks").fetchone()[0], tasks_before)
            self.assertEqual(con.execute("SELECT COUNT(*) FROM task_comments").fetchone()[0], comments_before)
            self.assertEqual(
                con.execute("SELECT status, assignee FROM tasks WHERE id = 't_seed0001'").fetchone(),
                seed_before)
            self.assertEqual(
                con.execute("SELECT status FROM tasks WHERE id = 't_run'").fetchone()[0],
                run_before)
        finally:
            con.close()

        # 2. Controls-scoped device passes auth, returns ok:true, and applies real state changes.
        created_id = None
        for path, body in writes:
            with self.subTest(role="controls", path=path):
                status, _, data = self.bridge.request(
                    "POST", path, headers=self._dev_hdr(self.ctrl_dev), body=body)
                self.assertIn(status, (200, 201))
                self._assert_no_secret_in_body(data)
                parsed = json.loads(data.decode("utf-8"))
                self.assertTrue(parsed.get("ok"), f"{path} did not return ok:true")
                if path == "/api/tasks":
                    created_id = parsed.get("task_id")
                    self.assertTrue(bool(created_id))
        self.assertEqual(self.bridge.dispatch_calls(), dispatches_before + 1)
        con = sqlite3.connect(self.bridge.db)
        try:
            self.assertIsNotNone(
                con.execute("SELECT id FROM tasks WHERE id = ?", (created_id,)).fetchone())
            self.assertIsNotNone(
                con.execute(
                    "SELECT id FROM task_comments WHERE task_id = 't_seed0001' AND body = 'device comment'"
                ).fetchone())
            seed_after = con.execute(
                "SELECT status, assignee FROM tasks WHERE id = 't_seed0001'").fetchone()
            self.assertEqual(seed_after, ("archived", "beta"))
            run_after = con.execute(
                "SELECT status FROM tasks WHERE id = 't_run'").fetchone()[0]
            self.assertEqual(run_after, "blocked")
        finally:
            con.close()

    # -- revoked, unknown, malformed, duplicate, no fallback -------------

    def test_revoked_unknown_malformed_and_no_legacy_fallback(self):
        bad_headers = (
            [("X-Device-Credential", self.revoked_dev.credential.reveal())],
            [("X-Device-Credential", "A" * 43)],
            [("X-Device-Credential", "")],
            [("X-Device-Credential", "short")],
            [("X-Device-Credential", "A" * 5000)],
            [("X-Device-Credential", self.read_dev.credential.reveal()),
             ("X-Device-Credential", self.ctrl_dev.credential.reveal())],
            # Header governs: even with a valid legacy token alongside, must not fall back.
            [("X-Device-Credential", self.revoked_dev.credential.reveal()),
             ("X-Bridge-Token", LEGACY_TOKEN)],
            [("X-Device-Credential", "A" * 43),
             ("X-Bridge-Token", LEGACY_TOKEN)],
        )
        for index, hdrs in enumerate(bad_headers):
            for method, path in (("GET", "/api/board"), ("POST", "/api/dispatch")):
                with self.subTest(case=index, method=method, path=path):
                    status, _, data = self.bridge.request(method, path, headers=hdrs)
                    self.assertEqual(status, 401)
                    self._assert_no_secret_in_body(data)

        # Read device + valid legacy token on controls/legacy-only route still gets 403.
        both = self._dev_hdr(self.read_dev) + self._legacy_hdr()
        for method, path in (("POST", "/api/dispatch"), ("GET", "/"), ("GET", "/api/push/status")):
            status, _, data = self.bridge.request(method, path, headers=both)
            self.assertEqual(status, 403)
            self._assert_no_secret_in_body(data)

    # -- query-form refusal ----------------------------------------------

    def test_query_form_credentials_never_authenticate_and_mixed_is_refused(self):
        cred = self.ctrl_dev.credential.reveal()
        # Use a dedicated bridge instance so we can assert its logs contain
        # no got_len for any query-form credential attempt.
        with tempfile.TemporaryDirectory(prefix="dev-auth-query-") as d:
            br = _FixtureBridge(d, pairing_db=self.pairing_db)
            br.start()
            try:
                for path, expected in (
                    (f"/api/board?token={cred}", 401),
                    (f"/api/board?TOKEN={cred}", 401),
                    (f"/api/board?credential={cred}", 401),
                    (f"/api/board?Credential={cred}", 401),
                    (f"/api/board?device_credential={cred}", 401),
                    (f"/api/board?Device_Credential={cred}", 401),
                    (f"/api/spine/snapshot?token={cred}", 400),
                    (f"/api/pressure?token={cred}", 400),
                ):
                    status, _, data = br.request("GET", path)
                    self.assertEqual(status, expected)
                    self._assert_no_secret_in_body(data)

                # Header + any token/credential query param (case-insensitive) is refused with 400.
                for suffix in (
                    f"?token={LEGACY_TOKEN}",
                    "?token=",
                    f"?TOKEN={LEGACY_TOKEN}",
                    "?TOKEN=",
                    f"?Token={LEGACY_TOKEN}",
                    f"?credential={cred}",
                    "?credential=",
                    f"?CREDENTIAL={cred}",
                    f"?device_credential={cred}",
                    "?device_credential=",
                    f"?Device_Credential={cred}",
                ):
                    for method, base in (("GET", "/api/board"), ("POST", "/api/dispatch"),
                                         ("PUT", "/api/push/subscription")):
                        status, _, data = br.request(
                            method, base + suffix, headers=self._dev_hdr(self.ctrl_dev))
                        self.assertEqual(status, 400)
                        self._assert_no_secret_in_body(data)
            finally:
                self._stop_and_check_logs(br)
            self.assertFalse(
                "got_len=" in br.output,
                "query-form credential attempt logged got_len")

    # -- legacy-only routes ----------------------------------------------

    def test_browser_push_routes_are_legacy_only(self):
        legacy_only = (
            ("GET", "/api/push/key", None),
            ("GET", "/api/push/status", None),
            ("POST", "/api/push/subscribe", {"endpoint": "https://push.example.test/1",
                                             "keys": {"p256dh": "k", "auth": "a"}}),
            ("POST", "/api/push/unsubscribe", {"endpoint": "https://push.example.test/1"}),
        )
        for device in (self.read_dev, self.ctrl_dev):
            for method, path, body in legacy_only:
                with self.subTest(scope=device.scope, method=method, path=path):
                    status, _, data = self.bridge.request(
                        method, path, headers=self._dev_hdr(device), body=body)
                    self.assertEqual(status, 403)
                    self._assert_no_secret_in_body(data)
        # Legacy token still reaches them (not 401/403).
        for method, path, body in legacy_only:
            status, _, _ = self.bridge.request(
                method, path, headers=self._legacy_hdr(), body=body)
            self.assertNotIn(status, (401, 403))

    def test_paired_devices_set_their_own_notifications(self):
        phone = {"device_token": "c3" * 32, "platform": "ios",
                 "topic": "com.fixture.missioncontrol"}
        body = {**phone, "show_task_names": False, "preferences": {
            "finished": True, "stuck": True, "needs_approval": True,
            "failed": True, "time_sensitive_approval": False}}
        def owners():
            with closing(sqlite3.connect(self.bridge.push_db)) as con:
                return [row[0] for row in con.execute(
                    "SELECT device_id FROM native_push_subscriptions"
                    " WHERE device_token = ?", (phone["device_token"],))]

        for device in (self.read_dev, self.ctrl_dev):
            with self.subTest(scope=device.scope):
                status, _, data = self.bridge.request(
                    "PUT", "/api/push/subscription",
                    headers=self._dev_hdr(device), body=body)
                self.assertEqual(status, 200)
                self.assertEqual(json.loads(data),
                                 {"registered": True, "sending": False})
                self.assertEqual(owners(), [device.device_id])
        status, _, _ = self.bridge.request(
            "DELETE", "/api/push/subscription",
            headers=self._dev_hdr(self.read_dev), body=phone)
        self.assertEqual(status, 200)
        self.assertEqual(owners(), [])

    # -- secret-safe logs -------------------------------------------------

    def test_logs_say_nothing_about_token_lengths(self):
        with tempfile.TemporaryDirectory(prefix="dev-auth-logs-") as d:
            br = _FixtureBridge(d, pairing_db=self.pairing_db)
            br.start()
            try:
                for hdrs in (None, [("X-Bridge-Token", "wrong")],
                             [("X-Bridge-Token", LEGACY_TOKEN + "x")]):
                    status, _, _ = br.request("GET", "/api/board", headers=hdrs)
                    self.assertEqual(status, 401)
            finally:
                self._stop_and_check_logs(br)
            self.assertIn("AUTH FAIL", br.output)
            for leak in ("got_len", "want_len", "token_len", "_len=",
                         LEGACY_TOKEN):
                self.assertNotIn(leak, br.output)

    # -- origin allowlist --------------------------------------------------

    def test_allowed_origins_names_only_listed_origins(self):
        listed = "https://app.example.test"
        with tempfile.TemporaryDirectory(prefix="dev-auth-origin-") as d:
            br = _FixtureBridge(
                d, pairing_db=self.pairing_db,
                extra_env={"BRIDGE_ALLOWED_ORIGINS":
                           f" {listed} , https://two.example.test/ "})
            br.start()
            try:
                for method, path in (("GET", "/api/health"),
                                     ("OPTIONS", "/api/board"),
                                     ("GET", "/api/board")):
                    for origin, expected in (
                            (listed, listed),
                            ("https://two.example.test", "https://two.example.test"),
                            ("https://evil.example.test", None),
                            (listed + ".evil.example.test", None),
                            ("null", None),
                            (None, None)):
                        with self.subTest(method=method, path=path, origin=origin):
                            hdrs = list(self._legacy_hdr())
                            if origin is not None:
                                hdrs.append(("Origin", origin))
                            _, resp_headers, _ = br.request(
                                method, path, headers=hdrs)
                            self.assertEqual(
                                resp_headers.get("Access-Control-Allow-Origin"),
                                expected)
                            self.assertEqual(resp_headers.get("Vary"), "Origin")
            finally:
                self._stop_and_check_logs(br)

    def test_malformed_allowlist_entries_allow_nothing(self):
        # Entries that are not plain origins are dropped. A list left with
        # no usable entry must not fall back to the wildcard.
        with tempfile.TemporaryDirectory(prefix="dev-auth-origin-bad-") as d:
            br = _FixtureBridge(
                d, pairing_db=self.pairing_db,
                extra_env={"BRIDGE_ALLOWED_ORIGINS":
                           "*, https://a.example.test/path, javascript:alert(1),"
                           " https://a.example.test x-injected: 1"})
            br.start()
            try:
                for origin in ("*", "https://a.example.test/path",
                               "https://a.example.test", "javascript:alert(1)",
                               "https://a.example.test x-injected: 1", None):
                    with self.subTest(origin=origin):
                        hdrs = [("Origin", origin)] if origin is not None else None
                        _, resp_headers, _ = br.request(
                            "GET", "/api/health", headers=hdrs)
                        self.assertIsNone(
                            resp_headers.get("Access-Control-Allow-Origin"))
                        self.assertIsNone(resp_headers.get("x-injected"))
            finally:
                self._stop_and_check_logs(br)

    def test_unset_allowlist_keeps_any_origin(self):
        _, resp_headers, _ = self.bridge.request(
            "GET", "/api/health", headers=[("Origin", "https://any.example.test")])
        self.assertEqual(resp_headers.get("Access-Control-Allow-Origin"), "*")

    # -- the Hermes command is started directly, never through a shell ----

    def test_dispatch_starts_the_resolved_file_without_a_shell(self):
        with tempfile.TemporaryDirectory(prefix="dev-auth-shell-") as d:
            br = _FixtureBridge(d, pairing_db=self.pairing_db)
            # A path a shell would split and execute part of: if the bridge
            # built a command line, "touch" would create the marker file.
            marker = os.path.join(d, "shell-was-used")
            br.extra_env["FIXTURE_SHELL_MARKER"] = marker
            odd_dir = os.path.join(d, 'bin dir; touch "$FIXTURE_SHELL_MARKER" #')
            os.mkdir(odd_dir)
            odd_stub = os.path.join(odd_dir, "hermes")
            shutil.copy(os.path.join(br.bin_dir, "hermes"), odd_stub)
            os.chmod(odd_stub, 0o755)
            br.extra_env["BRIDGE_HERMES_BIN"] = odd_stub
            br.start()
            try:
                status, _, data = br.request(
                    "POST", "/api/dispatch", headers=self._legacy_hdr())
                self.assertEqual(status, 200)
                self.assertIs(json.loads(data).get("ok"), True)
                self.assertEqual(br.dispatch_calls(), 1)
                status, _, data = br.request(
                    "POST", "/api/dispatch",
                    headers=self._legacy_hdr() + [("Idempotency-Key", "k" * 32)])
                self.assertEqual(status, 200)
                self.assertEqual(br.dispatch_calls(), 2)
            finally:
                self._stop_and_check_logs(br)
            self.assertFalse(os.path.exists(marker))

    def test_missing_hermes_command_is_reported_not_guessed(self):
        with tempfile.TemporaryDirectory(prefix="dev-auth-nohermes-") as d:
            br = _FixtureBridge(
                d, pairing_db=self.pairing_db,
                extra_env={"BRIDGE_HERMES_BIN": os.path.join(d, "absent", "hermes")})
            br.start()
            try:
                status, _, data = br.request(
                    "POST", "/api/dispatch", headers=self._legacy_hdr())
                self.assertEqual(status, 500)
                body = json.loads(data)
                self.assertIs(body.get("ok"), False)
                self.assertIn("hermes", body.get("error", ""))
                self.assertEqual(br.dispatch_calls(), 0)
            finally:
                self._stop_and_check_logs(br)

    # -- the Phase 0 HTML page is gone ----------------------------------

    def test_root_page_is_removed_for_every_credential(self):
        status, _, data = self.bridge.request("GET", "/")
        self.assertEqual(status, 401)
        self._assert_no_secret_in_body(data)
        status, _, data = self.bridge.request(
            "GET", "/", headers=self._legacy_hdr())
        self.assertEqual(status, 404)
        self.assertNotIn(b"<html", data.lower())
        for device in (self.read_dev, self.ctrl_dev):
            status, _, data = self.bridge.request(
                "GET", "/", headers=self._dev_hdr(device))
            self.assertEqual(status, 403)
            self._assert_no_secret_in_body(data)

    # -- unknown routes default-deny -------------------------------------

    def test_unknown_routes_and_methods_fail_closed_for_devices(self):
        unknown = (
            ("GET", "/api/does-not-exist"),
            ("GET", "/api/spine/does-not-exist"),
            ("GET", "/api/task/t_seed0001/unknown"),
            ("GET", "/api/task/t_seed0001/outputs/a/b/provenance"),
            ("POST", "/api/does-not-exist"),
            ("POST", "/api/board"),
            ("PUT", "/api/does-not-exist"),
            ("DELETE", "/api/does-not-exist"),
        )
        for method, path in unknown:
            for device in (self.read_dev, self.ctrl_dev):
                status, _, _ = self.bridge.request(
                    method, path, headers=self._dev_hdr(device))
                self.assertEqual(status, 403)
            # Revoked device gets 401 before route classification.
            status, _, _ = self.bridge.request(
                method, path, headers=self._dev_hdr(self.revoked_dev))
            self.assertEqual(status, 401)
            # Legacy token keeps existing 404 behavior.
            status, _, _ = self.bridge.request(
                method, path, headers=self._legacy_hdr())
            self.assertEqual(status, 404)

        # Unsupported HTTP methods fail closed with 501 before any handler runs.
        for hdrs in (self._dev_hdr(self.ctrl_dev), self._dev_hdr(self.revoked_dev), self._legacy_hdr()):
            status, _, _ = self.bridge.request("PATCH", "/api/board", headers=hdrs)
            self.assertEqual(status, 501)

    # -- legacy shared token: header only, on every route ----------------

    def test_legacy_token_authenticates_by_header_only(self):
        # A correct token in the URL no longer authenticates anywhere, and
        # the dispatcher is not run for such a request.
        before = self.bridge.dispatch_calls()
        for method, path in (("GET", "/api/board"), ("GET", "/api/agents"),
                             ("GET", "/api/events"), ("GET", "/api/outputs"),
                             ("GET", "/api/task/t_seed0001"),
                             ("GET", "/api/push/status"),
                             ("POST", "/api/dispatch"), ("POST", "/api/tasks")):
            for name in ("token", "TOKEN", "Token"):
                with self.subTest(method=method, path=path, name=name):
                    st, _, data = self.bridge.request(
                        method, f"{path}?{name}={LEGACY_TOKEN}")
                    self.assertEqual(st, 401)
                    self.assertNotIn(b"tasks", data)
        self.assertEqual(self.bridge.dispatch_calls(), before)
        # The same token in the header still works.
        st, _, _ = self.bridge.request(
            "GET", "/api/board", headers=self._legacy_hdr())
        self.assertEqual(st, 200)
        st, _, _ = self.bridge.request(
            "POST", "/api/dispatch", headers=self._legacy_hdr())
        self.assertEqual(st, 200)
        self.assertEqual(self.bridge.dispatch_calls(), before + 1)
        # Routes that were already header-only still return 400 on ?token=
        # and 200/400 on header.
        for method, path in (
            ("GET", "/api/spine/snapshot"),
            ("GET", "/api/pressure"),
            ("GET", "/api/addons"),
            ("GET", "/api/task/t_seed0001/outputs/report.txt/provenance"),
            ("PUT", "/api/push/subscription"),
            ("DELETE", "/api/push/subscription"),
        ):
            st, _, _ = self.bridge.request(method, f"{path}?token={LEGACY_TOKEN}")
            self.assertEqual(st, 400)
            st, _, _ = self.bridge.request(method, path, headers=self._legacy_hdr())
            self.assertNotIn(st, (401, 403))

    # -- last-seen updates -----------------------------------------------

    def test_last_seen_updates_on_authorized_request_only(self):
        before = self.store.device(self.read_dev.device_id).last_seen_at
        time.sleep(0.05)
        # Forbidden request does not update last_seen_at.
        st, _, _ = self.bridge.request(
            "POST", "/api/dispatch", headers=self._dev_hdr(self.read_dev))
        self.assertEqual(st, 403)
        after_403 = self.store.device(self.read_dev.device_id).last_seen_at
        self.assertEqual(after_403, before)
        # Authorized request advances last_seen_at.
        time.sleep(0.05)
        st, _, _ = self.bridge.request(
            "GET", "/api/board", headers=self._dev_hdr(self.read_dev))
        self.assertEqual(st, 200)
        after_200 = self.store.device(self.read_dev.device_id).last_seen_at
        self.assertGreater(after_200, before)

    # -- store unset / absent / corrupt / read-only ----------------------

    def test_store_unset_absent_corrupt_and_readonly(self):
        # 1. Unset BRIDGE_PAIRING_DB
        with tempfile.TemporaryDirectory(prefix="dev-auth-unset-") as d:
            br = _FixtureBridge(d, pairing_db=None)
            br.start()
            try:
                st, _, _ = br.request("GET", "/api/board", headers=self._dev_hdr(self.read_dev))
                self.assertEqual(st, 401)
                st, _, _ = br.request("GET", "/api/board", headers=self._legacy_hdr())
                self.assertEqual(st, 200)
                st, _, _ = br.request("GET", "/api/health")
                self.assertEqual(st, 200)
            finally:
                self._stop_and_check_logs(br)

        # 2. Absent file path — must never be created implicitly.
        with tempfile.TemporaryDirectory(prefix="dev-auth-absent-") as d:
            missing = os.path.join(d, "never-created.sqlite")
            br = _FixtureBridge(d, pairing_db=missing)
            br.start()
            try:
                st, _, _ = br.request("GET", "/api/board", headers=self._dev_hdr(self.read_dev))
                self.assertEqual(st, 401)
                self.assertFalse(os.path.exists(missing))
                st, _, _ = br.request("GET", "/api/board", headers=self._legacy_hdr())
                self.assertEqual(st, 200)
                st, _, _ = br.request("GET", "/api/health")
                self.assertEqual(st, 200)
            finally:
                self._stop_and_check_logs(br)

        # 3. Corrupt store file — fails closed 401, file untouched, legacy works.
        with tempfile.TemporaryDirectory(prefix="dev-auth-corrupt-") as d:
            corrupt = os.path.join(d, "corrupt.sqlite")
            with open(corrupt, "wb") as handle:
                handle.write(b"not a sqlite file")
            br = _FixtureBridge(d, pairing_db=corrupt)
            br.start()
            try:
                st, _, _ = br.request("GET", "/api/board", headers=self._dev_hdr(self.read_dev))
                self.assertEqual(st, 401)
                st, _, _ = br.request("GET", "/api/board", headers=self._legacy_hdr())
                self.assertEqual(st, 200)
                st, _, _ = br.request("GET", "/api/health")
                self.assertEqual(st, 200)
                with open(corrupt, "rb") as handle:
                    self.assertEqual(handle.read(), b"not a sqlite file")
            finally:
                self._stop_and_check_logs(br)

        # 4. Unreadable store path (directory) — fails closed 401, legacy + health work.
        with tempfile.TemporaryDirectory(prefix="dev-auth-dir-") as d:
            store_dir = os.path.join(d, "not-a-file")
            os.mkdir(store_dir)
            br = _FixtureBridge(d, pairing_db=store_dir)
            br.start()
            try:
                st, _, _ = br.request("GET", "/api/board", headers=self._dev_hdr(self.read_dev))
                self.assertEqual(st, 401)
                st, _, _ = br.request("GET", "/api/board", headers=self._legacy_hdr())
                self.assertEqual(st, 200)
                st, _, _ = br.request("GET", "/api/health")
                self.assertEqual(st, 200)
                self.assertTrue(os.path.isdir(store_dir))
            finally:
                self._stop_and_check_logs(br)

        # 5. Deterministic last-seen write failure under a held SQLite write lock
        # (works even as root): request is still served within bounded timeout (<3s).
        before = self.store.device(self.read_dev.device_id).last_seen_at
        locker = sqlite3.connect(self.pairing_db, isolation_level=None)
        locker.execute("BEGIN IMMEDIATE")
        try:
            started = time.monotonic()
            st, _, data = self.bridge.request(
                "GET", "/api/board", headers=self._dev_hdr(self.read_dev))
            elapsed = time.monotonic() - started
        finally:
            locker.execute("ROLLBACK")
            locker.close()
        self.assertEqual(st, 200)
        self.assertLess(elapsed, 3.0)
        self._assert_no_secret_in_body(data)
        self.assertEqual(self.store.device(self.read_dev.device_id).last_seen_at, before)

        # 6. Read-only store file (non-root): valid request still served promptly.
        if hasattr(os, "geteuid") and os.geteuid() != 0:
            os.chmod(self.pairing_db, 0o444)
            self.addCleanup(os.chmod, self.pairing_db, 0o600)
            started = time.monotonic()
            st, _, data = self.bridge.request(
                "GET", "/api/board", headers=self._dev_hdr(self.read_dev))
            elapsed = time.monotonic() - started
            self.assertEqual(st, 200)
            self.assertLess(elapsed, 3.0)
            self._assert_no_secret_in_body(data)
            self.assertEqual(self.store.device(self.read_dev.device_id).last_seen_at, before)

    # -- bridge.py copied without settings.py ----------------------------

    def test_bridge_without_settings_module_exits_with_a_plain_error(self):
        with tempfile.TemporaryDirectory(prefix="dev-auth-nosettings-") as d:
            shutil.copy2(os.path.join(HERE, "bridge.py"),
                         os.path.join(d, "bridge.py"))
            env = dict(os.environ)
            env["BRIDGE_TOKEN"] = LEGACY_TOKEN
            env["BRIDGE_PORT"] = str(_free_port())
            done = subprocess.run(
                [sys.executable, "-B", os.path.join(d, "bridge.py")],
                env=env, cwd=d, capture_output=True, text=True, timeout=20)
            self.assertEqual(done.returncode, 2)
            self.assertIn(
                "settings.py must be deployed beside bridge.py", done.stderr)
            self.assertNotIn("Traceback", done.stderr)
            self.assertNotIn(LEGACY_TOKEN, done.stdout + done.stderr)

    # -- standalone bridge.py without pairing.py -------------------------

    def test_standalone_bridge_without_pairing_module_fails_closed(self):
        with tempfile.TemporaryDirectory(prefix="dev-auth-standalone-") as d:
            alone_dir = os.path.join(d, "alone")
            os.mkdir(alone_dir)
            alone_bridge = os.path.join(alone_dir, "bridge.py")
            shutil.copy2(os.path.join(HERE, "bridge.py"), alone_bridge)
            shutil.copy2(
                os.path.join(HERE, "settings.py"),
                os.path.join(alone_dir, "settings.py"),
            )
            for pairing_setting in (None, self.pairing_db):
                run_dir = os.path.join(
                    d, "run-" + ("unset" if pairing_setting is None else "set"))
                os.mkdir(run_dir)
                br = _FixtureBridge(
                    run_dir, pairing_db=pairing_setting, script_path=alone_bridge)
                br.start()
                try:
                    st, _, _ = br.request("GET", "/api/health")
                    self.assertEqual(st, 200)
                    st, _, _ = br.request("GET", "/api/board", headers=self._legacy_hdr())
                    self.assertEqual(st, 200)
                    st, _, data = br.request(
                        "GET", "/api/board", headers=self._dev_hdr(self.read_dev))
                    self.assertEqual(st, 401)
                    self._assert_no_secret_in_body(data)
                finally:
                    self._stop_and_check_logs(br)

    # -- mid-stream SSE revocation ---------------------------------------

    def test_open_device_sse_stream_closes_after_revocation(self):
        with tempfile.TemporaryDirectory(prefix="dev-auth-sse-") as d:
            sse_store_path = os.path.join(d, "pairing.sqlite")
            sse_store = pairing.PairingStore(sse_store_path)
            stream_dev = _seed_device(sse_store, "Stream phone", grant_controls=False)
            self.secrets_to_guard = self.secrets_to_guard + (stream_dev.credential.reveal(),)
            br = _FixtureBridge(
                d,
                pairing_db=sse_store_path,
                extra_env={
                    "BRIDGE_SPINE_POLL_SECONDS": "0.05",
                    "BRIDGE_DEVICE_STREAM_RECHECK_SECONDS": "0.1",
                    "BRIDGE_SPINE_HEARTBEAT_SECONDS": "15.0",
                },
            )
            br.start()
            try:
                # Open both a device stream and a legacy stream.
                dev_conn = http.client.HTTPConnection("127.0.0.1", br.port, timeout=4)
                leg_conn = http.client.HTTPConnection("127.0.0.1", br.port, timeout=4)
                try:
                    dev_conn.putrequest("GET", "/api/spine/stream")
                    dev_conn.putheader("X-Device-Credential", stream_dev.credential.reveal())
                    dev_conn.endheaders()
                    dev_resp = dev_conn.getresponse()
                    self.assertEqual(dev_resp.status, 200)

                    leg_conn.putrequest("GET", "/api/spine/stream")
                    leg_conn.putheader("X-Bridge-Token", LEGACY_TOKEN)
                    leg_conn.endheaders()
                    leg_resp = leg_conn.getresponse()
                    self.assertEqual(leg_resp.status, 200)

                    # Read initial hello event from both streams.
                    def read_block(resp):
                        lines = []
                        while True:
                            line = resp.fp.readline().decode("utf-8", "replace")
                            if not line:
                                return "".join(lines)
                            lines.append(line)
                            if line == "\n":
                                return "".join(lines)

                    self.assertIn("event: hello", read_block(dev_resp))
                    self.assertIn("event: hello", read_block(leg_resp))

                    # Revoke the device, then emit a new kanban event.
                    sse_store.revoke_device(stream_dev.device_id)
                    con = sqlite3.connect(br.db)
                    try:
                        con.execute(
                            "INSERT INTO task_events (task_id, kind, payload, created_at)"
                            " VALUES ('t_seed0001', 'note', '{\"after\":\"revoke\"}', ?)",
                            (int(time.time()),))
                        con.commit()
                    finally:
                        con.close()

                    # Device stream must close promptly and deliver NO post-revocation event.
                    started = time.monotonic()
                    rest = dev_resp.read().decode("utf-8", "replace")
                    self.assertLess(time.monotonic() - started, 3.0)
                    self.assertNotIn("after", rest)
                    self.assertNotIn("event: kanban", rest)

                    # Legacy stream stays open and receives the new event.
                    legacy_event = read_block(leg_resp)
                    self.assertIn("event: kanban", legacy_event)
                finally:
                    dev_conn.close()
                    leg_conn.close()
            finally:
                self._stop_and_check_logs(br)


if __name__ == "__main__":
    unittest.main(verbosity=2)
