#!/usr/bin/env python3
"""Fixture checks for the read-only bridge doctor."""

import hashlib
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import threading

from doctor import REQUIRED_COLUMNS


HERE = os.path.dirname(os.path.abspath(__file__))
DOCTOR = os.path.join(HERE, "doctor.py")
FIXTURE_TOKEN = "doctor-fixture-token"
FIXTURE_LABELS = {
    "BRIDGE_ENV_ID": "fixture-id",
    "BRIDGE_ENV_NAME": "fixture-name",
    "BRIDGE_ENV_ROLE": "fixture-role",
}


def create_database(path, missing=(), missing_column=None):
    connection = sqlite3.connect(path)
    try:
        for table, required_columns in REQUIRED_COLUMNS.items():
            if table not in missing:
                columns = [
                    column for column in required_columns
                    if missing_column != (table, column)
                ]
                definitions = [
                    '"{}" INTEGER PRIMARY KEY'.format(column)
                    if column == "id"
                    else '"{}" TEXT'.format(column)
                    for column in columns
                ]
                connection.execute('CREATE TABLE "{}" ({})'.format(
                    table, ", ".join(definitions)))
        connection.commit()
    finally:
        connection.close()


def create_cli(bin_dir, windows=None):
    if windows is None:
        windows = os.name == "nt"
    os.makedirs(bin_dir, exist_ok=True)
    cli = os.path.join(bin_dir, "hermes.cmd" if windows else "hermes")
    with open(cli, "w", encoding="utf-8") as handle:
        if windows:
            handle.write("@echo off\r\n")
        else:
            handle.write("#!/bin/sh\nexit 0\n")
    if not windows:
        os.chmod(cli, 0o755)
    return cli


def base_environment(root, database, windows=None):
    if windows is None:
        windows = os.name == "nt"
    bin_dir = os.path.join(root, "with-cli")
    create_cli(bin_dir, windows=windows)
    env = {
        "BRIDGE_DB": database,
        "BRIDGE_TOKEN": FIXTURE_TOKEN,
        "BRIDGE_ENV_ID": FIXTURE_LABELS["BRIDGE_ENV_ID"],
        "BRIDGE_ENV_NAME": FIXTURE_LABELS["BRIDGE_ENV_NAME"],
        "BRIDGE_ENV_ROLE": FIXTURE_LABELS["BRIDGE_ENV_ROLE"],
        "BRIDGE_PORT": "18791",
        "BRIDGE_EXTRA_ROOTS": "",
        "PATH": bin_dir,
        "HOME": root,
        "USERPROFILE": root,
    }
    if windows:
        env["PATHEXT"] = ".COM;.EXE;.BAT;.CMD"
    return env


def snapshot(root):
    result = {}
    for directory, child_dirs, filenames in os.walk(root):
        entries = [(".", directory)]
        entries.extend(
            (name, os.path.join(directory, name))
            for name in child_dirs + filenames
        )
        for name, path in entries:
            relative = os.path.relpath(path, root)
            info = os.stat(path, follow_symlinks=False)
            digest = None
            if os.path.isfile(path):
                with open(path, "rb") as handle:
                    digest = hashlib.sha256(handle.read()).hexdigest()
            result[relative] = (
                info.st_mode,
                info.st_size,
                info.st_mtime_ns,
                digest,
            )
    return result


def run_doctor(root, env, skip_port=True):
    before = snapshot(root)
    before_code = snapshot(HERE)
    command = [sys.executable, "-B", DOCTOR]
    if skip_port:
        command.append("--skip-port-check")
    process = subprocess.run(
        command,
        cwd=HERE,
        env=env,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=8,
    )
    after = snapshot(root)
    after_code = snapshot(HERE)
    return process, before == after and before_code == after_code


def report(label, condition):
    print("{}  {}".format("PASS" if condition else "FAIL", label))
    return condition


def run_case(name, setup, mutate_env, expected_status, expected_lines):
    with tempfile.TemporaryDirectory() as root:
        database = os.path.join(root, "board.db")
        setup(database)
        env = base_environment(root, database)
        mutate_env(root, env)
        process, unchanged = run_doctor(root, env)
        output_lines = process.stdout.splitlines()
        checks = [
            process.returncode == expected_status,
            all(line in output_lines for line in expected_lines),
            process.stderr == "",
            FIXTURE_TOKEN not in process.stdout,
            all(value not in process.stdout for value in FIXTURE_LABELS.values()),
            root not in process.stdout,
            unchanged,
        ]
        labels = (
            "exit code",
            "plain status line",
            "no diagnostic leakage to stderr",
            "token value is not printed",
            "identity values are not printed",
            "temporary file path is not printed",
            "no file was created or changed",
        )
        for item, ok in zip(labels, checks):
            report("{} — {}".format(name, item), ok)
        return all(checks)


def run_loopback_case(label, body, expected_health):
    with tempfile.TemporaryDirectory() as root:
        database = os.path.join(root, "board.db")
        create_database(database)
        env = base_environment(root, database)

        class HealthHandler(BaseHTTPRequestHandler):
            def do_GET(self):
                response_body = body
                self.send_response(200 if self.path == "/api/health" else 404)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(response_body)))
                self.end_headers()
                self.wfile.write(response_body)

            def log_message(self, _format, *_args):
                pass

        server = HTTPServer(("127.0.0.1", 0), HealthHandler)
        env["BRIDGE_PORT"] = str(server.server_port)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            process, unchanged = run_doctor(root, env, skip_port=False)
            lines = process.stdout.splitlines()
            health_line = (
                "Local health check: OK — the bridge answered its health check on this computer."
                if expected_health
                else "Local health check: needs attention (advisory) — the expected bridge health check did not answer; check that the bridge is running on the configured port."
            )
            checks = [
                process.returncode == 0,
                health_line in lines,
                "Required checks: OK — all required setup checks passed." in lines,
                process.stderr == "",
                FIXTURE_TOKEN not in process.stdout,
                root not in process.stdout,
                unchanged,
            ]
            labels = (
                "exit code",
                "loopback health line",
                "required summary is printed",
                "no diagnostic leakage to stderr",
                "token value is not printed",
                "temporary file path is not printed",
                "no file was created or changed",
            )
            for item, ok in zip(labels, checks):
                report("{} — {}".format(label, item), ok)
            return all(checks)
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=2)


def run_windows_cli_fixture_shape():
    with tempfile.TemporaryDirectory() as root:
        database = os.path.join(root, "board.db")
        create_database(database)
        env = base_environment(root, database, windows=True)
        cli = os.path.join(root, "with-cli", "hermes.cmd")
        with open(cli, "r", encoding="utf-8") as handle:
            stub_body = handle.read()
        checks = [
            os.path.isfile(cli),
            stub_body.strip() == "@echo off",
            ".CMD" in env.get("PATHEXT", "").upper().split(";"),
        ]
        if os.name == "nt":
            lookup_env = dict(os.environ)
            lookup_env.update(env)
            result = subprocess.run(
                [
                    sys.executable,
                    "-B",
                    "-c",
                    "import shutil; print(shutil.which('hermes') or '')",
                ],
                env=lookup_env,
                capture_output=True,
                text=True,
                timeout=5,
            )
            checks.append(
                result.returncode == 0
                and result.stdout.strip().lower() == cli.lower()
            )
        else:
            checks.append(True)
        labels = (
            "Windows command stub exists",
            "Windows command stub is a no-op",
            "PATHEXT includes CMD",
            "Windows command lookup resolves the stub",
        )
        for label, ok in zip(labels, checks):
            report("Windows-resolvable Hermes fixture — {}".format(label), ok)
        return all(checks)


def main():
    all_ok = True

    all_ok &= run_case(
        "healthy fixture",
        create_database,
        lambda _root, _env: None,
        0,
        (
            "Python version: OK — Python 3.8 or newer is available.",
            "Board database: OK — the board database opens read-only and has the tables and columns the bridge reads.",
            "Hermes command: OK — found on PATH; it was not run.",
            "Bridge access: OK — a bridge token is set.",
            "Environment labels: OK — all three labels are set.",
            "Bridge port: OK — the configured port is valid.",
            "Local health check: OK — skipped by request; no connection was attempted.",
            "Required checks: OK — all required setup checks passed.",
        ),
    )

    def missing_database(_root, env):
        env["BRIDGE_DB"] = os.path.join(_root, "not-created.db")

    all_ok &= run_case(
        "missing database",
        create_database,
        missing_database,
        1,
        (
            "Board database: needs attention — the board database was not found; check its configured location.",
            "Required checks: needs attention — fix the required items before relying on protected routes and controls.",
        ),
    )

    def missing_table_database(path):
        create_database(path, missing=("task_attachments",))

    all_ok &= run_case(
        "database missing a table",
        missing_table_database,
        lambda _root, _env: None,
        1,
        (
            "Board database: needs attention — a table the bridge needs is missing; choose the correct board database.",
            "Required checks: needs attention — fix the required items before relying on protected routes and controls.",
        ),
    )

    def missing_required_column_database(path):
        create_database(path, missing_column=("tasks", "title"))

    all_ok &= run_case(
        "database missing a required column",
        missing_required_column_database,
        lambda _root, _env: None,
        1,
        (
            "Board database: needs attention — the board database is missing columns the bridge reads; choose the correct board database.",
            "Required checks: needs attention — fix the required items before relying on protected routes and controls.",
        ),
    )

    def cli_missing(_root, env):
        empty_bin = os.path.join(_root, "without-cli")
        os.makedirs(empty_bin)
        env["PATH"] = empty_bin

    all_ok &= run_case(
        "Hermes command missing from PATH",
        create_database,
        cli_missing,
        1,
        (
            "Hermes command: needs attention — the bridge cannot run controls until Hermes is available to it.",
            "Required checks: needs attention — fix the required items before relying on protected routes and controls.",
        ),
    )

    def token_missing(_root, env):
        env.pop("BRIDGE_TOKEN")

    all_ok &= run_case(
        "bridge token unset",
        create_database,
        token_missing,
        1,
        (
            "Bridge access: needs attention — set BRIDGE_TOKEN; without it every protected route refuses requests.",
            "Required checks: needs attention — fix the required items before relying on protected routes and controls.",
        ),
    )

    def labels_missing(_root, env):
        for name in FIXTURE_LABELS:
            env.pop(name)

    all_ok &= run_case(
        "identity labels absent",
        create_database,
        labels_missing,
        0,
        (
            "Environment labels: needs attention (advisory) — add all three labels before enabling controls.",
            "Required checks: OK — all required setup checks passed.",
        ),
    )

    def invalid_port(_root, env):
        env["BRIDGE_PORT"] = "not-a-number"

    all_ok &= run_case(
        "non-numeric port",
        create_database,
        invalid_port,
        1,
        (
            "Bridge port: needs attention — use a whole number from 1 to 65535; non-numeric text silently falls back to 8791.",
            "Required checks: needs attention — fix the required items before relying on protected routes and controls.",
        ),
    )

    def out_of_range_port(_root, env):
        env["BRIDGE_PORT"] = "65536"

    all_ok &= run_case(
        "out-of-range port",
        create_database,
        out_of_range_port,
        1,
        (
            "Bridge port: needs attention — choose a whole number from 1 to 65535; an out-of-range value may stop the bridge from starting.",
        ),
    )

    def extra_root_missing(root, env):
        env["BRIDGE_EXTRA_ROOTS"] = os.path.join(root, "optional-folder-not-created")

    all_ok &= run_case(
        "missing optional folder",
        create_database,
        extra_root_missing,
        0,
        (
            "Optional folders: needs attention (advisory) — one or more optional folders are missing; create them or remove their entries from the configured extra folders.",
            "Required checks: OK — all required setup checks passed.",
        ),
    )

    for label, body, expected_health in (
        (
            "valid loopback health response",
            json.dumps({
                "ok": True,
                "service": "mission-control-bridge",
            }).encode("utf-8"),
            True,
        ),
        ("array loopback health response", b"[]", False),
        (
            "wrong-service loopback health response",
            json.dumps({
                "ok": True,
                "service": "different-service",
            }).encode("utf-8"),
            False,
        ),
        ("non-JSON loopback health response", b"not-json", False),
    ):
        all_ok &= run_loopback_case(label, body, expected_health)
    all_ok &= run_windows_cli_fixture_shape()
    print("Bridge doctor fixture checks: {}".format(
        "passed" if all_ok else "failed"
    ))
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
