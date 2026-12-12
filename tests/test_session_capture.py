import io
import importlib.util
import json
import queue
import signal
import stat
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from typing import Any
from unittest.mock import patch


SCRIPT = Path(__file__).parent.parent / "hypr/.config/hypr/scripts/session_capture.py"
spec = importlib.util.spec_from_file_location("session_capture", SCRIPT)
session_capture: Any = (
    importlib.util.module_from_spec(spec) if SCRIPT.is_file() and spec else None
)
if session_capture and spec and spec.loader:
    spec.loader.exec_module(session_capture)


class EventDebouncerTests(unittest.TestCase):
    def test_relevant_event_resets_debounce_deadline(self):
        self.assertIsNotNone(
            session_capture, "session capture helper has not been implemented"
        )
        debouncer = session_capture.EventDebouncer(delay=0.5)

        self.assertTrue(debouncer.notify("openwindow>>1,Firefox", now=10.0))
        self.assertFalse(debouncer.notify("activelayout>>keyboard", now=10.2))
        self.assertFalse(debouncer.due(now=10.49))
        self.assertTrue(debouncer.notify("workspace>>2", now=10.4))
        self.assertFalse(debouncer.due(now=10.89))
        self.assertTrue(debouncer.due(now=10.9))

    def test_shutdown_pending_cancels_and_suspends_event_snapshots(self):
        self.assertIsNotNone(session_capture)
        self.assertTrue(
            hasattr(session_capture.EventDebouncer, "set_shutdown_pending"),
            "debouncer shutdown suspension has not been implemented",
        )
        debouncer = session_capture.EventDebouncer(delay=0.5)
        self.assertTrue(debouncer.notify("openwindow>>1,Firefox", now=1.0))

        debouncer.set_shutdown_pending(True)

        self.assertFalse(debouncer.due(now=2.0))
        self.assertFalse(debouncer.notify("closewindow>>1", now=2.0))
        debouncer.set_shutdown_pending(False)
        self.assertTrue(debouncer.notify("openwindow>>2,Firefox", now=2.0))

    def test_versioned_monitor_and_active_window_events_are_relevant(self):
        self.assertIsNotNone(session_capture)
        debouncer = session_capture.EventDebouncer(delay=0.5)

        self.assertTrue(
            debouncer.notify("monitorremovedv2>>2,DP-2,description", now=1.0)
        )
        self.assertTrue(debouncer.notify("activewindowv2>>0x1234", now=1.2))


class SnapshotStorageTests(unittest.TestCase):
    def test_snapshot_is_versioned_atomic_and_private(self):
        self.assertIsNotNone(session_capture)
        self.assertTrue(
            hasattr(session_capture, "snapshot_path"),
            "snapshot path helper has not been implemented",
        )
        self.assertTrue(
            hasattr(session_capture, "write_snapshot"),
            "atomic snapshot writer has not been implemented",
        )

        with tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-capture-"
        ) as state_home:
            path = session_capture.snapshot_path(
                {"XDG_STATE_HOME": state_home, "HOME": state_home}
            )
            fallback = session_capture.snapshot_path({"HOME": state_home})
            self.assertEqual(
                fallback,
                Path(state_home) / ".local/state/hyprland-session/snapshot.json",
            )
            path.parent.mkdir(parents=True)
            path.write_text('{"version": 1, "eligible": true}')
            payload = {"version": 1, "eligible": False, "clients": []}

            session_capture.write_snapshot(payload, path)

            self.assertEqual(json.loads(path.read_text()), payload)
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
            self.assertEqual(stat.S_IMODE(path.parent.stat().st_mode), 0o700)
            self.assertEqual(list(path.parent.iterdir()), [path])

    def test_writer_rejects_non_object_payloads(self):
        self.assertIsNotNone(session_capture)
        with tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-capture-"
        ) as state_home:
            path = Path(state_home) / "snapshot.json"

            try:
                session_capture.write_snapshot([], path)
            except ValueError:
                pass
            except Exception as error:
                self.fail(f"invalid payload should raise ValueError: {error}")
            else:
                self.fail("invalid payload should raise ValueError")


class ShutdownEligibilityTests(unittest.TestCase):
    def test_prepare_for_shutdown_stores_a_final_eligible_snapshot(self):
        self.assertIsNotNone(session_capture)
        self.assertTrue(
            hasattr(session_capture, "handle_shutdown_signal"),
            "logind shutdown signal handler has not been implemented",
        )

        with tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-capture-"
        ) as state_home:
            path = Path(state_home) / "snapshot.json"
            captured = {"clients": [{"desktopId": "firefox.desktop"}]}

            session_capture.handle_shutdown_signal(True, path, capture=lambda: captured)

            self.assertEqual(
                json.loads(path.read_text()),
                {"version": 1, "eligible": True, **captured},
            )

    def test_cancelled_shutdown_clears_eligibility(self):
        self.assertIsNotNone(session_capture)
        with tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-capture-"
        ) as state_home:
            path = Path(state_home) / "snapshot.json"
            payload = {"version": 1, "eligible": True, "clients": []}
            path.write_text(json.dumps(payload))

            session_capture.handle_shutdown_signal(False, path)

            self.assertFalse(json.loads(path.read_text())["eligible"])

    def test_invalid_or_unsupported_snapshots_are_removed(self):
        self.assertIsNotNone(session_capture)
        with tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-capture-"
        ) as state_home:
            path = Path(state_home) / "snapshot.json"
            for content in (
                "[]",
                json.dumps({"version": 99, "eligible": True, "clients": []}),
            ):
                with self.subTest(content=content):
                    path.write_text(content)
                    with self.assertLogs("session_capture", level="WARNING") as logs:
                        try:
                            session_capture.clear_snapshot_eligibility(path)
                        except Exception as error:
                            self.fail(f"invalid snapshot should be discarded: {error}")

                    self.assertIn("Discarding invalid snapshot", logs.output[0])
                    self.assertFalse(path.exists())


class SnapshotContentTests(unittest.TestCase):
    def test_snapshot_resolves_apps_and_excludes_private_window_data(self):
        self.assertIsNotNone(session_capture)
        self.assertTrue(
            hasattr(session_capture, "build_snapshot"),
            "Hyprland snapshot builder has not been implemented",
        )

        with tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-capture-"
        ) as data_home:
            applications = Path(data_home) / "applications"
            applications.mkdir()
            (applications / "firefox.desktop").write_text(
                "[Desktop Entry]\n"
                "Type=Application\n"
                "StartupWMClass=Navigator\n"
                "Exec=firefox --restore-private-session\n"
            )
            with self.assertLogs("session_capture", level="WARNING") as logs:
                snapshot = session_capture.build_snapshot(
                    clients=[
                        {
                            "class": "Navigator",
                            "title": "private document title",
                            "pid": 9876,
                            "cmdline": "firefox --private-window",
                            "workspace": {"id": 3, "name": "3"},
                            "monitor": 2,
                            "floating": True,
                            "fullscreen": 0,
                            "at": [2020, 100],
                            "size": [960, 540],
                        },
                        {
                            "class": "UnknownApp",
                            "title": "another private title",
                            "pid": 1234,
                        },
                    ],
                    monitors=[
                        {
                            "id": 2,
                            "name": "DP-2",
                            "x": 1920,
                            "y": 0,
                            "width": 1920,
                            "height": 1080,
                        }
                    ],
                    active_workspace={"id": 3, "name": "3"},
                    desktop_dirs=[applications],
                )
            self.assertIn("unresolved app identity", logs.output[0])

        encoded = json.dumps(snapshot)
        self.assertEqual(len(snapshot["clients"]), 1)
        client = snapshot["clients"][0]
        self.assertEqual(client["desktopId"], "firefox.desktop")
        self.assertEqual(client["monitor"], "DP-2")
        self.assertEqual(client["workspace"], {"id": 3, "name": "3"})
        self.assertTrue(client["floating"])
        self.assertFalse(client["fullscreen"])
        self.assertAlmostEqual(client["geometry"]["x"], 100 / 1920)
        self.assertAlmostEqual(client["geometry"]["y"], 100 / 1080)
        self.assertAlmostEqual(client["geometry"]["width"], 0.5)
        self.assertAlmostEqual(client["geometry"]["height"], 0.5)
        self.assertEqual(snapshot["activeWorkspace"], {"id": 3, "name": "3"})
        for private_value in (
            "private document title",
            "another private title",
            "--private-window",
            "9876",
            "1234",
        ):
            self.assertNotIn(private_value, encoded)

    def test_empty_desktop_search_does_not_fall_back_to_host_entries(self):
        with tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-capture-"
        ) as data_home:
            applications = Path(data_home) / "applications"
            applications.mkdir()
            (applications / "navigator.desktop").write_text(
                "[Desktop Entry]\nStartupWMClass=Navigator\n"
            )
            with (
                patch.object(
                    session_capture,
                    "_desktop_directories",
                    return_value=[applications],
                ),
                self.assertLogs("session_capture", level="WARNING"),
            ):
                self.assertIsNone(
                    session_capture.resolve_desktop_id("Navigator", desktop_dirs=[])
                )

    def test_ambiguous_app_identity_is_logged_and_skipped(self):
        with tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-capture-"
        ) as data_home:
            applications = Path(data_home) / "applications"
            applications.mkdir()
            for name in ("app-one", "app-two"):
                (applications / f"{name}.desktop").write_text(
                    "[Desktop Entry]\nStartupWMClass=SharedApp\n"
                )
            with self.assertLogs("session_capture", level="WARNING") as logs:
                snapshot = session_capture.build_snapshot(
                    clients=[{"class": "SharedApp"}],
                    monitors=[],
                    active_workspace={},
                    desktop_dirs=[applications],
                )

        self.assertEqual(snapshot["clients"], [])
        self.assertIn("ambiguous app identity", logs.output[0])


class HyprlandQueryTests(unittest.TestCase):
    def test_capture_queries_json_clients_monitors_and_active_workspace(self):
        self.assertIsNotNone(session_capture)
        self.assertTrue(
            hasattr(session_capture, "capture_snapshot"),
            "Hyprland IPC snapshot capture has not been implemented",
        )
        responses = {
            "clients": [],
            "monitors": [{"id": 0, "name": "DP-1"}],
            "activeworkspace": {"id": 1, "name": "1"},
        }
        calls = []

        def fake_run(command, **kwargs):
            calls.append(command)
            return SimpleNamespace(stdout=json.dumps(responses[command[-1]]))

        snapshot = session_capture.capture_snapshot(run=fake_run, desktop_dirs=[])

        self.assertEqual(
            calls,
            [
                ["hyprctl", "-j", "clients"],
                ["hyprctl", "-j", "monitors"],
                ["hyprctl", "-j", "activeworkspace"],
            ],
        )
        self.assertEqual(snapshot["activeWorkspace"], {"id": 1, "name": "1"})


class LogindSignalTests(unittest.TestCase):
    def test_logind_reader_preserves_signal_arrival_time(self):
        self.assertIsNotNone(session_capture)
        self.assertTrue(
            hasattr(session_capture, "read_logind_events"),
            "logind signal reader has not been implemented",
        )
        events = queue.Queue()
        timestamps = iter((12.0, 13.0))

        session_capture.read_logind_events(
            io.StringIO(
                "PrepareForSleep (true,)\n"
                "Manager.PrepareForShutdown (true,)\n"
                "Manager.PrepareForShutdown (false,)\n"
            ),
            events,
            monotonic=lambda: next(timestamps),
        )

        self.assertEqual(events.get_nowait(), (True, 12.0))
        self.assertEqual(events.get_nowait(), (False, 13.0))
        self.assertIsNone(events.get_nowait())

    def test_prepare_for_shutdown_parser_handles_true_and_cancelled_signals(self):
        self.assertIsNotNone(session_capture)
        self.assertTrue(
            hasattr(session_capture, "parse_logind_signal"),
            "logind signal parser has not been implemented",
        )
        self.assertIs(
            session_capture.parse_logind_signal(
                "/org/freedesktop/login1: "
                "org.freedesktop.login1.Manager.PrepareForShutdown (true,)"
            ),
            True,
        )
        self.assertIs(
            session_capture.parse_logind_signal(
                "/org/freedesktop/login1: "
                "org.freedesktop.login1.Manager.PrepareForShutdown (false,)"
            ),
            False,
        )
        self.assertIsNone(
            session_capture.parse_logind_signal(
                "org.freedesktop.login1.Manager.PrepareForSleep (true,)"
            )
        )

    def test_shutdown_deadline_respects_logind_delay_limit(self):
        self.assertIsNotNone(session_capture)
        self.assertTrue(
            hasattr(session_capture, "shutdown_deadline"),
            "bounded shutdown deadline has not been implemented",
        )
        deadline = session_capture.shutdown_deadline(1_000_000, now=10.0)
        self.assertGreater(deadline, 10.0)
        self.assertLess(deadline, 11.0)
        with self.assertRaises(TimeoutError):
            session_capture.shutdown_deadline(100_000, now=10.0)

    def test_logind_delay_max_is_read_from_its_dbus_property(self):
        self.assertIsNotNone(session_capture)
        self.assertTrue(
            hasattr(session_capture, "logind_delay_max_usec"),
            "logind delay limit query has not been implemented",
        )
        calls = []

        def fake_run(command, **kwargs):
            calls.append(command)
            return SimpleNamespace(stdout="(<uint64 5000000>,)\n")

        self.assertEqual(session_capture.logind_delay_max_usec(run=fake_run), 5_000_000)
        self.assertEqual(
            calls,
            [
                [
                    "gdbus",
                    "call",
                    "--system",
                    "--dest",
                    "org.freedesktop.login1",
                    "--object-path",
                    "/org/freedesktop/login1",
                    "--method",
                    "org.freedesktop.DBus.Properties.Get",
                    "org.freedesktop.login1.Manager",
                    "InhibitDelayMaxUSec",
                ]
            ],
        )

    def test_inhibitor_uses_loginds_bounded_delay_mode(self):
        self.assertIsNotNone(session_capture)
        self.assertTrue(
            hasattr(session_capture, "start_delay_inhibitor"),
            "logind delay inhibitor has not been implemented",
        )
        calls = []

        class RunningProcess:
            pid = 123

            def poll(self):
                return None

        def fake_popen(command, **kwargs):
            calls.append((command, kwargs))
            return RunningProcess()

        process = session_capture.start_delay_inhibitor(
            popen=fake_popen, sleep=lambda _delay: None
        )

        self.assertIsInstance(process, RunningProcess)
        command, kwargs = calls[0]
        self.assertEqual(command[0:2], ["systemd-inhibit", "--what=shutdown"])
        self.assertIn("--mode=delay", command)
        self.assertEqual(command[-2:], ["sleep", "infinity"])
        self.assertTrue(kwargs["start_new_session"])

    def test_inhibitor_release_terminates_its_process_group(self):
        self.assertIsNotNone(session_capture)
        self.assertTrue(
            hasattr(session_capture, "release_delay_inhibitor"),
            "logind delay inhibitor release has not been implemented",
        )

        class RunningProcess:
            pid = 123

            def __init__(self):
                self.waited = False

            def poll(self):
                return None

            def wait(self, timeout=None):
                self.waited = True
                self.timeout = timeout

        process = RunningProcess()
        with patch.object(session_capture.os, "killpg") as killpg:
            session_capture.release_delay_inhibitor(process)

        killpg.assert_called_once_with(123, signal.SIGTERM)
        self.assertTrue(process.waited)

    def test_expired_prepare_signal_cannot_create_eligible_snapshot(self):
        self.assertIsNotNone(session_capture)
        with tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-capture-"
        ) as state_home:
            path = Path(state_home) / "snapshot.json"
            expired_at = time.monotonic() - 10
            with self.assertLogs("session_capture", level="ERROR"):
                with (
                    patch.object(
                        session_capture,
                        "logind_delay_max_usec",
                        return_value=5_000_000,
                    ),
                    patch.object(session_capture, "release_delay_inhibitor"),
                ):
                    try:
                        session_capture._handle_shutdown_event(
                            True, path, object(), signal_time=expired_at
                        )
                    except TypeError as error:
                        self.fail(f"shutdown event lost its signal timestamp: {error}")

            self.assertFalse(path.exists())

    def test_failed_final_save_clears_previous_eligibility(self):
        self.assertIsNotNone(session_capture)
        with tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-capture-"
        ) as state_home:
            path = Path(state_home) / "snapshot.json"
            path.write_text(json.dumps({"version": 1, "eligible": True, "clients": []}))
            with self.assertLogs("session_capture", level="ERROR"):
                with (
                    patch.object(
                        session_capture,
                        "logind_delay_max_usec",
                        return_value=5_000_000,
                    ),
                    patch.object(
                        session_capture,
                        "handle_shutdown_signal",
                        side_effect=OSError("snapshot save failed"),
                    ),
                    patch.object(session_capture, "release_delay_inhibitor"),
                ):
                    session_capture._handle_shutdown_event(
                        True, path, object(), signal_time=time.monotonic()
                    )

            self.assertFalse(json.loads(path.read_text())["eligible"])


if __name__ == "__main__":
    unittest.main()
