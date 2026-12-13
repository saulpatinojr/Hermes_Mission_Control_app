#!/usr/bin/env python3
"""Read-only checks for a Mission Control bridge installation."""

import argparse
import http.client
import json
import os
from pathlib import Path
import shutil
import sqlite3
import sys


MIN_PYTHON = (3, 8)
DEFAULT_HOME = os.path.expandvars(r"%LOCALAPPDATA%\hermes")
# Minimum columns used by bridge.py's SQL filters, ordering, and direct
# required lookups. Optional SELECT * fields stay optional.
REQUIRED_COLUMNS = {
    "tasks": (
        "id", "title", "status", "assignee", "tenant", "created_at",
        "idempotency_key",
    ),
    "task_links": ("parent_id", "child_id"),
    "task_comments": ("task_id", "created_at"),
    "task_runs": (
        "id", "task_id", "profile", "outcome", "status", "started_at",
        "ended_at", "last_heartbeat_at",
    ),
    "task_events": (
        "id", "task_id", "run_id", "kind", "payload", "created_at",
    ),
    "task_attachments": ("id", "task_id"),
}
REQUIRED_TABLES = tuple(REQUIRED_COLUMNS)


def emit(label, state, message):
    print(f"{label}: {state} — {message}")


def configured_db_path():
    configured = os.environ.get("BRIDGE_DB", "").strip()
    return configured or os.path.join(DEFAULT_HOME, "kanban.db")


def check_database():
    db_path = configured_db_path()
    if not os.path.isfile(db_path):
        return False, (
            "the configured board database file was not found; set BRIDGE_DB "
            "to an existing board database."
        )

    try:
        # Immutable read-only mode avoids locks and prevents WAL sidecar writes.
        uri = Path(db_path).resolve().as_uri() + "?mode=ro&immutable=1"
        connection = sqlite3.connect(uri, uri=True)
        try:
            existing = {
                row[0]
                for row in connection.execute(
                    "SELECT name FROM sqlite_master WHERE type = 'table'"
                )
            }
            missing_tables = [
                table for table in REQUIRED_TABLES if table not in existing
            ]
            missing_columns = {}
            for table in REQUIRED_TABLES:
                if table not in existing:
                    continue
                found_columns = {
                    row[1]
                    for row in connection.execute(
                        'PRAGMA table_info("{}")'.format(table)
                    )
                }
                missing = sorted(set(REQUIRED_COLUMNS[table]) - found_columns)
                if missing:
                    missing_columns[table] = missing
        finally:
            connection.close()
    except (OSError, sqlite3.Error, ValueError):
        return False, (
            "the board database could not be opened read-only; check BRIDGE_DB "
            "and file access."
        )

    if missing_tables:
        return False, (
            "a table the bridge needs is missing; point BRIDGE_DB to the "
            "correct board database."
        )
    if missing_columns:
        return False, (
            "the board database is missing columns the bridge reads; point "
            "BRIDGE_DB to the correct board database."
        )
    return True, (
        "the board database opens read-only and has the tables and columns "
        "the bridge reads."
    )


def check_port_setting():
    raw = os.environ.get("BRIDGE_PORT", "").strip()
    if not raw:
        return True, 8791, "the default port setting is valid."
    try:
        port = int(raw)
    except ValueError:
        return False, None, (
            "use a whole number from 1 to 65535; non-numeric text silently "
            "falls back to 8791."
        )
    if not 1 <= port <= 65535:
        return False, None, (
            "choose a whole number from 1 to 65535; an out-of-range value "
            "may stop the bridge from starting."
        )
    return True, port, "the configured port is valid."


def check_extra_roots():
    roots = [
        root.strip()
        for root in os.environ.get("BRIDGE_EXTRA_ROOTS", "").split(os.pathsep)
        if root.strip()
    ]
    missing = [root for root in roots if not os.path.isdir(root)]
    if missing:
        return False, (
            "one or more optional folders are missing; create them or remove "
            "their entries from BRIDGE_EXTRA_ROOTS."
        )
    if not roots:
        return True, "no optional folders are configured."
    return True, "all configured optional folders are available."


def check_local_health(port):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=0.5)
    try:
        connection.request("GET", "/api/health")
        response = connection.getresponse()
        payload = json.loads(response.read(4096).decode("utf-8"))
        if (
            response.status == 200
            and isinstance(payload, dict)
            and payload.get("ok") is True
            and payload.get("service") == "mission-control-bridge"
        ):
            return True
    except (OSError, ValueError, http.client.HTTPException):
        pass
    finally:
        connection.close()
    return False


def run(skip_port_check=False):
    required_failures = []

    python_ok = sys.version_info >= MIN_PYTHON
    emit(
        "Python version",
        "OK" if python_ok else "needs attention",
        "Python 3.8 or newer is available."
        if python_ok
        else "run the doctor with Python 3.8 or newer.",
    )
    if not python_ok:
        required_failures.append("Python version")

    database_ok, database_message = check_database()
    emit(
        "Board database",
        "OK" if database_ok else "needs attention",
        database_message,
    )
    if not database_ok:
        required_failures.append("Board database")

    cli_found = shutil.which("hermes") is not None
    emit(
        "Hermes command",
        "OK" if cli_found else "needs attention",
        "found on PATH; it was not run."
        if cli_found
        else "the bridge cannot run controls until Hermes is available to it.",
    )
    if not cli_found:
        required_failures.append("Hermes command")

    token_set = bool(os.environ.get("BRIDGE_TOKEN", ""))
    emit(
        "Bridge access",
        "OK" if token_set else "needs attention",
        "a bridge token is set."
        if token_set
        else "set BRIDGE_TOKEN; without it every protected route refuses requests.",
    )
    if not token_set:
        required_failures.append("Bridge access")

    labels_set = all(
        os.environ.get(name, "").strip()
        for name in ("BRIDGE_ENV_ID", "BRIDGE_ENV_NAME", "BRIDGE_ENV_ROLE")
    )
    emit(
        "Environment labels",
        "OK" if labels_set else "needs attention (advisory)",
        "all three labels are set."
        if labels_set
        else "add all three labels before enabling controls.",
    )

    port_ok, port, port_message = check_port_setting()
    emit("Bridge port", "OK" if port_ok else "needs attention", port_message)
    if not port_ok:
        required_failures.append("Bridge port")

    roots_ok, roots_message = check_extra_roots()
    emit(
        "Optional folders",
        "OK" if roots_ok else "needs attention (advisory)",
        roots_message,
    )

    if skip_port_check:
        emit(
            "Local health check",
            "OK",
            "skipped by request; no connection was attempted.",
        )
    elif port is None:
        emit(
            "Local health check",
            "needs attention (advisory)",
            "skipped because the port setting is invalid; correct it before checking.",
        )
    elif check_local_health(port):
        emit(
            "Local health check",
            "OK",
            "the bridge answered its health check on this computer.",
        )
    else:
        emit(
            "Local health check",
            "needs attention (advisory)",
            "the expected bridge health check did not answer; check that the "
            "bridge is running on the configured port.",
        )

    if required_failures:
        emit(
            "Required checks",
            "needs attention",
            "fix the required items before relying on protected routes and controls.",
        )
        return 1
    emit("Required checks", "OK", "all required setup checks passed.")
    return 0


def main():
    parser = argparse.ArgumentParser(
        description="Check bridge setup without changing files or starting the bridge."
    )
    parser.add_argument(
        "--skip-port-check",
        action="store_true",
        help="skip the optional loopback check of /api/health",
    )
    args = parser.parse_args()
    return run(skip_port_check=args.skip_port_check)


if __name__ == "__main__":
    sys.exit(main())
