#!/usr/bin/env python3
"""Owner-run pairing and phone management commands for the bridge host."""

import argparse
from datetime import datetime, timezone
import os
import sqlite3
import sys
import time

try:
    import pairing
except ImportError:
    try:
        from . import pairing
    except ImportError:
        pairing = None


DEFAULT_WAIT_SECONDS = 120.0
POLL_INTERVAL_SECONDS = 0.5


class PairingCLIError(Exception):
    pass


def _configured_path(environ=None):
    env = os.environ if environ is None else environ
    path = env.get("BRIDGE_PAIRING_DB", "").strip()
    if not path:
        raise PairingCLIError(
            "Pairing storage is not set. Set BRIDGE_PAIRING_DB to the intended "
            "file location, then run 'python pairing_cli.py init-store' once.")
    return path


def _open_store(environ=None):
    if pairing is None:
        raise PairingCLIError(
            "Pairing support is unavailable. Restore pairing.py beside the bridge.")
    path = _configured_path(environ)
    if os.path.isdir(path):
        raise PairingCLIError(
            "The configured pairing location is a folder. Set BRIDGE_PAIRING_DB "
            "to a file location.")
    if not os.path.exists(path):
        raise PairingCLIError(
            "The configured pairing store is missing. Check BRIDGE_PAIRING_DB; "
            "for first use, run 'python pairing_cli.py init-store'.")
    try:
        return pairing.PairingStore.open_existing(path)
    except (ValueError, sqlite3.Error, OSError):
        raise PairingCLIError(
            "The configured pairing store cannot be opened. Check its location "
            "and restore a valid store.") from None


def _initialize_store(environ=None, output=None):
    if pairing is None:
        raise PairingCLIError(
            "Pairing support is unavailable. Restore pairing.py beside the bridge.")
    path = _configured_path(environ)
    if os.path.lexists(path):
        raise PairingCLIError(
            "A file or folder already exists at the configured pairing location. "
            "It was left unchanged.")
    try:
        store = pairing.PairingStore(path)
        store.list_devices()
    except (ValueError, sqlite3.Error, OSError):
        raise PairingCLIError(
            "The pairing store could not be created. Check that its parent folder "
            "exists and BRIDGE_PAIRING_DB names the intended file.") from None
    if output is not None:
        output.write("Pairing storage is ready at the configured location.\n")
        output.flush()
    return 0


def _validate_base_url(base_url):
    now = time.time()
    sample = pairing.Offer(
        pairing_id="0" * pairing.ID_CHARS,
        code=pairing.Secret("A" * (pairing.MIN_SECRET_CHARS)),
        created_at=now,
        expires_at=now + pairing.DEFAULT_TTL_SECONDS,
        requested_scope=pairing.SCOPE_READ,
        state=pairing.STATE_OFFERED,
    )
    payload = pairing.payload_for_offer(sample, base_url)
    pairing.encode_payload(payload)


def _say(output, text):
    output.write(text + "\n")
    output.flush()


def _yes(input_fn, prompt):
    try:
        return input_fn(prompt).strip().lower() == "yes"
    except EOFError:
        return False


def _cancel_offer(store, pairing_id):
    try:
        store.reject(pairing_id)
    except (ValueError, sqlite3.Error, OSError):
        return False
    return True


def run_pair(store, input_fn=input, output=None, wait_seconds=DEFAULT_WAIT_SECONDS,
             poll_interval=POLL_INTERVAL_SECONDS, sleep_fn=time.sleep,
             monotonic=time.monotonic, ttl_seconds=None):
    """Run one interactive pair operation; tests inject a terminal and clock."""
    if output is None:
        output = sys.stdout
    if ttl_seconds is None:
        if pairing is None:
            return 1
        ttl_seconds = pairing.DEFAULT_TTL_SECONDS
    try:
        _say(output, "Connect a phone")
        base_url = input_fn("Enter the HTTPS address the phone will use: ").strip()
        _validate_base_url(base_url)
    except pairing.PayloadError:
        _say(output, "That address was not accepted. Enter the phone's HTTPS address.")
        return 1
    except (EOFError, KeyboardInterrupt):
        _say(output, "Pairing canceled. No phone was connected.")
        return 0
    except (OSError, UnicodeError):
        # Check terminal output before creating an offer. This failure must
        # not leave a pairing behind.
        return 1

    try:
        offer = store.create_offer(
            requested_scope=pairing.SCOPE_READ,
            ttl_seconds=ttl_seconds,
            refuse_if_active=True,
        )
    except (ValueError, sqlite3.Error, OSError):
        _say(output, "The pairing store has invalid data or cannot be changed. "
             "Check the configured store before continuing.")
        return 1
    if offer is None:
        _say(output, "A phone is already waiting. Finish or cancel that request "
             "before starting another.")
        return 1

    try:
        payload = pairing.encode_payload(
            pairing.payload_for_offer(offer, base_url))
    except pairing.PayloadError:
        _say(output, "The text could not be prepared. The unused request remains "
             "until its short time limit ends.")
        return 1
    try:
        _say(output, "Waiting for the phone. Enter this text on the phone:")
        output.write(payload + "\n")
        output.flush()
    except (OSError, UnicodeError):
        # Do not reject or otherwise change an offer because its display failed.
        try:
            _say(output, "The text could not be displayed. The unused request "
                 "remains until its short time limit ends.")
        except (OSError, UnicodeError):
            pass
        return 1

    deadline = monotonic() + max(0.0, min(float(wait_seconds),
                                          float(ttl_seconds)))
    try:
        while True:
            status = store.pairing_status(offer.pairing_id)
            if status is None:
                _say(output, "This request is no longer available.")
                return 1
            if status.state == pairing.STATE_CLAIMED:
                break
            if status.state in (pairing.STATE_REJECTED, pairing.STATE_EXPIRED):
                _say(output, "This request ended before the phone connected.")
                return 1
            if status.state != pairing.STATE_OFFERED:
                _say(output, "This request is already being handled elsewhere.")
                return 1
            if time.time() >= status.expires_at or monotonic() >= deadline:
                _cancel_offer(store, offer.pairing_id)
                _say(output, "No phone connected in time. The request was canceled.")
                return 0
            sleep_fn(min(poll_interval, max(0.0, deadline - monotonic())))
    except KeyboardInterrupt:
        _cancel_offer(store, offer.pairing_id)
        _say(output, "Pairing canceled. The request was closed.")
        return 0
    except (ValueError, sqlite3.Error, OSError):
        _say(output, "The pairing store has invalid data or cannot be read. "
             "Check the configured store before continuing.")
        return 1

    label = status.device_label
    _say(output, f"Phone: {label}")
    _say(output, "There is no confirmation number to compare.")
    try:
        approve = _yes(
            input_fn, "Approve this phone for view-only access? [yes/no] ")
        if not approve:
            _cancel_offer(store, offer.pairing_id)
            _say(output, "This phone was not approved.")
            return 0
        allow_changes = _yes(
            input_fn, "Also allow this phone to make changes? [yes/no] ")
    except KeyboardInterrupt:
        _cancel_offer(store, offer.pairing_id)
        _say(output, "Pairing canceled. The request was closed.")
        return 0
    try:
        approved = store.approve(
            offer.pairing_id, grant_controls=allow_changes)
    except (ValueError, sqlite3.Error, OSError):
        _say(output, "The pairing store could not confirm the approval. "
             "Check the configured store before continuing.")
        return 1
    if not approved:
        _say(output, "This request is no longer available. No phone was approved.")
        return 1
    if allow_changes:
        _say(output, "Approved. This phone can view the board and make changes.")
    else:
        _say(output, "Approved. This phone can view the board.")
    _say(output, "The phone will finish connecting after it collects its access details.")
    return 0


def _format_time(value):
    try:
        return datetime.fromtimestamp(
            value, tz=timezone.utc).isoformat(timespec="seconds").replace(
                "+00:00", "Z")
    except (OverflowError, OSError, TypeError, ValueError):
        raise PairingCLIError(
            "The pairing store has an invalid device time. Repair or restore it.") from None


def _show_devices(store, output):
    try:
        records = store.list_devices()
    except (ValueError, sqlite3.Error, OSError):
        raise PairingCLIError(
            "The pairing store has an invalid device record. Repair or restore it.") from None
    if not records:
        _say(output, "No phones are registered.")
        return 0
    for record in records:
        ability = ("Can view the board" if record.scope == pairing.SCOPE_READ
                   else "Can view the board and make changes")
        state = "Turned off" if record.status == pairing.DEVICE_REVOKED else "Connected"
        _say(output, f"Device ID: {record.device_id}")
        _say(output, f"Phone: {record.label}")
        _say(output, f"What it can do: {ability}")
        _say(output, f"Created: {_format_time(record.created_at)}")
        _say(output, f"Last seen: {_format_time(record.last_seen_at)}")
        _say(output, f"State: {state}")
    return 0


def _revoke_device(store, device_id, input_fn, output):
    try:
        records = store.list_devices()
    except (ValueError, sqlite3.Error, OSError):
        raise PairingCLIError(
            "The pairing store has an invalid device record. Repair or restore it.") from None
    record = next((item for item in records if item.device_id == device_id), None)
    if record is None:
        _say(output, "No phone matches that device ID.")
        return 1
    if record.status == pairing.DEVICE_REVOKED:
        _say(output, f"{record.label} is already turned off.")
        return 1
    _say(output, f"Phone: {record.label}")
    try:
        confirm = _yes(input_fn, "Turn off this phone's access? [yes/no] ")
    except KeyboardInterrupt:
        _say(output, "No change made.")
        return 0
    if not confirm:
        _say(output, "No change made.")
        return 0
    try:
        result = store.revoke_device(device_id)
    except (ValueError, sqlite3.Error, OSError):
        raise PairingCLIError(
            "This phone could not be turned off. Check the configured pairing store.") from None
    if result != pairing.DEVICE_REVOKED:
        _say(output, "No phone was turned off.")
        return 1
    _say(output, f"{record.label} is now turned off.")
    return 0


def _parser():
    parser = argparse.ArgumentParser(
        description="Connect and manage phones from the bridge machine.")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser(
        "init-store",
        help="Create pairing storage at the configured location.")
    commands.add_parser(
        "pair",
        help="Connect a phone with a short-lived text request.")
    commands.add_parser(
        "devices",
        help="List connected phones and what they can do.")
    revoke = commands.add_parser(
        "revoke",
        help="Turn off a phone's access.")
    revoke.add_argument("device_id", help="The device ID shown by devices.")
    return parser


def main(argv=None, input_fn=input, output=None, environ=None):
    if output is None:
        output = sys.stdout
    args = _parser().parse_args(argv)
    if pairing is None:
        _say(output, "Pairing support is unavailable. Restore pairing.py beside the bridge.")
        return 1
    if args.command == "init-store":
        try:
            return _initialize_store(environ=environ, output=output)
        except PairingCLIError as exc:
            _say(output, str(exc))
            return 1
    if args.command == "pair":
        if not sys.stdin.isatty() or not output.isatty():
            _say(output, "Pairing must run in the owner's interactive terminal.")
            return 1
        try:
            store = _open_store(environ)
            return run_pair(store, input_fn=input_fn, output=output)
        except PairingCLIError as exc:
            _say(output, str(exc))
            return 1
    try:
        store = _open_store(environ)
        if args.command == "devices":
            return _show_devices(store, output)
        if args.command == "revoke":
            if not sys.stdin.isatty() or not output.isatty():
                _say(output, "Turning off access requires the owner's interactive terminal.")
                return 1
            return _revoke_device(store, args.device_id, input_fn, output)
    except PairingCLIError as exc:
        _say(output, str(exc))
        return 1
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
