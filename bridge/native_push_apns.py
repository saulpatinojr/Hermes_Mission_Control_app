"""Sends the planned native notifications to Apple.

The planner in native_push_sender.py decides what is worth telling a phone
about. This module is the part that talks to Apple: it signs with the key the
owner created in their Apple developer account, posts each notification over
HTTP/2, and reports one of four plain outcomes back to the planner.

It is off unless the key settings are present, and it needs two libraries the
rest of the bridge does not (``httpx[http2]`` and ``cryptography``). When
either is missing the bridge runs exactly as before and says why in one line.

Nothing here logs or returns a phone's address, a notification's text, or any
part of the key. Printed reasons are Apple's own fixed words, or our own.
"""

import base64
import json
import os
import re
import threading
import time

try:
    from native_push_sender import (
        NativePushDeliveryHandler, NativePushPlanner, TransportResult)
except ImportError:
    from .native_push_sender import (
        NativePushDeliveryHandler, NativePushPlanner, TransportResult)


PRODUCTION_HOST = "https://api.push.apple.com"
SANDBOX_HOST = "https://api.sandbox.push.apple.com"
# Apple refuses a signature older than an hour and one renewed more often
# than every 20 minutes.
PROVIDER_TOKEN_SECONDS = 45 * 60
REQUEST_TIMEOUT_SECONDS = 10.0
RETRY_WAIT_SECONDS = 2.0
# Apple keeps trying an unreachable phone for this long, then drops it.
DELIVERY_WINDOW_SECONDS = 4 * 60 * 60
# After the bridge has been off, only recent news is worth a notification.
# Anything older is on the board already.
MAX_EVENT_AGE_SECONDS = 60 * 60
SERVICE_POLL_SECONDS = 2.0
SERVICE_ERROR_WAIT_SECONDS = 30.0

_APPLE_ID = re.compile(r"[A-Z0-9]{10}")
_REASON = re.compile(r"[A-Za-z]{1,64}")
_TRUE = frozenset(("1", "true", "yes", "on"))
_FALSE = frozenset(("", "0", "false", "no", "off"))
_TRANSIENT_REASONS = frozenset((
    "ExpiredProviderToken", "TooManyProviderTokenUpdates", "IdleTimeout",
))
_GONE_REASONS = frozenset(("Unregistered", "ExpiredToken"))

# The names the app shows, and every name the board may use for the same
# agent. ios/MissionControl/Models/AgentRoster.swift is the source for both;
# native_push_apns_probe.py fails if the lists drift apart.
AGENT_NAMES = {
    "cap": "Cap",
    "thor": "Thor",
    "doctorstrange": "Doctor Strange",
    "vision": "Vision",
    "wanda": "Wanda",
    "panther": "Panther",
    "antman": "Ant-Man",
    "spidey": "Spidey",
    "ironman": "Iron Man",
    "hulk": "Hulk",
    "hawkeye": "Hawkeye",
    "fury": "Fury",
    "widow": "Widow",
    "xavier": "Xavier",
    "beast": "Beast",
    "cyclops": "Cyclops",
    "dazzler": "Dazzler",
    "forge": "Forge",
    "tutor": "Tutor",
    "captainmarvel": "Captain Marvel",
    "watcher": "Watcher",
}
AGENT_ALIASES = {
    "agentic-orchestrator": "cap",
    "azure-cloud-architect": "thor",
    "aws-cloud-architect": "doctorstrange",
    "google-cloud-architect": "vision",
    "google-cloud-expert-designer": "wanda",
    "terraform-expert-engineer": "panther",
    "docker-senior-engineer": "antman",
    "github-expert-engineer": "spidey",
    "python-distinguished-engineer": "ironman",
    "typescript-distinguished-engineer": "hulk",
    "infrastructure-pr-reviewer": "hawkeye",
    "finops-professional-practitioner": "fury",
    "cloud-cybersecurity-engineer": "widow",
    "strategist": "xavier",
    "writer": "beast",
    "editor": "cyclops",
    "social": "dazzler",
    "finops-analyst": "forge",
    "training-teaching-lead": "tutor",
    "icm-knowledge-architect": "captainmarvel",
    "main-orchestrator": "watcher",
    "storm": "thor",
    "colossus": "doctorstrange",
    "sage": "vision",
    "magneto": "panther",
    "nightcrawler": "antman",
    "rogue": "spidey",
    "bishop": "fury",
    "psylocke": "widow",
    "loki": "beast",
    "default": "watcher",
}


class NotificationSetupError(ValueError):
    """Notifications can't be sent; the message is safe to show anyone."""


def agent_identity(source):
    """The agent's id in the app and the name to show, or (None, None)."""
    if not isinstance(source, str) or not source.strip():
        return None, None
    text = source.strip()
    lowered = text.lower()
    # The app finds an agent's picture by this exact id.
    agent_id = lowered if lowered in AGENT_NAMES else AGENT_ALIASES.get(lowered)
    if agent_id is None:
        return text, text
    return agent_id, AGENT_NAMES[agent_id]


class ApnsConfig:
    """The four settings, checked. ``repr`` never includes the key file."""

    def __init__(self, key_file, key_id, team_id, sandbox=False):
        self.key_file = key_file
        self.key_id = key_id
        self.team_id = team_id
        self.sandbox = sandbox

    def __repr__(self):
        return "ApnsConfig(sandbox={})".format(self.sandbox)

    @property
    def host(self):
        return SANDBOX_HOST if self.sandbox else PRODUCTION_HOST

    @classmethod
    def from_environment(cls, environ=None):
        """None when no setting is present; an error when only some are."""
        environ = os.environ if environ is None else environ
        values = {
            name: environ.get(name, "").strip()
            for name in ("BRIDGE_APNS_KEY_FILE", "BRIDGE_APNS_KEY_ID",
                         "BRIDGE_APNS_TEAM_ID")
        }
        if not any(values.values()):
            return None
        missing = sorted(name for name, value in values.items() if not value)
        if missing:
            raise NotificationSetupError(
                "{} must also be set".format(" and ".join(missing)))
        for name in ("BRIDGE_APNS_KEY_ID", "BRIDGE_APNS_TEAM_ID"):
            if _APPLE_ID.fullmatch(values[name]) is None:
                raise NotificationSetupError(
                    "{} must be the 10 capital letters and digits "
                    "Apple shows".format(name))
        sandbox = environ.get("BRIDGE_APNS_SANDBOX", "").strip().lower()
        if sandbox not in _TRUE and sandbox not in _FALSE:
            raise NotificationSetupError("BRIDGE_APNS_SANDBOX must be 1 or 0")
        if not os.path.isfile(values["BRIDGE_APNS_KEY_FILE"]):
            raise NotificationSetupError(
                "the file named by BRIDGE_APNS_KEY_FILE is not there")
        return cls(values["BRIDGE_APNS_KEY_FILE"],
                   values["BRIDGE_APNS_KEY_ID"],
                   values["BRIDGE_APNS_TEAM_ID"],
                   sandbox in _TRUE)


def _base64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


class ProviderToken:
    """The signature Apple checks on every request, renewed before it ages."""

    def __init__(self, config, clock=time.time):
        self._config = config
        self._clock = clock
        self._lock = threading.Lock()
        self._value = None
        self._made_at = 0.0
        try:
            from cryptography.hazmat.primitives import hashes, serialization
            from cryptography.hazmat.primitives.asymmetric import ec, utils
        except ImportError:
            raise NotificationSetupError(
                "the Python library cryptography is not installed") from None
        self._hashes, self._ec, self._utils = hashes, ec, utils
        try:
            with open(config.key_file, "rb") as handle:
                key = serialization.load_pem_private_key(
                    handle.read(65536), password=None)
        except (OSError, ValueError, TypeError):
            key = None
        if (not isinstance(key, ec.EllipticCurvePrivateKey)
                or key.curve.name != "secp256r1"):
            raise NotificationSetupError(
                "the file named by BRIDGE_APNS_KEY_FILE is not an Apple "
                "notification key")
        self._key = key

    def value(self):
        with self._lock:
            now = self._clock()
            age = now - self._made_at
            if self._value is None or not 0 <= age < PROVIDER_TOKEN_SECONDS:
                self._value = self._sign(int(now))
                self._made_at = now
            return self._value

    def discard(self):
        with self._lock:
            self._value = None

    def _sign(self, issued_at):
        header = {"alg": "ES256", "kid": self._config.key_id}
        claims = {"iss": self._config.team_id, "iat": issued_at}
        message = ".".join(
            _base64url(json.dumps(part, separators=(",", ":")).encode("utf-8"))
            for part in (header, claims))
        der = self._key.sign(
            message.encode("ascii"), self._ec.ECDSA(self._hashes.SHA256()))
        r, s = self._utils.decode_dss_signature(der)
        return message + "." + _base64url(
            r.to_bytes(32, "big") + s.to_bytes(32, "big"))


def outcome_for(status_code, reason):
    """Turn Apple's answer into one of the planner's four outcomes."""
    if status_code == 200:
        return "success"
    if status_code == 410 or reason in _GONE_REASONS:
        return "dead_registration"
    if status_code == 429 or status_code >= 500 or reason in _TRANSIENT_REASONS:
        return "transient_failure"
    # BadDeviceToken lands here on purpose. Apple also gives it when a phone
    # registered with the other Apple server, and deleting every phone over
    # one wrong setting would be worse than one wasted request.
    return "permanent_failure"


class ApnsTransport:
    """Posts one plan to Apple. Safe to reuse for the bridge's lifetime."""

    def __init__(self, config, client=None, clock=time.time,
                 sleep=time.sleep, report=None):
        self._config = config
        self._clock = clock
        self._sleep = sleep
        self._report = report or (lambda text: None)
        self._token = ProviderToken(config, clock)
        self._client = client if client is not None else self._make_client()

    @staticmethod
    def _make_client():
        try:
            import h2  # noqa: F401  (httpx needs it for HTTP/2)
            import httpx
        except ImportError:
            raise NotificationSetupError(
                "the Python library httpx[http2] is not installed") from None
        return httpx.Client(http2=True, timeout=REQUEST_TIMEOUT_SECONDS)

    def send(self, plan):
        headers = {
            "authorization": "bearer " + self._token.value(),
            "apns-topic": plan.topic,
            "apns-push-type": "alert",
            "apns-priority": "10",
            "apns-expiration": str(
                int(self._clock()) + DELIVERY_WINDOW_SECONDS),
            "content-type": "application/json",
        }
        try:
            response = self._client.post(
                self._config.host + "/3/device/" + plan.device_token,
                content=plan.payload_json, headers=headers)
            status_code = response.status_code
            reason = self._reason(response) if status_code != 200 else None
        except Exception:
            # An exception's text can hold the address, so it is never shown.
            self._report("Apple could not be reached")
            self._sleep(RETRY_WAIT_SECONDS)
            return TransportResult("transient_failure")
        outcome = outcome_for(status_code, reason)
        if outcome != "success":
            self._report("Apple answered {}{}".format(
                status_code, " " + reason if reason else ""))
        if reason == "ExpiredProviderToken":
            self._token.discard()
        if outcome == "transient_failure":
            self._sleep(RETRY_WAIT_SECONDS)
        return TransportResult(outcome)

    @staticmethod
    def _reason(response):
        try:
            reason = json.loads(response.content).get("reason")
        except (AttributeError, TypeError, ValueError):
            return None
        if isinstance(reason, str) and _REASON.fullmatch(reason):
            return reason
        return None


def planner_event(event, now):
    """A spine event in the planner's shape; old news keeps only its number."""
    seq = event.get("seq")
    created_at = event.get("created_at")
    if (not isinstance(created_at, (int, float))
            or now - created_at > MAX_EVENT_AGE_SECONDS):
        return {"id": seq}
    task = event.get("task") if isinstance(event.get("task"), dict) else {}
    payload = event.get("payload")
    source = payload.get("profile") if isinstance(payload, dict) else None
    if not isinstance(source, str) or not source.strip():
        source = task.get("assignee")
    agent_id, agent_name = agent_identity(source)
    return {
        "id": seq,
        "type": event.get("kind"),
        "payload": payload,
        "task_id": event.get("task_id"),
        "task_title": task.get("title"),
        "agent_id": agent_id,
        "agent_name": agent_name,
    }


class NativePushService:
    """Watches the event spine and sends what the planner picks."""

    def __init__(self, planner, transport, spine, device_is_active,
                 clock=time.time, report=None):
        self._planner = planner
        self._delivery = NativePushDeliveryHandler(planner, transport)
        self._spine = spine
        self._device_is_active = device_is_active
        self._clock = clock
        self._report = report or (lambda text: None)

    def run_once(self):
        """Send everything new. Returns how many Apple accepted."""
        # Read outside the spine's lock: a busy file must not hold up a phone.
        cursor = self._planner.cursor()
        with self._spine.cond:
            if not self._spine.loaded:
                return 0
            head = self._spine.head
            events = [] if cursor is None else [
                event for event in self._spine.ring if event["seq"] > cursor]
        if cursor is not None and cursor > head:
            # The board was replaced by a newer, shorter one.
            self._planner.restart_at(head)
            return 0
        if cursor is not None and not events:
            return 0
        # Access removed on the computer ends notifications too.
        self._planner.forget_devices_unless(self._device_is_active)
        now = self._clock()
        plans = self._planner.plan_batch(
            [planner_event(event, now) for event in events], head)
        return sum(
            self._delivery.deliver(plan).status == "sent" for plan in plans)

    def run_forever(self):
        while True:
            try:
                self.run_once()
                wait = SERVICE_POLL_SECONDS
            except Exception as exc:
                self._report("could not check for news ({})".format(
                    type(exc).__name__))
                wait = SERVICE_ERROR_WAIT_SECONDS
            time.sleep(wait)


def _print_report(text):
    print("NOTIFICATIONS " + text, flush=True)


def start(push_db, kanban_db, spine, device_is_active, environ=None,
          report=_print_report, transport=None):
    """Start sending when it is set up. Returns whether it started."""
    try:
        config = ApnsConfig.from_environment(environ)
        if config is None:
            return False
        service = NativePushService(
            NativePushPlanner(push_db, kanban_db),
            transport or ApnsTransport(config, report=report),
            spine, device_is_active, report=report)
    except (NotificationSetupError, ValueError) as exc:
        report("are off: {}".format(exc))
        return False
    threading.Thread(target=service.run_forever, daemon=True,
                     name="native-push-service").start()
    report("are on")
    return True
