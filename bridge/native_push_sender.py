"""Opt-in native notification planning core.

This module only builds bounded payload plans and records their cursor and
deduplication state in the bridge-owned push database. It has no transport,
startup hook, or timer of its own; native_push_apns.py supplies those.
"""

import hashlib
import json
import os
import re
import sqlite3
from dataclasses import dataclass, field


MAX_PAYLOAD_BYTES = 3000
MAX_DELIVERY_ATTEMPTS = 3
_MAX_SQLITE_INTEGER = (1 << 63) - 1
SENDER_ID = "native-notification-planner-v1"
_TRANSPORT_OUTCOMES = {
    "success",
    "transient_failure",
    "dead_registration",
    "permanent_failure",
}
_PREFERENCES = {
    "finished", "stuck", "needs_approval", "failed",
    "time_sensitive_approval",
}
_REVIEW_REQUIRED = re.compile(r"review-required:\s*", re.IGNORECASE)
_TERMINAL_FAILURES = {"gave_up", "worker_lost", "protocol_violation"}

_COPY = {
    "finished": (
        "finished a task",
        "A task was marked done.",
        "Finished: ",
    ),
    "stuck": (
        "is stuck",
        "A task is marked stuck.",
        "Stuck: ",
    ),
    "needs_approval": (
        "needs your approval",
        "A task is waiting for your review.",
        "Review: ",
    ),
    "failed": (
        "couldn't finish a task",
        "A task failed.",
        "Failed: ",
    ),
}


def ensure_registration_table(con):
    """Create the registration table, or add the column older ones lack.

    ``device_id`` names the paired device that registered, so its
    notifications end when its access does. It is empty for a phone that
    connected with the shared token.
    """
    con.execute(
        "CREATE TABLE IF NOT EXISTS native_push_subscriptions ("
        " device_token TEXT NOT NULL,"
        " platform TEXT NOT NULL CHECK(platform IN ('ios', 'visionos')),"
        " topic TEXT NOT NULL,"
        " preferences_json TEXT NOT NULL,"
        " show_task_names INTEGER NOT NULL CHECK(show_task_names IN (0, 1)),"
        " created_at INTEGER NOT NULL,"
        " updated_at INTEGER NOT NULL,"
        " device_id TEXT,"
        " PRIMARY KEY(device_token, platform, topic))"
    )
    columns = {row[1] for row in con.execute(
        "PRAGMA table_info(native_push_subscriptions)")}
    if "device_id" not in columns:
        try:
            con.execute(
                "ALTER TABLE native_push_subscriptions ADD COLUMN device_id TEXT")
        except sqlite3.OperationalError as exc:
            # Another connection added it between the look and the change.
            if "duplicate column" not in str(exc).lower():
                raise


@dataclass(frozen=True)
class PlannedNativeNotification:
    event_id: int
    device_token: str = field(repr=False)
    platform: str
    topic: str
    payload: dict
    payload_json: bytes = field(repr=False)


@dataclass(frozen=True)
class TransportResult:
    """Outcome returned by an injected transport; contains no response detail."""

    status: str


@dataclass(frozen=True)
class DeliveryOutcome:
    status: str
    attempts: int


def _event_id(value):
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value if 0 < value <= _MAX_SQLITE_INTEGER else None
    if isinstance(value, str) and re.fullmatch(r"[1-9][0-9]*", value):
        try:
            parsed = int(value)
            return parsed if parsed <= _MAX_SQLITE_INTEGER else None
        except ValueError:
            return None
    return None


def _head_id(value):
    if isinstance(value, bool):
        raise ValueError("current event head must be a non-negative integer")
    if isinstance(value, int) and 0 <= value <= _MAX_SQLITE_INTEGER:
        return value
    if isinstance(value, str) and re.fullmatch(r"0|[1-9][0-9]*", value):
        parsed = int(value)
        if parsed <= _MAX_SQLITE_INTEGER:
            return parsed
    raise ValueError("current event head must be a non-negative integer")


def _bounded_identifier(value, max_bytes):
    if not isinstance(value, str):
        return None
    text = value.strip()
    if not text or len(text.encode("utf-8")) > max_bytes:
        return None
    if any(not character.isprintable() for character in text):
        return None
    return text


def _plain_text(value, max_characters):
    if not isinstance(value, str):
        return None
    characters = []
    for character in value:
        if character in "\r\n\t":
            characters.append(" ")
        elif character.isprintable():
            characters.append(character)
    text = " ".join("".join(characters).split())
    return text[:max_characters] or None


def _event_payload_text(event):
    payload_text = event.get("payloadText")
    if isinstance(payload_text, str):
        return payload_text
    payload = event.get("payload")
    if isinstance(payload, str):
        return payload
    if payload is None:
        return ""
    try:
        return json.dumps(payload, ensure_ascii=False, sort_keys=True)
    except (TypeError, ValueError):
        return ""


def worthy_kind(event):
    """Mirror the web notification classes; retryable crash and noise stay out."""
    if not isinstance(event, dict):
        return None
    event_type = event.get("type", event.get("kind"))
    if not isinstance(event_type, str):
        return None
    if event_type == "completed":
        return "finished"
    if event_type in _TERMINAL_FAILURES:
        return "failed"
    if event_type == "blocked":
        evidence = " ".join((
            event.get("message") if isinstance(event.get("message"), str) else "",
            _event_payload_text(event),
        ))
        return "needs_approval" if _REVIEW_REQUIRED.search(evidence) else "stuck"
    return None


def _agent_identity(event):
    value = event.get("agent_id")
    if value is None:
        value = event.get("profile")
    if value is None:
        value = event.get("agent")
    if isinstance(value, dict):
        value = value.get("id") or value.get("name")
    return _bounded_identifier(value, 128)


def _agent_name(event):
    value = event.get("agent_name")
    if value is None:
        profile = event.get("profile")
        value = profile.get("name") if isinstance(profile, dict) else profile
    if value is None:
        agent = event.get("agent")
        value = agent.get("name") if isinstance(agent, dict) else agent
    return _plain_text(value, 80)


def _preferences_from_row(row):
    try:
        preferences = json.loads(row["preferences_json"])
    except (TypeError, ValueError):
        return None
    if not isinstance(preferences, dict) or set(preferences) != _PREFERENCES:
        return None
    if any(type(value) is not bool for value in preferences.values()):
        return None
    return preferences


def _registration_key(device_token, platform, topic):
    value = "\0".join((device_token, platform, topic)).encode("utf-8")
    return hashlib.sha256(value).hexdigest()


def _payload_for(event, event_id, kind, registration, preferences):
    agent_id = _agent_identity(event)
    task_id = _bounded_identifier(event.get("task_id"), 256)
    if not agent_id or not task_id:
        return None

    title_phrase, generic_body, title_prefix = _COPY[kind]
    agent_name = _agent_name(event)
    title = f"{agent_name or 'An agent'} {title_phrase}"
    task_title = _plain_text(event.get("task_title"), 160)
    body = (
        title_prefix + task_title
        if registration["show_task_names"] == 1 and task_title
        else generic_body
    )
    interruption = (
        "time-sensitive"
        if kind == "needs_approval" and preferences["time_sensitive_approval"]
        else "active"
    )
    payload = {
        "aps": {
            "alert": {"title": title, "body": body},
            "mutable-content": 1,
            "interruption-level": interruption,
        },
        "agent_id": agent_id,
        "event_kind": kind,
        "task_id": task_id,
    }
    payload_json = json.dumps(
        payload, ensure_ascii=False, separators=(",", ":"), sort_keys=True
    ).encode("utf-8")
    if len(payload_json) > MAX_PAYLOAD_BYTES:
        return None
    return PlannedNativeNotification(
        event_id=event_id,
        device_token=registration["device_token"],
        platform=registration["platform"],
        topic=registration["topic"],
        payload=payload,
        payload_json=payload_json,
    )


class NativePushPlanner:
    """Explicitly invoked planner backed only by the bridge-owned push DB."""

    def __init__(self, push_db_path, kanban_db_path):
        self.push_db_path = os.path.realpath(os.path.abspath(push_db_path))
        read_only_store = os.path.realpath(os.path.abspath(kanban_db_path))
        same_store = self.push_db_path == read_only_store
        if not same_store and os.path.exists(self.push_db_path) and os.path.exists(read_only_store):
            try:
                same_store = os.path.samefile(self.push_db_path, read_only_store)
            except OSError:
                pass
        if same_store:
            raise ValueError("native notification state must not use the kanban database")

    def _connect(self):
        con = sqlite3.connect(self.push_db_path, timeout=10)
        con.row_factory = sqlite3.Row
        # The registration store is the bridge's own. This is not the kanban DB.
        ensure_registration_table(con)
        con.execute(
            "CREATE TABLE IF NOT EXISTS native_push_sender_state ("
            " sender_id TEXT PRIMARY KEY,"
            " event_cursor INTEGER NOT NULL CHECK(event_cursor >= 0))"
        )
        con.execute(
            "CREATE TABLE IF NOT EXISTS native_push_event_records ("
            " registration_key TEXT NOT NULL,"
            " event_id INTEGER NOT NULL CHECK(event_id > 0),"
            " event_kind TEXT NOT NULL,"
            " PRIMARY KEY(registration_key, event_id))"
        )
        con.commit()
        return con

    @staticmethod
    def _valid_registration(row):
        token = row.get("device_token")
        platform = row.get("platform")
        topic = row.get("topic")
        show_task_names = row.get("show_task_names")
        if not isinstance(token, str) or re.fullmatch(
                r"(?:[0-9a-fA-F]{2}){1,256}", token) is None:
            return False
        if platform not in ("ios", "visionos"):
            return False
        if not isinstance(topic, str) or len(topic) > 255 or re.fullmatch(
                r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", topic) is None:
            return False
        return type(show_task_names) is int and show_task_names in (0, 1)

    def cursor(self):
        con = self._connect()
        try:
            row = con.execute(
                "SELECT event_cursor FROM native_push_sender_state WHERE sender_id = ?",
                (SENDER_ID,),
            ).fetchone()
            return row["event_cursor"] if row else None
        finally:
            con.close()

    def restart_at(self, current_head_event_id):
        """Follow a replaced board: its event numbers started again."""
        head = _head_id(current_head_event_id)
        con = self._connect()
        try:
            con.execute(
                "UPDATE native_push_sender_state SET event_cursor = ? "
                "WHERE sender_id = ?", (head, SENDER_ID))
            # Records of the old board's numbers would hide the new board's.
            con.execute("DELETE FROM native_push_event_records")
            con.execute(
                "DELETE FROM native_push_delivery_outcomes"
                if con.execute(
                    "SELECT 1 FROM sqlite_master WHERE type = 'table' "
                    "AND name = 'native_push_delivery_outcomes'").fetchone()
                else "SELECT 1")
            con.commit()
        except Exception:
            con.rollback()
            raise
        finally:
            con.close()

    def forget_devices_unless(self, is_active):
        """Drop the registrations of paired devices that lost their access."""
        con = self._connect()
        try:
            device_ids = [row["device_id"] for row in con.execute(
                "SELECT DISTINCT device_id FROM native_push_subscriptions "
                "WHERE device_id IS NOT NULL")]
            gone = [device_id for device_id in device_ids
                    if not is_active(device_id)]
            for device_id in gone:
                con.execute(
                    "DELETE FROM native_push_subscriptions WHERE device_id = ?",
                    (device_id,))
            con.commit()
            return len(gone)
        except Exception:
            con.rollback()
            raise
        finally:
            con.close()

    def plan_batch(self, events, current_head_event_id):
        """Plan only events after the stored cursor; a fresh planner starts at head."""
        head = _head_id(current_head_event_id)
        indexed_events = []
        try:
            event_iterator = iter(events)
        except TypeError:
            event_iterator = iter(())
        for event in event_iterator:
            if not isinstance(event, dict):
                continue
            event_id = _event_id(event.get("id", event.get("seq")))
            if event_id is not None:
                indexed_events.append((event_id, event))

        con = self._connect()
        plans = []
        try:
            con.execute("BEGIN IMMEDIATE")
            state = con.execute(
                "SELECT event_cursor FROM native_push_sender_state WHERE sender_id = ?",
                (SENDER_ID,),
            ).fetchone()
            if state is None:
                con.execute(
                    "INSERT INTO native_push_sender_state(sender_id, event_cursor) "
                    "VALUES (?, ?)",
                    (SENDER_ID, head),
                )
                cursor = head
            else:
                cursor = state["event_cursor"]
            registrations = [
                dict(row) for row in con.execute(
                    "SELECT device_token, platform, topic, preferences_json, "
                    "show_task_names FROM native_push_subscriptions"
                )
            ]
            registrations = [
                registration for registration in registrations
                if self._valid_registration(registration)
            ]
            for registration in registrations:
                registration["registration_key"] = _registration_key(
                    registration["device_token"],
                    registration["platform"],
                    registration["topic"],
                )
            registrations.sort(key=lambda item: item["registration_key"])

            next_cursor = cursor
            for event_id, event in sorted(indexed_events, key=lambda item: item[0]):
                if event_id <= cursor:
                    continue
                next_cursor = max(next_cursor, event_id)
                kind = worthy_kind(event)
                if kind is None:
                    continue
                for registration in registrations:
                    preferences = _preferences_from_row(registration)
                    if preferences is None or not preferences[kind]:
                        continue
                    plan = _payload_for(
                        event, event_id, kind, registration, preferences)
                    if plan is None:
                        continue
                    inserted = con.execute(
                        "INSERT OR IGNORE INTO native_push_event_records"
                        " (registration_key, event_id, event_kind) VALUES (?, ?, ?)",
                        (registration["registration_key"], event_id, kind),
                    )
                    if inserted.rowcount == 1:
                        plans.append(plan)

            if next_cursor > cursor:
                con.execute(
                    "UPDATE native_push_sender_state SET event_cursor = ? "
                    "WHERE sender_id = ? AND event_cursor < ?",
                    (next_cursor, SENDER_ID, next_cursor),
                )
            con.commit()
            return plans
        except Exception:
            con.rollback()
            raise
        finally:
            con.close()


class NativePushDeliveryHandler:
    """Deliver one existing plan through an injected, prompt-returning transport."""

    def __init__(self, planner, transport):
        if not isinstance(planner, NativePushPlanner):
            raise TypeError("planner must be a NativePushPlanner")
        if not callable(getattr(transport, "send", None)):
            raise TypeError("transport must provide send(plan)")
        self.planner = planner
        self.transport = transport

    def _connect(self):
        con = self.planner._connect()
        con.execute(
            "CREATE TABLE IF NOT EXISTS native_push_delivery_outcomes ("
            " registration_key TEXT NOT NULL,"
            " event_id INTEGER NOT NULL CHECK(event_id > 0),"
            " event_kind TEXT NOT NULL,"
            " status TEXT NOT NULL CHECK(status IN "
            " ('in_progress', 'sent', 'transient_exhausted',"
            "  'dead_registration', 'permanent_failure')),"
            " attempt_count INTEGER NOT NULL CHECK(attempt_count >= 0),"
            " PRIMARY KEY(registration_key, event_id))"
        )
        con.commit()
        return con

    @staticmethod
    def _plan_identity(plan):
        if not isinstance(plan, PlannedNativeNotification):
            raise TypeError("plan must be a PlannedNativeNotification")
        kind = plan.payload.get("event_kind") if isinstance(plan.payload, dict) else None
        if kind not in _COPY or _event_id(plan.event_id) is None:
            raise ValueError("plan identity is invalid")
        registration_key = _registration_key(
            plan.device_token, plan.platform, plan.topic
        )
        return registration_key, plan.event_id, kind

    def _claim(self, plan):
        registration_key, event_id, kind = self._plan_identity(plan)
        con = self._connect()
        try:
            con.execute("BEGIN IMMEDIATE")
            existing = con.execute(
                "SELECT status, attempt_count FROM native_push_delivery_outcomes "
                "WHERE registration_key = ? AND event_id = ?",
                (registration_key, event_id),
            ).fetchone()
            if existing is not None:
                con.commit()
                return DeliveryOutcome(existing["status"], existing["attempt_count"])
            con.execute(
                "INSERT INTO native_push_delivery_outcomes"
                " (registration_key, event_id, event_kind, status, attempt_count)"
                " VALUES (?, ?, ?, 'in_progress', 0)",
                (registration_key, event_id, kind),
            )
            con.commit()
            return None
        except Exception:
            con.rollback()
            raise
        finally:
            con.close()

    def _record_attempt(self, plan, attempt):
        registration_key, event_id, _ = self._plan_identity(plan)
        con = self._connect()
        try:
            con.execute("BEGIN IMMEDIATE")
            updated = con.execute(
                "UPDATE native_push_delivery_outcomes SET attempt_count = ? "
                "WHERE registration_key = ? AND event_id = ? "
                "AND status = 'in_progress' AND attempt_count < ?",
                (attempt, registration_key, event_id, MAX_DELIVERY_ATTEMPTS),
            )
            if updated.rowcount != 1:
                raise RuntimeError("delivery attempt could not be recorded")
            con.commit()
        except Exception:
            con.rollback()
            raise
        finally:
            con.close()

    def _finish(self, plan, status, attempts):
        registration_key, event_id, _ = self._plan_identity(plan)
        con = self._connect()
        try:
            con.execute("BEGIN IMMEDIATE")
            updated = con.execute(
                "UPDATE native_push_delivery_outcomes SET status = ?, "
                "attempt_count = ? WHERE registration_key = ? AND event_id = ? "
                "AND status = 'in_progress'",
                (status, attempts, registration_key, event_id),
            )
            if updated.rowcount != 1:
                raise RuntimeError("delivery outcome could not be recorded")
            if status == "dead_registration":
                con.execute(
                    "DELETE FROM native_push_subscriptions "
                    "WHERE device_token = ? AND platform = ? AND topic = ?",
                    (plan.device_token, plan.platform, plan.topic),
                )
            con.commit()
            return DeliveryOutcome(status, attempts)
        except Exception:
            con.rollback()
            raise
        finally:
            con.close()

    def deliver(self, plan):
        """Invoke the injected transport at most three times, only in this call."""
        existing = self._claim(plan)
        if existing is not None:
            return existing

        for attempt in range(1, MAX_DELIVERY_ATTEMPTS + 1):
            self._record_attempt(plan, attempt)
            try:
                result = self.transport.send(plan)
            except Exception:
                result = TransportResult("permanent_failure")

            transport_status = (
                result.status
                if isinstance(result, TransportResult)
                and isinstance(result.status, str)
                and result.status in _TRANSPORT_OUTCOMES
                else "permanent_failure"
            )
            if transport_status == "success":
                return self._finish(plan, "sent", attempt)
            if transport_status == "dead_registration":
                return self._finish(plan, "dead_registration", attempt)
            if transport_status == "permanent_failure":
                return self._finish(plan, "permanent_failure", attempt)
            if attempt == MAX_DELIVERY_ATTEMPTS:
                return self._finish(plan, "transient_exhausted", attempt)

        raise RuntimeError("delivery ended without a recorded outcome")
