#!/usr/bin/env python3
"""Owner-run pairing and phone management commands for the bridge host."""

import argparse
from datetime import datetime, timezone
import os
import sqlite3
import stat as stat_module
import sys
import tempfile
import time

try:
    import pairing
except ImportError:
    try:
        from . import pairing
    except ImportError:
        pairing = None

try:
    from vendor.nayuki.qrcodegen import QrCode
except ImportError:
    try:
        from .vendor.nayuki.qrcodegen import QrCode
    except ImportError:
        QrCode = None


DEFAULT_WAIT_SECONDS = 120.0
POLL_INTERVAL_SECONDS = 0.5
_QR_DARK_BG = "\x1b[40m"
_QR_LIGHT_BG = "\x1b[107m"
_QR_RESET = "\x1b[0m"
_QR_COLOR_TERMS = frozenset({
    "xterm-256color",
    "screen-256color",
    "tmux-256color",
    "rxvt-unicode-256color",
})
PAIRING_ADDRESS_PROMPT = "Enter the HTTPS address the phone will use: "
QR_PROMPT = "Point your phone at this code:\n"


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


def _open_store(environ=None, require_offers=True):
    if pairing is None:
        raise PairingCLIError(
            "Pairing support is unavailable. Restore pairing.py beside the bridge.")
    path = _configured_path(environ)
    try:
        path = pairing._normalized_store_path(path)
    except ValueError:
        raise PairingCLIError(
            "The configured pairing location is not a valid file location. "
            "Choose a file for pairing storage.") from None
    except FileNotFoundError:
        raise PairingCLIError(
            "The configured pairing store or containing folder is missing. "
            "Check the configured file location.") from None
    except NotADirectoryError:
        raise PairingCLIError(
            "A parent in the configured pairing location is not a folder. "
            "Choose a file inside a folder.") from None
    except OSError:
        raise PairingCLIError(
            "The configured pairing location is not a valid file location. "
            "Choose a file for pairing storage.") from None
    if os.path.isdir(path):
        raise PairingCLIError(
            "The configured pairing location is a folder. Set BRIDGE_PAIRING_DB "
            "to a file location.")
    if not os.path.exists(path):
        raise PairingCLIError(
            "The configured pairing store is missing. Check BRIDGE_PAIRING_DB; "
            "for first use, run 'python pairing_cli.py init-store'.")
    try:
        store = pairing.PairingStore.open_existing(path)
        store.probe(require_offers=require_offers)
        return store
    except (ValueError, sqlite3.Error, OSError):
        raise PairingCLIError(
            "The configured pairing store is corrupt, incomplete, or unreadable. "
            "Restore a valid pairing store at its configured location.") from None


def _create_exclusive(path):
    flags = os.O_CREAT | os.O_EXCL | os.O_WRONLY
    flags |= getattr(os, "O_BINARY", 0)
    return os.open(path, flags, 0o600)


def _same_file(path, identity):
    try:
        stat = os.stat(path, follow_symlinks=False)
    except OSError:
        return False
    return (stat.st_dev, stat.st_ino) == identity


def _remove_incomplete_destination(path, identity):
    if identity is None:
        return False
    try:
        info = os.stat(path, follow_symlinks=False)
    except FileNotFoundError:
        return True
    except OSError:
        return False
    if (not stat_module.S_ISREG(info.st_mode) or not info.st_ino
            or (info.st_dev, info.st_ino) != identity):
        return False
    try:
        os.unlink(path)
    except OSError:
        return False
    return True


def _unverified_cleanup_error():
    return PairingCLIError(
        "The pairing store could not be safely published, and cleanup could "
        "not be verified. Leave the file in place and inspect the configured "
        "location before retrying.")


def _copy_staged_no_replace(staging_path, destination):
    binary = getattr(os, "O_BINARY", 0)
    source_fd = None
    destination_fd = None
    destination_identity = None
    destination_created = False
    published = False
    try:
        source_fd = os.open(staging_path, os.O_RDONLY | binary)
        try:
            destination_fd = _create_exclusive(destination)
        except FileExistsError:
            raise PairingCLIError(
                "A file or folder already exists at the configured pairing "
                "location. It was left unchanged.") from None
        destination_created = True
        try:
            info = os.fstat(destination_fd)
        except OSError:
            raise _unverified_cleanup_error() from None
        if not stat_module.S_ISREG(info.st_mode) or not info.st_ino:
            raise _unverified_cleanup_error()
        destination_identity = (info.st_dev, info.st_ino)

        while True:
            chunk = os.read(source_fd, 65536)
            if not chunk:
                break
            remaining = memoryview(chunk)
            while remaining:
                written = os.write(destination_fd, remaining)
                if written <= 0:
                    raise OSError("pairing store write made no progress")
                remaining = remaining[written:]
        os.fsync(destination_fd)
        if not _same_file(destination, destination_identity):
            raise PairingCLIError(
                "The configured pairing location changed during setup. "
                "No change was made.")
        published = True
    except PairingCLIError:
        raise
    except OSError:
        raise PairingCLIError(
            "The pairing store could not be safely published. "
            "Check the configured file location.") from None
    finally:
        if (destination_created and not published
                and os.name == "posix"):
            _remove_incomplete_destination(
                destination, destination_identity)
        for descriptor in (source_fd, destination_fd):
            if descriptor is not None:
                try:
                    os.close(descriptor)
                except OSError:
                    pass
        if (destination_created and not published
                and os.name != "posix"):
            _remove_incomplete_destination(
                destination, destination_identity)


def _publish_staged(staging_path, destination):
    if os.name == "nt":
        try:
            os.rename(staging_path, destination)
            return
        except FileExistsError:
            raise PairingCLIError(
                "A file or folder already exists at the configured pairing "
                "location. It was left unchanged.") from None
        except OSError:
            _copy_staged_no_replace(staging_path, destination)
            return

    link = getattr(os, "link", None)
    if callable(link):
        try:
            link(staging_path, destination)
            return
        except FileExistsError:
            raise PairingCLIError(
                "A file or folder already exists at the configured pairing "
                "location. It was left unchanged.") from None
        except (NotImplementedError, OSError):
            pass
    _copy_staged_no_replace(staging_path, destination)


def _remove_staging_files(staging_path):
    failures = []
    for suffix in ("-journal", "-wal", "-shm", ""):
        try:
            os.unlink(staging_path + suffix)
        except FileNotFoundError:
            pass
        except OSError as exc:
            failures.append(exc)
    if failures:
        raise OSError("could not remove temporary pairing files") from None


def _refuse_destination_sidecars(path):
    try:
        if any(os.path.lexists(path + suffix)
               for suffix in ("-journal", "-wal", "-shm")):
            raise PairingCLIError(
                "A leftover pairing-storage file is present. Leave it in place "
                "and restore the store from a known-good copy before retrying.")
    except PairingCLIError:
        raise
    except (OSError, ValueError):
        raise PairingCLIError(
            "The configured pairing location is not a valid file location. "
            "Choose a file for pairing storage.") from None


def _initialize_store(environ=None, output=None):
    if pairing is None:
        raise PairingCLIError(
            "Pairing support is unavailable. Restore pairing.py beside the bridge.")
    path = _configured_path(environ)
    try:
        path = pairing._normalized_store_path(path)
    except ValueError:
        raise PairingCLIError(
            "The configured pairing location is not a valid file location. "
            "Choose a file for pairing storage.") from None
    except FileNotFoundError:
        raise PairingCLIError(
            "The configured pairing store or containing folder is missing. "
            "Check the configured file location.") from None
    except NotADirectoryError:
        raise PairingCLIError(
            "A parent in the configured pairing location is not a folder. "
            "Choose a file inside a folder.") from None
    except OSError:
        raise PairingCLIError(
            "The configured pairing location is not a valid file location. "
            "Choose a file for pairing storage.") from None
    try:
        if os.path.lexists(path):
            if os.path.isdir(path):
                raise PairingCLIError(
                    "The configured pairing location is a folder. "
                    "Choose a file for pairing storage.")
            raise PairingCLIError(
                "A file or folder already exists at the configured pairing "
                "location. It was left unchanged.")
    except (OSError, ValueError):
        raise PairingCLIError(
            "The configured pairing location is not a valid file location. "
            "Choose a file for pairing storage.") from None
    _refuse_destination_sidecars(path)

    descriptor = None
    staging_path = None
    staging_removed = False
    published = False
    try:
        parent = os.path.dirname(os.path.abspath(path))
        descriptor, staging_path = tempfile.mkstemp(
            prefix=".pairing-init-", suffix=".sqlite", dir=parent)
        os.close(descriptor)
        descriptor = None
        store = pairing.PairingStore(staging_path)
        store.probe()
        _refuse_destination_sidecars(path)
        _publish_staged(staging_path, path)
        published = True
        _remove_staging_files(staging_path)
        staging_removed = True
    except PairingCLIError:
        raise
    except (ValueError, sqlite3.Error, OSError):
        if published:
            raise PairingCLIError(
                "Pairing storage was created, but cleanup of temporary setup "
                "files failed. Do not retry initialization; check the "
                "configured store and setup files first.") from None
        raise PairingCLIError(
            "The pairing store could not be created. Check that the configured "
            "file location is writable and points to the intended store.") from None
    finally:
        if descriptor is not None:
            try:
                os.close(descriptor)
            except OSError:
                pass
        if staging_path is not None and not staging_removed:
            try:
                _remove_staging_files(staging_path)
            except OSError:
                pass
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
    encoding = getattr(output, "encoding", None)
    if isinstance(encoding, str):
        try:
            text.encode(encoding)
        except (LookupError, UnicodeError):
            try:
                text = text.encode(
                    encoding, errors="backslashreplace").decode(encoding)
            except LookupError:
                text = text.encode("ascii", errors="backslashreplace").decode("ascii")
    try:
        output.write(text + "\n")
    except UnicodeEncodeError:
        safe_text = text.encode("ascii", errors="backslashreplace").decode("ascii")
        output.write(safe_text + "\n")
    output.flush()


def _isatty(stream):
    try:
        check = getattr(stream, "isatty", None)
        return callable(check) and bool(check())
    except (OSError, ValueError):
        return False


def _terminal_qr(payload):
    """Return a high-contrast QR using two unambiguous ASCII columns per cell."""
    if QrCode is None:
        return None, 0, 0
    try:
        qr = QrCode.encode_binary(payload.encode("utf-8"), QrCode.Ecc.LOW)
    except (UnicodeError, ValueError, OverflowError):
        return None, 0, 0

    quiet = 4
    width = qr.get_size() + quiet * 2

    def module(x, y):
        source_x = x - quiet
        source_y = y - quiet
        return (0 <= source_x < qr.get_size()
                and 0 <= source_y < qr.get_size()
                and qr.get_module(source_x, source_y))

    rows = []
    for y in range(width):
        cells = []
        for x in range(width):
            cells.append((_QR_DARK_BG if module(x, y) else _QR_LIGHT_BG) + "  ")
        rows.append("".join(cells) + _QR_RESET)
    return "\n".join(rows) + "\n", width * 2, width


def _terminal_dimensions(output=None):
    stream = sys.stdout if output is None else output
    try:
        size = os.get_terminal_size(stream.fileno())
        return size.columns, size.lines
    except (AttributeError, OSError, TypeError, ValueError):
        return 0, 0


def _windows_vt_processing_enabled(output):
    if os.name != "nt":
        return True
    try:
        import ctypes
        import msvcrt

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        get_console_mode = kernel32.GetConsoleMode
        get_console_mode.argtypes = (
            ctypes.c_void_p, ctypes.POINTER(ctypes.c_ulong))
        get_console_mode.restype = ctypes.c_int
        handle = ctypes.c_void_p(msvcrt.get_osfhandle(output.fileno()))
        mode = ctypes.c_ulong()
        return (bool(get_console_mode(handle, ctypes.byref(mode)))
                and _windows_mode_supports_qr(mode.value))
    except (
            AttributeError, ImportError, OSError, OverflowError,
            TypeError, ValueError):
        return False


def _windows_mode_supports_qr(mode):
    required = 0x0001 | 0x0004  # processed output plus virtual-terminal processing
    return mode & required == required


def _supports_terminal_qr(output):
    if "NO_COLOR" in os.environ:
        return False
    term = os.environ.get("TERM")
    if term is None:
        if os.name != "nt":
            return False
    elif (not isinstance(term, str)
          or term.strip().lower() not in _QR_COLOR_TERMS):
        return False
    if not _isatty(output):
        return False
    encoding = getattr(output, "encoding", None)
    if not isinstance(encoding, str) or not encoding.strip():
        return False
    ansi_sample = "\x1b[40m  \x1b[0m"
    try:
        if ansi_sample.encode(encoding) != ansi_sample.encode("ascii"):
            return False
    except (LookupError, UnicodeError):
        return False
    return _windows_vt_processing_enabled(output)


def _qr_preceding_lines(base_url, columns):
    if columns <= 0:
        return 0
    address_chars = len(PAIRING_ADDRESS_PROMPT) + len(base_url)
    address_lines = max(1, (address_chars + columns - 1) // columns)
    return 1 + address_lines + 3


def _expiry_message(expires_at):
    remaining = max(0.0, expires_at - time.time())
    if remaining < 60:
        return "This request expires in less than a minute."
    minutes = int((remaining + 59) // 60)
    return f"This request expires in about {minutes} minutes."


def _reset_qr_terminal_line(output):
    try:
        output.write(_QR_RESET + "\n")
        output.flush()
    except KeyboardInterrupt:
        try:
            output.write(_QR_RESET + "\n")
            output.flush()
        except (KeyboardInterrupt, OSError, UnicodeError):
            pass
        raise
    except (OSError, UnicodeError):
        pass


def _display_offer(payload, expires_at, output, base_url):
    fallback_reason = None
    if not _supports_terminal_qr(output):
        fallback_reason = "This terminal cannot show a QR code."
        art, width, height = None, 0, 0
    else:
        art, width, height = _terminal_qr(payload)
        if art is None:
            fallback_reason = "This request cannot be shown as a QR code."
        else:
            columns, rows = _terminal_dimensions(output)
            if columns <= width:
                fallback_reason = (
                    "This terminal is too narrow to show the QR code safely.")
            # The image ends with a newline. Reserve its destination row too,
            # or that final newline can scroll the preceding instructions.
            elif rows <= height + _qr_preceding_lines(base_url, columns):
                fallback_reason = (
                    "This terminal is too short to show the QR code.")

    _say(output, "Waiting for the phone.")
    _say(output, _expiry_message(expires_at))
    if fallback_reason is None:
        try:
            output.write(QR_PROMPT + art)
            output.flush()
            return "qr"
        except KeyboardInterrupt:
            _reset_qr_terminal_line(output)
            raise
        except (OSError, UnicodeError):
            _reset_qr_terminal_line(output)
            fallback_reason = "The QR code could not be shown."
    _say(output, fallback_reason + " Enter this text on the phone:")
    output.write(payload + "\n")
    output.flush()
    return "text"


def _yes(input_fn, prompt):
    try:
        return input_fn(prompt).strip().lower() == "yes"
    except EOFError:
        return False


def _cancel_offer(store, pairing_id):
    try:
        if store.reject(pairing_id):
            return True
        status = store.pairing_status(pairing_id)
        return (status is not None
                and status.state in (pairing.STATE_REJECTED,
                                     pairing.STATE_EXPIRED))
    except (ValueError, sqlite3.Error, OSError):
        return False


def _close_or_report(store, pairing_id, output, closed_text):
    if _cancel_offer(store, pairing_id):
        _say(output, closed_text)
        return 0
    _say(output, "The request could not be confirmed closed. It may remain "
         "until its time limit ends. Check the pairing store before trying again.")
    return 1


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
        base_url = input_fn(PAIRING_ADDRESS_PROMPT).strip()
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
        _display_offer(payload, offer.expires_at, output, base_url)
    except KeyboardInterrupt:
        return _close_or_report(
            store, offer.pairing_id, output,
            "Pairing canceled. The request was closed.")
    except (OSError, UnicodeError):
        # Do not reject or otherwise change an offer because its display failed.
        try:
            _say(output, "The request could not be displayed. It remains available "
                 "until its short time limit ends.")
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
            if status.state == pairing.STATE_EXPIRED:
                _say(output, "This request expired before a phone connected.")
                return 1
            if status.state == pairing.STATE_REJECTED:
                _say(output, "This request ended before the phone connected.")
                return 1
            if time.time() >= status.expires_at:
                return _close_or_report(
                    store, offer.pairing_id, output,
                    "The request expired before approval.")
            if status.state == pairing.STATE_CLAIMED:
                break
            if status.state != pairing.STATE_OFFERED:
                _say(output, "This request is already being handled elsewhere.")
                return 1
            if monotonic() >= deadline:
                return _close_or_report(
                    store, offer.pairing_id, output,
                    "The waiting period ended. The request was closed.")
            sleep_fn(min(poll_interval, max(0.0, deadline - monotonic())))
    except KeyboardInterrupt:
        return _close_or_report(
            store, offer.pairing_id, output,
            "Pairing canceled. The request was closed.")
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
            return _close_or_report(
                store, offer.pairing_id, output,
                "This phone was not approved. The request was closed.")
        allow_changes = _yes(
            input_fn, "Also allow this phone to make changes? [yes/no] ")
    except KeyboardInterrupt:
        return _close_or_report(
            store, offer.pairing_id, output,
            "Pairing canceled. The request was closed.")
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
    lines = []
    for record in records:
        ability = ("Can view the board" if record.scope == pairing.SCOPE_READ
                   else "Can view the board and make changes")
        state = "Turned off" if record.status == pairing.DEVICE_REVOKED else "Connected"
        lines.extend((
            f"Device ID: {record.device_id}",
            f"Phone: {record.label}",
            f"What it can do: {ability}",
            f"Created: {_format_time(record.created_at)}",
            f"Last seen: {_format_time(record.last_seen_at)}",
            f"State: {state}",
        ))
    for line in lines:
        _say(output, line)
    return 0


def _revoke_device(store, device_id, input_fn, output):
    try:
        record = store.device_for_revoke(device_id)
    except (ValueError, sqlite3.Error, OSError):
        raise PairingCLIError(
            "This phone's saved details are invalid. Repair its pairing record "
            "before turning off access.") from None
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
    if output is None:
        return 1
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
        if not _isatty(sys.stdin) or not _isatty(output):
            _say(output, "Pairing must run in the owner's interactive terminal.")
            return 1
        try:
            store = _open_store(environ)
            return run_pair(store, input_fn=input_fn, output=output)
        except PairingCLIError as exc:
            _say(output, str(exc))
            return 1
    try:
        store = _open_store(environ, require_offers=False)
        if args.command == "devices":
            return _show_devices(store, output)
        if args.command == "revoke":
            if not _isatty(sys.stdin) or not _isatty(output):
                _say(output, "Turning off access requires the owner's interactive terminal.")
                return 1
            return _revoke_device(store, args.device_id, input_fn, output)
    except PairingCLIError as exc:
        _say(output, str(exc))
        return 1
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
