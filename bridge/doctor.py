#!/usr/bin/env python3
"""Read-only checks for a Mission Control bridge installation."""

import argparse
import http.client
import json
import os
from pathlib import Path
import shutil
import sqlite3
import stat
import sys

try:
    from settings import SettingsError, resolve_settings
except ImportError:
    from .settings import SettingsError, resolve_settings


MIN_PYTHON = (3, 8)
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


def configured_db_path(settings=None):
    resolved = resolve_settings() if settings is None else settings
    return resolved["database_path"]


def check_database(settings=None, open_fn=open):
    db_path = configured_db_path(settings)
    try:
        file_info = os.stat(db_path)
    except (FileNotFoundError, NotADirectoryError):
        return False, (
            "the board database was not found; check its configured location."
        )
    except PermissionError:
        return False, (
            "the board database could not be read; check file access."
        )
    except OSError:
        return False, (
            "the board database could not be checked; check file access."
        )
    if not stat.S_ISREG(file_info.st_mode):
        return False, (
            "the configured board database location is not a file; choose an "
            "existing board database file."
        )

    try:
        with open_fn(db_path, "rb"):
            pass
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
            "the board database could not be opened read-only; check file access."
        )

    if missing_tables:
        return False, (
            "a table the bridge needs is missing; choose the correct board "
            "database."
        )
    if missing_columns:
        return False, (
            "the board database is missing columns the bridge reads; choose "
            "the correct board database."
        )
    return True, (
        "the board database opens read-only and has the tables and columns "
        "the bridge reads."
    )


def check_port_setting(settings=None):
    resolved = resolve_settings() if settings is None else settings
    if resolved["port_error"]:
        return False, resolved["port"], resolved["port_error"]
    if resolved["port_source"] == "default":
        return True, resolved["port"], "the default port setting is valid."
    return True, resolved["port"], "the configured port is valid."


def check_extra_roots(settings=None):
    resolved = resolve_settings() if settings is None else settings
    roots = resolved["extra_roots"]
    missing = [root for root in roots if not os.path.isdir(root)]
    if missing:
        return False, (
            "one or more optional folders are missing; create them or remove "
            "their entries from the configured extra folders."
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


def run(skip_port_check=False, settings=None, environ=None):
    required_failures = []
    try:
        if settings is None:
            settings = resolve_settings(environ)
    except SettingsError as exc:
        emit("Configuration", "needs attention", str(exc))
        return 1

    if settings["config_present"]:
        emit("Settings file", "OK", settings["config_path"])
    else:
        emit("Settings file", "OK", "none found.")
    emit(
        "Pairing storage",
        "OK",
        "configured." if settings["pairing_store_configured"]
        else "not configured.",
    )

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

    database_ok, database_message = check_database(settings)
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

    labels_set = all(settings["identity"].values())
    emit(
        "Environment labels",
        "OK" if labels_set else "needs attention (advisory)",
        "all three labels are set."
        if labels_set
        else "add all three labels before enabling controls.",
    )

    port_ok, port, port_message = check_port_setting(settings)
    emit("Bridge port", "OK" if port_ok else "needs attention", port_message)
    if not port_ok:
        required_failures.append("Bridge port")

    roots_ok, roots_message = check_extra_roots(settings)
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
    elif not port_ok:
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
