#!/usr/bin/env python3
"""Synthetic fixture checks for shared bridge and doctor settings."""

import json
import importlib
import ntpath
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import doctor
import settings


HERE = os.path.dirname(os.path.abspath(__file__))
BRIDGE = os.path.join(HERE, "bridge.py")
DOCTOR = os.path.join(HERE, "doctor.py")
FIXTURE_SECRET = "settings-fixture-only-secret"


def create_database(path):
    connection = sqlite3.connect(path)
    try:
        for table, required_columns in doctor.REQUIRED_COLUMNS.items():
            definitions = [
                '"{}" INTEGER PRIMARY KEY'.format(column)
                if column == "id"
                else '"{}" TEXT'.format(column)
                for column in required_columns
            ]
            connection.execute('CREATE TABLE "{}" ({})'.format(
                table, ", ".join(definitions)))
        connection.commit()
    finally:
        connection.close()


class SettingsProbe(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = self.temporary.name
        self.config_path = os.path.join(self.root, "bridge-settings.json")

    def tearDown(self):
        self.temporary.cleanup()

    def write_config(self, value):
        with open(self.config_path, "w", encoding="utf-8") as handle:
            json.dump(value, handle)
        return self.config_path

    def env(self, **values):
        result = {"BRIDGE_CONFIG_FILE": self.config_path}
        result.update(values)
        return result

    def resolve(self, environ=None, **kwargs):
        return settings.resolve_settings(
            self.env() if environ is None else environ,
            home_dir=self.root,
            **kwargs
        )

    def test_config_only_applies_each_eligible_category(self):
        self.write_config({
            "database_path": "board-file.sqlite",
            "port": 18791,
            "identity": {
                "id": "sample-id",
                "name": "sample-name",
                "role": "sample-role",
            },
            "extra_output_roots": ["first-output", "second-output"],
        })
        resolved = self.resolve()
        self.assertEqual(
            os.path.join(self.root, "board-file.sqlite"),
            resolved["database_path"])
        self.assertEqual(18791, resolved["port"])
        self.assertEqual({
            "id": "sample-id",
            "name": "sample-name",
            "role": "sample-role",
        }, resolved["identity"])
        self.assertEqual([
            os.path.join(self.root, "first-output"),
            os.path.join(self.root, "second-output"),
        ], resolved["extra_roots"])
        self.assertTrue(resolved["config_present"])

    def test_environment_overrides_each_eligible_setting(self):
        self.write_config({
            "database_path": "config-board.sqlite",
            "port": 18791,
            "identity": {"id": "config-id", "name": "config-name",
                         "role": "config-role"},
            "extra_output_roots": ["config-output"],
        })
        cases = (
            ({"BRIDGE_DB": "environment-board.sqlite"},
             "database_path", "environment-board.sqlite"),
            ({"BRIDGE_PORT": "18792"}, "port", 18792),
            ({"BRIDGE_ENV_ID": "environment-id"},
             ("identity", "id"), "environment-id"),
            ({"BRIDGE_ENV_NAME": "environment-name"},
             ("identity", "name"), "environment-name"),
            ({"BRIDGE_ENV_ROLE": "environment-role"},
             ("identity", "role"), "environment-role"),
            ({"BRIDGE_EXTRA_ROOTS": os.pathsep.join(
                ("environment-one", "environment-two"))},
             "extra_roots", ["environment-one", "environment-two"]),
        )
        for override, key, expected in cases:
            with self.subTest(setting=key):
                resolved = self.resolve(self.env(**override))
                actual = resolved[key[0]][key[1]] if isinstance(
                    key, tuple) else resolved[key]
                if key == "extra_roots":
                    expected = list(expected)
                self.assertEqual(expected, actual)

    def test_empty_environment_values_do_not_mask_config(self):
        self.write_config({
            "database_path": "board.sqlite",
            "port": 18791,
            "identity": {"id": "id", "name": "name", "role": "role"},
            "extra_output_roots": ["listed-output"],
        })
        resolved = self.resolve(self.env(
            BRIDGE_DB=" ",
            BRIDGE_PORT="",
            BRIDGE_ENV_ID=" ",
            BRIDGE_ENV_NAME="",
            BRIDGE_ENV_ROLE=" ",
            BRIDGE_EXTRA_ROOTS="",
        ))
        self.assertEqual(os.path.join(self.root, "board.sqlite"),
                         resolved["database_path"])
        self.assertEqual(18791, resolved["port"])
        self.assertEqual({"id": "id", "name": "name", "role": "role"},
                         resolved["identity"])
        self.assertEqual([os.path.join(self.root, "listed-output")],
                         resolved["extra_roots"])

    def test_legacy_environment_and_empty_rules_are_preserved(self):
        resolved = settings.resolve_settings(
            {
                "BRIDGE_DB": " legacy-board.sqlite ",
                "BRIDGE_PORT": "18793",
                "BRIDGE_ENV_ID": " legacy-id ",
                "BRIDGE_ENV_NAME": " legacy-name ",
                "BRIDGE_ENV_ROLE": " legacy-role ",
                "BRIDGE_EXTRA_ROOTS": os.pathsep.join(
                    (" first-output ", " ", "second-output")),
            },
            home_dir=self.root,
        )
        self.assertIsNone(resolved["config_path"])
        self.assertEqual("legacy-board.sqlite", resolved["database_path"])
        self.assertEqual(18793, resolved["port"])
        self.assertEqual({
            "id": "legacy-id",
            "name": "legacy-name",
            "role": "legacy-role",
        }, resolved["identity"])
        self.assertEqual([" first-output ", "second-output"],
                         resolved["extra_roots"])
        empty_port = settings.resolve_settings(
            {"BRIDGE_PORT": "not-a-number", "BRIDGE_DB": " "},
            home_dir=self.root,
        )
        self.assertEqual(8791, empty_port["port"])
        self.assertTrue(empty_port["port_error"])
        self.assertEqual(
            os.path.join(os.path.expandvars(r"%LOCALAPPDATA%\hermes"),
                         "kanban.db"),
            empty_port["database_path"],
        )

    def test_legacy_default_root_and_config_opt_in(self):
        windows_env = {
            "USERPROFILE": "fixture-profile",
            "LOCALAPPDATA": "fixture-local-data",
        }
        legacy = settings.resolve_settings(
            windows_env,
            home_dir="fixture-home",
            path_module=ntpath,
            isdir_fn=lambda path: path == ntpath.join(
                "fixture-profile", "Hermes-Team"),
        )
        self.assertEqual([
            ntpath.join("fixture-profile", "Hermes-Team")],
            legacy["extra_roots"])
        self.assertEqual(
            ntpath.join("fixture-local-data", "hermes", "kanban.db"),
            legacy["database_path"])

        self.write_config({})
        configured = self.resolve(
            self.env(USERPROFILE=self.root),
            profile_home_override=self.root,
        )
        self.assertEqual([], configured["extra_roots"])
        self.assertNotIn(self.root, configured["content_roots"])

    def test_listed_roots_are_honored_but_profile_root_is_not(self):
        self.write_config({"extra_output_roots": [
            self.root, "listed-output",
        ]})
        resolved = self.resolve(
            self.env(),
            profile_home_override=self.root,
        )
        self.assertEqual([os.path.join(self.root, "listed-output")],
                         resolved["extra_roots"])
        self.assertNotIn(self.root, resolved["content_roots"])

    def test_missing_default_config_keeps_legacy_mode(self):
        resolved = settings.resolve_settings(
            {},
            home_dir=self.root,
        )
        self.assertFalse(resolved["config_present"])
        self.assertIsNone(resolved["config_path"])

    def test_explicit_missing_config_is_an_error(self):
        with self.assertRaisesRegex(settings.SettingsError, "is missing"):
            self.resolve(self.env())

    def test_unreadable_config_is_an_error(self):
        os.mkdir(self.config_path)
        with self.assertRaisesRegex(settings.SettingsError, "could not be read"):
            self.resolve()

    def test_malformed_config_is_an_error(self):
        with open(self.config_path, "w", encoding="utf-8") as handle:
            handle.write('{"port":')
        with self.assertRaisesRegex(settings.SettingsError, "malformed"):
            self.resolve()

    def test_duplicate_config_key_is_an_error(self):
        with open(self.config_path, "w", encoding="utf-8") as handle:
            handle.write('{"port": 1000, "port": 2000}')
        with self.assertRaisesRegex(settings.SettingsError, "malformed"):
            self.resolve()

    def test_wrong_types_are_rejected(self):
        invalid_values = (
            {"database_path": 42},
            {"port": True},
            {"identity": ["not", "an", "object"]},
            {"identity": {"name": 7}},
            {"extra_output_roots": "not-a-list"},
            {"extra_output_roots": ["", "valid"]},
        )
        for value in invalid_values:
            with self.subTest(value=value):
                self.write_config(value)
                with self.assertRaises(settings.SettingsError):
                    self.resolve()

    def test_unknown_key_is_rejected_without_partial_application(self):
        self.write_config({
            "database_path": "would-be-applied.sqlite",
            "unknown_setting": True,
        })
        with self.assertRaisesRegex(settings.SettingsError, "unknown setting"):
            self.resolve()

    def test_out_of_range_ports_are_rejected_without_partial_application(self):
        for port in (0, 65536, -1):
            with self.subTest(port=port):
                self.write_config({"database_path": "would-be-applied.sqlite",
                                   "port": port})
                with self.assertRaisesRegex(settings.SettingsError, "port"):
                    self.resolve()

    def test_environment_only_keys_are_rejected(self):
        keys = (
            "token",
            "BRIDGE_PAIRING_DB",
            "pairing_store_path",
            "BRIDGE_PAIRING_RATE_GLOBAL",
            "BRIDGE_TAILNET_IP",
            "bind_address",
            "BRIDGE_PUSH_DB",
            "BRIDGE_CONFIG_FILE",
        )
        for key in keys:
            with self.subTest(key=key):
                self.write_config({key: "fixture-only-value"})
                with self.assertRaisesRegex(
                        settings.SettingsError, "environment-only"):
                    self.resolve()

    def test_explicit_environment_only_settings_fail_plainly_everywhere(self):
        environment = dict(os.environ)
        for key in (
                "BRIDGE_TOKEN", "BRIDGE_PAIRING_DB", "BRIDGE_PORT",
                "BRIDGE_DB", "BRIDGE_EXTRA_ROOTS", "BRIDGE_ENV_ID",
                "BRIDGE_ENV_NAME", "BRIDGE_ENV_ROLE", "BRIDGE_CONFIG_FILE"):
            environment.pop(key, None)
        environment["BRIDGE_CONFIG_FILE"] = self.config_path
        environment["BRIDGE_TOKEN"] = ""
        expected = (
            "The settings file names an environment-only setting. "
            "Remove that setting; it cannot be stored in this file.")
        for key in (
                "token", "BRIDGE_PAIRING_DB",
                "BRIDGE_PAIRING_RATE_GLOBAL", "BRIDGE_TAILNET_IP",
                "BRIDGE_PUSH_DB"):
            with self.subTest(key=key):
                self.write_config({key: FIXTURE_SECRET})
                doctor_process = subprocess.run(
                    [sys.executable, "-B", DOCTOR, "--skip-port-check"],
                    cwd=HERE, env=environment, text=True, capture_output=True,
                    timeout=8,
                )
                bridge_process = subprocess.run(
                    [sys.executable, "-B", BRIDGE],
                    cwd=HERE, env=environment, text=True, capture_output=True,
                    timeout=8,
                )
                self.assertEqual(1, doctor_process.returncode)
                self.assertIn("Configuration: needs attention — " + expected,
                              doctor_process.stdout)
                self.assertEqual(2, bridge_process.returncode)
                self.assertIn("Configuration error: " + expected,
                              bridge_process.stderr)
                combined = doctor_process.stdout + doctor_process.stderr + \
                    bridge_process.stdout + bridge_process.stderr
                self.assertNotIn(FIXTURE_SECRET, combined)
                self.assertNotIn("Traceback", combined)

    def test_windows_hermes_database_layout_is_derived_and_checked(self):
        resolved = settings.resolve_settings(
            {
                "LOCALAPPDATA": "fixture-local-data",
                "USERPROFILE": "fixture-profile",
            },
            home_dir="fixture-home",
            path_module=ntpath,
            isdir_fn=lambda _path: False,
        )
        self.assertEqual(
            ntpath.join("fixture-local-data", "hermes", "kanban.db"),
            resolved["database_path"])
        self.assertEqual(ntpath.join("fixture-local-data", "hermes"),
                         resolved["home"])

    def test_database_discovery_reports_found_file(self):
        database = os.path.join(self.root, "board.sqlite")
        create_database(database)
        ok, message = doctor.check_database({"database_path": database})
        self.assertTrue(ok)
        self.assertIn("opens read-only", message)

    def test_database_discovery_reports_missing_file(self):
        database = os.path.join(self.root, "missing.sqlite")
        ok, message = doctor.check_database({"database_path": database})
        self.assertFalse(ok)
        self.assertIn("was not found", message)

    def test_database_discovery_reports_non_file(self):
        ok, message = doctor.check_database({"database_path": self.root})
        self.assertFalse(ok)
        self.assertIn("is not a file", message)

    def test_database_discovery_reports_unreadable_file(self):
        database = os.path.join(self.root, "unreadable.sqlite")
        create_database(database)

        def denied_open(*_args, **_kwargs):
            raise PermissionError()

        ok, message = doctor.check_database(
            {"database_path": database}, open_fn=denied_open)
        self.assertFalse(ok)
        self.assertIn("could not be opened read-only", message)

    def test_doctor_bridge_and_shared_resolver_agree(self):
        self.write_config({
            "database_path": "board.sqlite",
            "port": 18801,
            "identity": {"id": "sample-id", "name": "sample-name",
                         "role": "sample-role"},
            "extra_output_roots": ["sample-output"],
        })
        environment = self.env(
            BRIDGE_DB="environment-board.sqlite",
            BRIDGE_PORT="18802",
            BRIDGE_ENV_NAME="environment-name",
        )
        shared = settings.resolve_settings(
            environment, home_dir=self.root)
        doctor_shared = doctor.resolve_settings(
            environment, home_dir=self.root)
        for key in ("database_path", "port", "identity", "extra_roots",
                    "content_roots"):
            self.assertEqual(shared[key], doctor_shared[key])

        process_env = dict(os.environ)
        for key in (
                "BRIDGE_DB", "BRIDGE_PORT", "BRIDGE_ENV_ID",
                "BRIDGE_ENV_NAME", "BRIDGE_ENV_ROLE", "BRIDGE_EXTRA_ROOTS",
                "BRIDGE_TOKEN", "BRIDGE_PAIRING_DB"):
            process_env.pop(key, None)
        process_env.update(environment)
        process = subprocess.run(
            [
                sys.executable, "-B", "-c",
                "import json, bridge; print(json.dumps({"
                "'database_path': bridge.DB, 'port': bridge.PORT, "
                "'identity': {'id': bridge.ENV_ID, 'name': bridge.ENV_NAME, "
                "'role': bridge.ENV_ROLE}, "
                "'extra_roots': bridge.AGENT_ROOTS, "
                "'content_roots': bridge.CONTENT_ROOTS}))",
            ],
            cwd=HERE, env=process_env, text=True, capture_output=True,
            timeout=8,
        )
        self.assertEqual(0, process.returncode, process.stderr)
        bridge_values = json.loads(process.stdout.splitlines()[-1])
        for key in ("database_path", "port", "identity", "extra_roots",
                    "content_roots"):
            self.assertEqual(shared[key], bridge_values[key])

    def test_doctor_reports_config_path_and_pairing_state_without_values(self):
        database = os.path.join(self.root, "board.sqlite")
        create_database(database)
        self.write_config({"database_path": database})
        environment = dict(os.environ)
        environment.update(self.env(
            BRIDGE_TOKEN=FIXTURE_SECRET,
            BRIDGE_PAIRING_DB=os.path.join(self.root, "pairing.sqlite"),
            BRIDGE_EXTRA_ROOTS="",
        ))
        process = subprocess.run(
            [sys.executable, "-B", DOCTOR, "--skip-port-check"],
            cwd=HERE, env=environment, text=True, capture_output=True,
            timeout=8,
        )
        self.assertIn(
            "Settings file: OK — {}".format(self.config_path),
            process.stdout)
        self.assertIn("Pairing storage: OK — configured.", process.stdout)
        self.assertNotIn(FIXTURE_SECRET, process.stdout)
        self.assertNotIn("pairing.sqlite", process.stdout)
        self.assertNotIn("Traceback", process.stdout + process.stderr)

    def test_never_served_files_stay_refused_inside_each_configured_root(self):
        roots = [
            os.path.join(self.root, "workspace-root"),
            os.path.join(self.root, "log-root"),
            os.path.join(self.root, "attachment-root"),
            os.path.join(self.root, "listed-root"),
        ]
        for root in roots:
            os.makedirs(root)
        self.write_config({"extra_output_roots": [roots[-1]]})
        environment = {
            "BRIDGE_CONFIG_FILE": self.config_path,
            "BRIDGE_WORKSPACES_ROOT": roots[0],
            "BRIDGE_LOG_ROOT": roots[1],
            "BRIDGE_ATTACH_ROOT": roots[2],
            "BRIDGE_TOKEN": "",
        }
        with mock.patch.dict(os.environ, environment, clear=True):
            bridge = importlib.import_module("bridge")
            try:
                self.assertEqual(roots, bridge.CONTENT_ROOTS)
                for root in bridge.CONTENT_ROOTS:
                    denied_file = os.path.join(root, ".env")
                    with open(denied_file, "w", encoding="utf-8") as handle:
                        handle.write("synthetic fixture only")
                    status, _response = bridge._serve_file(
                        {"content_type": "text/plain"},
                        denied_file,
                        bridge.CONTENT_ROOTS,
                    )
                    self.assertEqual(403, status)
            finally:
                sys.modules.pop("bridge", None)


if __name__ == "__main__":
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(SettingsProbe)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    sys.exit(0 if result.wasSuccessful() else 1)
