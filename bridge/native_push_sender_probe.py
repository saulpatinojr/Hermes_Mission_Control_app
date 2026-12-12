#!/usr/bin/env python3
"""Fixture tests for the opt-in native notification planning core."""

import json
import os
import sqlite3
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO

from native_push_sender import (
    MAX_DELIVERY_ATTEMPTS,
    MAX_PAYLOAD_BYTES,
    DeliveryOutcome,
    NativePushDeliveryHandler,
    NativePushPlanner,
    TransportResult,
)


_PREFERENCES = {
    "finished": True,
    "stuck": True,
    "needs_approval": True,
    "failed": True,
    "time_sensitive_approval": False,
}
_DUMMY_DEVICE_TOKEN = "00" * 32


def event(event_id, event_type="completed", **overrides):
    value = {
        "id": event_id,
        "type": event_type,
        "agent_id": "storm",
        "agent_name": "Storm",
        "task_id": "sample-task",
        "task_title": "Sample task title",
        "message": "",
        "payload": None,
    }
    value.update(overrides)
    return value


class FakeTransport:
    """Captures plans in tests; it performs no network operation."""

    def __init__(self, results=None):
        self.plans = []
        self.results = list(results or [])

    def send(self, plan):
        self.plans.append(plan)
        if self.results:
            return self.results.pop(0)
        return TransportResult("success")


class NativePushSenderProbe(unittest.TestCase):
    def setUp(self):
        self.tempdir = tempfile.TemporaryDirectory()
        self.addCleanup(self.tempdir.cleanup)
        self.database = os.path.join(self.tempdir.name, "push-state.sqlite")
        self.kanban_database = os.path.join(self.tempdir.name, "kanban.sqlite")
        self.planner = NativePushPlanner(self.database, self.kanban_database)
        con = self.planner._connect()
        con.close()

    def add_registration(
        self,
        token=_DUMMY_DEVICE_TOKEN,
        *,
        platform="ios",
        topic="com.example.app",
        preferences=None,
        show_task_names=False,
    ):
        values = dict(_PREFERENCES)
        if preferences is not None:
            values.update(preferences)
        con = sqlite3.connect(self.database)
        try:
            con.execute(
                "INSERT INTO native_push_subscriptions"
                " (device_token, platform, topic, preferences_json,"
                " show_task_names, created_at, updated_at)"
                " VALUES (?, ?, ?, ?, ?, 1, 1)",
                (token, platform, topic, json.dumps(values), int(show_task_names)),
            )
            con.commit()
        finally:
            con.close()

    def test_plans_only_existing_worthy_signal_kinds(self):
        self.add_registration()
        self.planner.plan_batch([], current_head_event_id=10)
        events = [
            event(11, "completed"),
            event(12, "blocked"),
            event(13, "blocked", message="review-required: owner decision"),
            event(14, "blocked", payload={"reason": "review-required: approval"}),
            event(15, "gave_up"),
            event(16, "worker_lost"),
            event(17, "protocol_violation"),
            event(18, "crashed"),
            event(19, "heartbeat"),
            event(20, "claimed"),
            event(21, "spawned"),
            event(22, "rate_limited"),
            event(23, "worker_bound"),
            event(24, "promoted"),
            event(25, "assigned"),
            event(26, "commented"),
            event(27, "reclaimed"),
            event(28, "unblocked"),
            event(29, "created"),
            event(30, "archived"),
        ]

        plans = self.planner.plan_batch(events, current_head_event_id=21)
        self.assertEqual(
            [(plan.event_id, plan.payload["event_kind"]) for plan in plans],
            [
                (11, "finished"),
                (12, "stuck"),
                (13, "needs_approval"),
                (14, "needs_approval"),
                (15, "failed"),
                (16, "failed"),
                (17, "failed"),
            ],
        )
        self.assertTrue(all(plan.payload["aps"]["mutable-content"] == 1 for plan in plans))

    def make_plan(self, event_id=1):
        self.add_registration()
        self.planner.plan_batch([], current_head_event_id=event_id - 1)
        return self.planner.plan_batch(
            [event(event_id)], current_head_event_id=event_id
        )[0]

    def recorded_delivery(self, event_id=1):
        con = sqlite3.connect(self.database)
        try:
            return con.execute(
                "SELECT event_kind, status, attempt_count "
                "FROM native_push_delivery_outcomes WHERE event_id = ?",
                (event_id,),
            ).fetchone()
        finally:
            con.close()

    def assert_replay_is_suppressed(self, event_id=1):
        restarted = NativePushPlanner(self.database, self.kanban_database)
        self.assertEqual(
            restarted.plan_batch(
                [event(event_id)], current_head_event_id=event_id
            ),
            [],
        )

    def test_planning_alone_does_not_invoke_a_transport(self):
        self.add_registration()
        fake = FakeTransport()
        self.planner.plan_batch([], current_head_event_id=0)
        plan = self.planner.plan_batch(
            [event(1)], current_head_event_id=1
        )[0]
        self.assertEqual(fake.plans, [])
        self.assertEqual(plan.event_id, 1)
        con = sqlite3.connect(self.database)
        try:
            self.assertIsNone(con.execute(
                "SELECT 1 FROM sqlite_master WHERE type = 'table' "
                "AND name = 'native_push_delivery_outcomes'"
            ).fetchone())
        finally:
            con.close()

    def test_first_run_starts_at_current_head_and_skips_history(self):
        self.add_registration()
        history = [event(2), event(8, "blocked"), event(9)]
        plans = self.planner.plan_batch(history, current_head_event_id=8)
        self.assertEqual([plan.event_id for plan in plans], [9])
        self.assertEqual(self.planner.cursor(), 9)

        plans = self.planner.plan_batch(
            [event(10, "completed")], current_head_event_id=10)
        self.assertEqual([plan.event_id for plan in plans], [10])
        self.assertEqual(self.planner.cursor(), 10)
        self.assertEqual(
            self.planner.plan_batch([event(9)], current_head_event_id=0),
            [],
        )
        self.assertEqual(self.planner.cursor(), 10)

    def test_restart_and_replay_cannot_plan_same_registration_event_twice(self):
        self.add_registration()
        self.planner.plan_batch([], current_head_event_id=50)
        first = self.planner.plan_batch([event(51)], current_head_event_id=51)
        self.assertEqual(len(first), 1)

        restarted = NativePushPlanner(self.database, self.kanban_database)
        self.assertEqual(
            restarted.plan_batch([event(51)], current_head_event_id=51),
            [],
        )
        # Even if the cursor were restored behind the event, the per-registration
        # record still prevents a duplicate plan.
        con = sqlite3.connect(self.database)
        try:
            con.execute(
                "UPDATE native_push_sender_state SET event_cursor = 50")
            con.commit()
        finally:
            con.close()
        self.assertEqual(
            restarted.plan_batch([event(51)], current_head_event_id=51),
            [],
        )
        con = sqlite3.connect(self.database)
        try:
            count = con.execute(
                "SELECT COUNT(*) FROM native_push_event_records").fetchone()[0]
            self.assertEqual(count, 1)
            tables = {
                row[0] for row in con.execute(
                    "SELECT name FROM sqlite_master WHERE type = 'table'")
            }
            self.assertNotIn("tasks", tables)
        finally:
            con.close()

    def test_task_names_are_hidden_unless_registration_opted_in(self):
        self.add_registration(token="11" * 32, show_task_names=False)
        self.add_registration(token="22" * 32, show_task_names=True)
        self.planner.plan_batch([], current_head_event_id=1)
        plans = self.planner.plan_batch(
            [event(2, task_title="Opt-in sample title")],
            current_head_event_id=2,
        )

        by_token = {plan.device_token: plan for plan in plans}
        hidden = by_token["11" * 32]
        shown = by_token["22" * 32]
        self.assertNotIn("Opt-in sample title", hidden.payload_json.decode("utf-8"))
        self.assertIn("Opt-in sample title", shown.payload_json.decode("utf-8"))
        self.assertNotIn("device_token", hidden.payload)
        self.assertNotIn(_DUMMY_DEVICE_TOKEN.encode(), hidden.payload_json)
        self.assertEqual(hidden.payload["aps"]["interruption-level"], "active")

    def test_kind_preferences_and_time_sensitive_opt_in_are_respected(self):
        self.add_registration(
            token="33" * 32,
            preferences={
                "finished": False,
                "stuck": False,
                "needs_approval": True,
                "failed": False,
                "time_sensitive_approval": True,
            },
        )
        self.add_registration(
            token="44" * 32,
            preferences={
                "finished": True,
                "stuck": False,
                "needs_approval": False,
                "failed": True,
                "time_sensitive_approval": False,
            },
        )
        self.add_registration(
            token="55" * 32,
            preferences={
                "finished": False,
                "stuck": False,
                "needs_approval": True,
                "failed": False,
                "time_sensitive_approval": False,
            },
        )
        self.add_registration(
            token="66" * 32,
            preferences={
                "finished": True,
                "stuck": False,
                "needs_approval": False,
                "failed": False,
                "time_sensitive_approval": True,
            },
        )
        self.planner.plan_batch([], current_head_event_id=1)
        plans = self.planner.plan_batch([
            event(2, "completed"),
            event(3, "blocked"),
            event(4, "blocked", message="review-required: approve this"),
            event(5, "gave_up"),
        ], current_head_event_id=5)

        self.assertEqual(
            {(plan.device_token, plan.payload["event_kind"]) for plan in plans},
            {
                ("44" * 32, "finished"),
                ("33" * 32, "needs_approval"),
                ("44" * 32, "failed"),
                ("55" * 32, "needs_approval"),
                ("66" * 32, "finished"),
            },
        )
        interruption = {
            plan.device_token: plan.payload["aps"]["interruption-level"]
            for plan in plans
            if plan.payload["event_kind"] == "needs_approval"
        }
        self.assertEqual(interruption["33" * 32], "time-sensitive")
        self.assertEqual(interruption["55" * 32], "active")
        finished_interruption = next(
            plan.payload["aps"]["interruption-level"]
            for plan in plans
            if plan.device_token == "66" * 32
        )
        self.assertEqual(finished_interruption, "active")

    def test_missing_agent_or_task_is_skipped_without_fabricated_payload_fields(self):
        self.add_registration(show_task_names=True)
        self.planner.plan_batch([], current_head_event_id=10)
        plans = self.planner.plan_batch([
            event(11, agent_id=None, profile=None, agent=None),
            event(12, task_id=None),
            event(
                13,
                "blocked",
                message="review-required: decision",
                task_title=None,
            ),
            event(
                14,
                "completed",
                agent_name=None,
                profile=None,
                agent=None,
                task_title=None,
            ),
        ], current_head_event_id=13)

        self.assertEqual(len(plans), 2)
        self.assertEqual(plans[0].payload["agent_id"], "storm")
        self.assertEqual(plans[0].payload["task_id"], "sample-task")
        self.assertIn("A task is waiting", plans[0].payload["aps"]["alert"]["body"])
        self.assertNotIn("task_title", plans[0].payload)
        self.assertEqual(plans[1].payload["aps"]["alert"]["title"], "An agent finished a task")
        self.assertIn("A task was marked done", plans[1].payload["aps"]["alert"]["body"])
        self.assertEqual(self.planner.cursor(), 14)

    def test_payload_stays_below_limit_and_has_native_extension_fields(self):
        self.add_registration(show_task_names=True)
        self.planner.plan_batch([], current_head_event_id=1)
        plan = self.planner.plan_batch(
            [event(2, task_title="📄" * 10_000)],
            current_head_event_id=2,
        )[0]

        self.assertLess(len(plan.payload_json), MAX_PAYLOAD_BYTES)
        self.assertEqual(plan.payload["agent_id"], "storm")
        self.assertEqual(plan.payload["event_kind"], "finished")
        self.assertEqual(plan.payload["task_id"], "sample-task")
        self.assertEqual(plan.payload["aps"]["mutable-content"], 1)
        self.assertEqual(
            set(plan.payload["aps"]["alert"]),
            {"title", "body"},
        )
        self.assertNotIn("device_token", plan.payload)

    def test_planner_rejects_the_kanban_database_as_its_state_store(self):
        with self.assertRaises(ValueError):
            NativePushPlanner(self.database, self.database)

    def test_success_is_recorded_once_and_replay_does_not_send_again(self):
        plan = self.make_plan()
        transport = FakeTransport([
            TransportResult("transient_failure"),
            TransportResult("success"),
        ])
        handler = NativePushDeliveryHandler(self.planner, transport)

        result = handler.deliver(plan)
        self.assertEqual(result, DeliveryOutcome("sent", 2))
        self.assertEqual(len(transport.plans), 2)
        self.assertEqual(self.recorded_delivery(), ("finished", "sent", 2))
        con = sqlite3.connect(self.database)
        try:
            self.assertEqual(
                con.execute(
                    "SELECT COUNT(*) FROM native_push_delivery_outcomes "
                    "WHERE event_id = 1"
                ).fetchone()[0],
                1,
            )
        finally:
            con.close()

        restarted_handler = NativePushDeliveryHandler(
            NativePushPlanner(self.database, self.kanban_database),
            transport,
        )
        self.assertEqual(
            restarted_handler.deliver(plan),
            DeliveryOutcome("sent", 2),
        )
        self.assertEqual(len(transport.plans), 2)
        self.assert_replay_is_suppressed()

    def test_transient_failure_stops_at_attempt_bound_and_is_not_retried_later(self):
        plan = self.make_plan()
        transport = FakeTransport([
            TransportResult("transient_failure")
            for _ in range(MAX_DELIVERY_ATTEMPTS + 2)
        ])
        handler = NativePushDeliveryHandler(self.planner, transport)

        result = handler.deliver(plan)
        self.assertEqual(
            result,
            DeliveryOutcome("transient_exhausted", MAX_DELIVERY_ATTEMPTS),
        )
        self.assertEqual(len(transport.plans), MAX_DELIVERY_ATTEMPTS)
        self.assertEqual(
            self.recorded_delivery(),
            ("finished", "transient_exhausted", MAX_DELIVERY_ATTEMPTS),
        )
        restarted_handler = NativePushDeliveryHandler(
            NativePushPlanner(self.database, self.kanban_database),
            transport,
        )
        self.assertEqual(
            restarted_handler.deliver(plan),
            DeliveryOutcome("transient_exhausted", MAX_DELIVERY_ATTEMPTS),
        )
        self.assertEqual(len(transport.plans), MAX_DELIVERY_ATTEMPTS)
        self.assert_replay_is_suppressed()

    def test_dead_registration_is_pruned_and_never_planned_again(self):
        plan = self.make_plan()
        transport = FakeTransport([TransportResult("dead_registration")])
        handler = NativePushDeliveryHandler(self.planner, transport)

        self.assertEqual(
            handler.deliver(plan),
            DeliveryOutcome("dead_registration", 1),
        )
        self.assertEqual(self.recorded_delivery(), ("finished", "dead_registration", 1))
        con = sqlite3.connect(self.database)
        try:
            self.assertEqual(
                con.execute(
                    "SELECT COUNT(*) FROM native_push_subscriptions"
                ).fetchone()[0],
                0,
            )
        finally:
            con.close()

        self.assert_replay_is_suppressed()
        restarted = NativePushPlanner(self.database, self.kanban_database)
        self.assertEqual(
            restarted.plan_batch(
                [event(2)], current_head_event_id=2
            ),
            [],
        )

    def test_permanent_failure_record_has_no_token_or_payload_data(self):
        plan = self.make_plan()
        transport = FakeTransport([TransportResult("permanent_failure")])
        handler = NativePushDeliveryHandler(self.planner, transport)
        stdout, stderr = StringIO(), StringIO()

        with redirect_stdout(stdout), redirect_stderr(stderr):
            result = handler.deliver(plan)

        self.assertEqual(result, DeliveryOutcome("permanent_failure", 1))
        self.assertEqual(stdout.getvalue(), "")
        self.assertEqual(stderr.getvalue(), "")
        self.assertEqual(self.recorded_delivery(), ("finished", "permanent_failure", 1))
        con = sqlite3.connect(self.database)
        try:
            columns = {
                row[1] for row in con.execute(
                    "PRAGMA table_info(native_push_delivery_outcomes)"
                )
            }
            self.assertEqual(
                columns,
                {
                    "registration_key",
                    "event_id",
                    "event_kind",
                    "status",
                    "attempt_count",
                },
            )
            stored_values = repr(con.execute(
                "SELECT * FROM native_push_delivery_outcomes"
            ).fetchall())
            self.assertNotIn(_DUMMY_DEVICE_TOKEN, stored_values)
            self.assertNotIn("Sample task title", stored_values)
        finally:
            con.close()
        self.assert_replay_is_suppressed()


if __name__ == "__main__":
    unittest.main(verbosity=2)
