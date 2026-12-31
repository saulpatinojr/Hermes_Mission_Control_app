"""Shared, fail-closed settings resolution for the bridge and its doctor."""

import json
import ntpath
import os
import re


DEFAULT_PORT = 8791
CONFIG_PATH_ENV = "BRIDGE_CONFIG_FILE"
CONFIG_DIRECTORY = ".config"
CONFIG_FOLDER = "mission-control-bridge"
CONFIG_FILENAME = "bridge.json"
CONFIG_KEYS = {
    "database_path",
    "port",
    "identity",
    "extra_output_roots",
}
IDENTITY_KEYS = {"id", "name", "role"}
ENVIRONMENT_ONLY_KEYS = {
    "BRIDGE_TOKEN",
    "BRIDGE_CONFIG_FILE",
    "BRIDGE_PAIRING_DB",
    "BRIDGE_TAILNET_IP",
    "BRIDGE_LOG_ROOT",
    "BRIDGE_WORKSPACES_ROOT",
    "BRIDGE_ATTACH_ROOT",
    "BRIDGE_PUSH_DB",
    "BRIDGE_VAPID_PUBLIC_KEY",
    "BRIDGE_APNS_KEY_FILE",
    "BRIDGE_APNS_KEY_ID",
    "BRIDGE_APNS_TEAM_ID",
    "BRIDGE_APNS_SANDBOX",
    "BRIDGE_SPINE_BUFFER",
    "BRIDGE_SPINE_POLL_SECONDS",
    "BRIDGE_SPINE_HEARTBEAT_SECONDS",
    "BRIDGE_SPINE_MAX_STREAMS",
    "BRIDGE_DEVICE_STREAM_RECHECK_SECONDS",
    "BRIDGE_PAIRING_RATE_WINDOW_SECONDS",
    "BRIDGE_PAIRING_RATE_PER_SOURCE",
    "BRIDGE_PAIRING_RATE_GLOBAL",
    "BRIDGE_PLUGINS_ROOT",
    "BRIDGE_HERMES_BIN",
    "BRIDGE_ALLOWED_ORIGINS",
    "LOCALAPPDATA",
    "USERPROFILE",
    "HOME",
    "HOMEDRIVE",
    "HOMEPATH",
    "PATH",
    "PATHEXT",
    "NoDefaultCurrentDirectoryInExePath",
}
_ENV_ONLY_NORMALIZED = {
    re.sub(r"[^a-z0-9]", "", key.lower())
    for key in ENVIRONMENT_ONLY_KEYS
}
_ENV_ONLY_NORMALIZED.update({
    "token", "secret", "credential", "password", "pairingstore",
    "pairingratelimits", "bindaddress", "tailnetaddress",
})
_PERCENT_VARIABLE = re.compile(r"%([^%]+)%")


class SettingsError(ValueError):
    """A plain, safe-to-display configuration or setting error."""


def _expand_windows_variables(value, environ):
    return _PERCENT_VARIABLE.sub(
        lambda match: environ.get(match.group(1), match.group(0)), value)


def _legacy_home(environ, path_module):
    template = r"%LOCALAPPDATA%\hermes"
    if path_module is ntpath:
        return _expand_windows_variables(template, environ)
    # This matches the bridge's existing non-Windows expandvars behavior.
    return os.path.expandvars(template)


def _profile_home(environ, path_module):
    template = r"%USERPROFILE%"
    if path_module is ntpath:
        return _expand_windows_variables(template, environ)
    # This matches the bridge's existing non-Windows expandvars behavior.
    return os.path.expandvars(template)


def _default_config_path(home_dir, path_module):
    return path_module.join(
        home_dir, CONFIG_DIRECTORY, CONFIG_FOLDER, CONFIG_FILENAME)


def _unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate setting")
        result[key] = value
    return result


def _reject_json_constant(_value):
    raise ValueError("invalid number")


def _environment_only_key(key):
    normalized = re.sub(r"[^a-z0-9]", "", key.lower())
    return (normalized in _ENV_ONLY_NORMALIZED
            or any(part in normalized for part in (
                "token", "secret", "credential", "password",
                "pairingstore", "pairingrate", "tailnet",
                "bindaddress", "push", "vapid", "apns",
            )))


def _contains_environment_only_key(value):
    if isinstance(value, dict):
        for key, child in value.items():
            if _environment_only_key(key):
                return True
            if _contains_environment_only_key(child):
                return True
    elif isinstance(value, list):
        return any(_contains_environment_only_key(child) for child in value)
    return False


def _validate_config_value(data):
    if not isinstance(data, dict):
        raise SettingsError(
            "The settings file must contain a JSON object.")

    if _contains_environment_only_key(data):
        raise SettingsError(
            "The settings file names an environment-only setting. "
            "Remove that setting; it cannot be stored in this file.")
    unknown = set(data) - CONFIG_KEYS
    if unknown:
        raise SettingsError(
            "The settings file contains an unknown setting. "
            "Remove it or use a documented setting.")

    if "database_path" in data:
        value = data["database_path"]
        if not isinstance(value, str) or not value.strip():
            raise SettingsError(
                "The database setting must be a non-empty text value.")
    if "port" in data:
        value = data["port"]
        if type(value) is not int or not 1 <= value <= 65535:
            raise SettingsError(
                "The configured port must be a whole number from 1 to 65535.")
    if "identity" in data:
        value = data["identity"]
        if not isinstance(value, dict):
            raise SettingsError(
                "The identity setting must be an object with text labels.")
        if set(value) - IDENTITY_KEYS:
            raise SettingsError(
                "The identity setting contains an unknown label.")
        if any(not isinstance(label, str) for label in value.values()):
            raise SettingsError(
                "Identity labels must be text values.")
    if "extra_output_roots" in data:
        roots = data["extra_output_roots"]
        if not isinstance(roots, list) or any(
                not isinstance(root, str) or not root.strip()
                for root in roots):
            raise SettingsError(
                "Extra output folders must be a list of non-empty text values.")
    return data


def _read_config(path, explicitly_selected, open_fn):
    try:
        with open_fn(path, "r", encoding="utf-8") as handle:
            raw = json.load(
                handle,
                object_pairs_hook=_unique_object,
                parse_constant=_reject_json_constant,
            )
    except FileNotFoundError:
        if explicitly_selected:
            raise SettingsError(
                "The selected settings file is missing. Check its location.") from None
        return None
    except (OSError, UnicodeError):
        raise SettingsError(
            "The settings file could not be read. Check file access.") from None
    except (ValueError, TypeError):
        raise SettingsError(
            "The settings file is malformed. Check its JSON syntax.") from None
    return _validate_config_value(raw)


def _canonical(path, path_module):
    try:
        return path_module.normcase(path_module.realpath(path))
    except (OSError, ValueError):
        return path_module.normcase(path_module.normpath(path))


def _without_profile_root(roots, profile_home, path_module):
    if not profile_home or "%" in profile_home:
        return list(roots)
    profile = _canonical(profile_home, path_module)
    return [root for root in roots if _canonical(root, path_module) != profile]


def _parse_environment_roots(environ, path_separator):
    return [
        root
        for root in environ.get("BRIDGE_EXTRA_ROOTS", "").split(path_separator)
        if root.strip()
    ]


def _default_agent_roots(profile_home, path_module, isdir_fn):
    candidate = path_module.join(profile_home, "Hermes-Team")
    return [candidate] if isdir_fn(candidate) else []


def _read_config_path(environ, home_dir, path_module, open_fn):
    explicit = environ.get(CONFIG_PATH_ENV, "").strip()
    selected = bool(explicit)
    path = explicit or _default_config_path(home_dir, path_module)
    if not path_module.isabs(path):
        path = path_module.abspath(path)
    return path, _read_config(path, selected, open_fn)


def resolve_settings(environ=None, home_dir=None, path_module=None,
                     open_fn=None, isdir_fn=None,
                     profile_home_override=None):
    """Resolve all settings shared by bridge.py and doctor.py.

    Test hooks are injectable so path discovery and precedence can be tested
    with synthetic fixtures without changing the process environment.
    """
    env = os.environ if environ is None else environ
    paths = os.path if path_module is None else path_module
    open_file = open if open_fn is None else open_fn
    isdir = os.path.isdir if isdir_fn is None else isdir_fn

    if home_dir is None:
        user_home = os.path.expanduser("~")
    else:
        user_home = home_dir
    config_path, config = _read_config_path(
        env, user_home, paths, open_file)
    config_present = config is not None
    config = {} if config is None else config
    config_directory = paths.dirname(config_path)

    home = _legacy_home(env, paths)
    default_database = paths.join(home, "kanban.db")
    configured_database = config.get("database_path")
    if isinstance(configured_database, str):
        configured_database = configured_database.strip()
        if not paths.isabs(configured_database):
            configured_database = paths.normpath(paths.join(
                config_directory, configured_database))
    env_database = env.get("BRIDGE_DB", "").strip()
    database_path = env_database or configured_database or default_database

    port_error = None
    port_source = "default"
    raw_port = env.get("BRIDGE_PORT", "").strip()
    if raw_port:
        port_source = "environment"
        try:
            port = int(raw_port)
        except ValueError:
            if config_present:
                raise SettingsError(
                    "The bridge port environment setting is invalid. "
                    "Use a whole number from 1 to 65535.") from None
            port = DEFAULT_PORT
            port_error = (
                "use a whole number from 1 to 65535; non-numeric text silently "
                "falls back to 8791.")
        else:
            if config_present and not 1 <= port <= 65535:
                raise SettingsError(
                    "The bridge port environment setting is invalid. "
                    "Use a whole number from 1 to 65535.")
            if not 1 <= port <= 65535:
                port_error = (
                    "choose a whole number from 1 to 65535; an out-of-range "
                    "value may stop the bridge from starting.")
    else:
        if "port" in config:
            port = config["port"]
            port_source = "configuration"
        else:
            port = DEFAULT_PORT

    config_identity = config.get("identity", {})
    identity = {}
    for key, env_name in (
            ("id", "BRIDGE_ENV_ID"),
            ("name", "BRIDGE_ENV_NAME"),
            ("role", "BRIDGE_ENV_ROLE")):
        value = env.get(env_name, "").strip()
        identity[key] = value or config_identity.get(key, "").strip()

    profile_home = (_profile_home(env, paths)
                    if profile_home_override is None
                    else profile_home_override)
    env_roots = _parse_environment_roots(env, os.pathsep)
    config_roots = config.get("extra_output_roots")
    if isinstance(config_roots, list):
        config_roots = [
            root.strip() if paths.isabs(root.strip())
            else paths.normpath(paths.join(
                config_directory, root.strip()))
            for root in config_roots
        ]

    if env_roots:
        extra_roots = env_roots
    elif config_present:
        extra_roots = config_roots or []
    else:
        extra_roots = _default_agent_roots(profile_home, paths, isdir)
    if config_present:
        extra_roots = _without_profile_root(
            extra_roots, profile_home, paths)

    log_root = env.get("BRIDGE_LOG_ROOT", "").strip() or paths.join(
        home, "kanban", "logs")
    workspaces_root = env.get("BRIDGE_WORKSPACES_ROOT", "").strip() or paths.join(
        home, "kanban", "workspaces")
    attachment_root = env.get("BRIDGE_ATTACH_ROOT", "").strip() or paths.join(
        home, "kanban", "attachments")
    content_roots = [
        workspaces_root, log_root, attachment_root, *extra_roots]
    if config_present:
        content_roots = _without_profile_root(
            content_roots, profile_home, paths)

    return {
        "config_path": config_path if config_present else None,
        "config_present": config_present,
        "home": home,
        "database_path": database_path,
        "port": port,
        "port_source": port_source,
        "port_error": port_error,
        "identity": identity,
        "extra_roots": list(extra_roots),
        "content_roots": list(content_roots),
        "profile_home": profile_home,
        "log_root": log_root,
        "workspaces_root": workspaces_root,
        "attachment_root": attachment_root,
        "pairing_store_configured": bool(
            env.get("BRIDGE_PAIRING_DB", "").strip()),
    }
