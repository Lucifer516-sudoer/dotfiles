import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from typing import Any


SCRIPT = Path(__file__).parent.parent / "hypr/.config/hypr/scripts/session_restore.py"
spec = importlib.util.spec_from_file_location("session_restore", SCRIPT)
session_restore: Any = (
    importlib.util.module_from_spec(spec) if SCRIPT.is_file() and spec else None
)
if session_restore and spec and spec.loader:
    spec.loader.exec_module(session_restore)


class SessionRestoreTests(unittest.TestCase):
    def test_consumes_snapshot_before_safe_desktop_launch(self):
        self.assertIsNotNone(
            session_restore, "session restore helper has not been implemented"
        )
        self.assertTrue(
            hasattr(session_restore, "restore_snapshot"),
            "session restore flow has not been implemented",
        )

        with tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-restore-"
        ) as state_home:
            applications = Path(state_home) / "applications"
            applications.mkdir()
            (applications / "firefox.desktop").write_text(
                "[Desktop Entry]\n"
                "Type=Application\n"
                "Name=Firefox\n"
                "Exec=sh -c 'touch should-not-run'\n"
            )
            path = Path(state_home) / "snapshot.json"
            path.write_text(
                json.dumps(
                    {
                        "version": 1,
                        "eligible": True,
                        "capturedAt": "2026-12-12T00:00:00+00:00",
                        "activeWorkspace": {"id": 2, "name": "2"},
                        "clients": [
                            {
                                "desktopId": "firefox.desktop",
                                "workspace": {"id": 2, "name": "2"},
                                "monitor": "DP-1",
                                "floating": False,
                                "fullscreen": False,
                            }
                        ],
                    }
                )
            )
            launch_calls = []

            def fake_run(command, **_kwargs):
                if command[-1] == "monitors":
                    return SimpleNamespace(stdout="[]")
                if command[-1] == "clients":
                    return SimpleNamespace(stdout="[]")
                return SimpleNamespace(stdout="")

            def fake_popen(command, **_kwargs):
                launch_calls.append(command)
                self.assertFalse(json.loads(path.read_text())["eligible"])
                return SimpleNamespace()

            session_restore.restore_snapshot(
                path=path,
                env={"XDG_DATA_HOME": state_home, "XDG_DATA_DIRS": ""},
                desktop_dirs=[applications],
                run=fake_run,
                popen=fake_popen,
                wait_timeout=0,
            )

            self.assertEqual(launch_calls, [["gtk-launch", "firefox"]])
            self.assertFalse(json.loads(path.read_text())["eligible"])

    def test_consumed_snapshot_is_not_launched_twice(self):
        applications, path = self._eligible_snapshot(
            [{"desktopId": "firefox.desktop", "floating": False, "fullscreen": False}]
        )
        (applications / "firefox.desktop").write_text(
            "[Desktop Entry]\nType=Application\nName=Firefox\nExec=firefox\n"
        )
        launch_calls = []

        for _ in range(2):
            session_restore.restore_snapshot(
                path=path,
                env={"XDG_DATA_DIRS": ""},
                desktop_dirs=[applications],
                run=lambda *_args, **_kwargs: SimpleNamespace(stdout="[]"),
                popen=lambda command, **_kwargs: launch_calls.append(command),
                wait_timeout=0,
            )

        self.assertEqual(launch_calls, [["gtk-launch", "firefox"]])

    def test_invalid_snapshot_and_unknown_desktop_are_not_launched(self):
        applications, path = self._eligible_snapshot(
            [{"desktopId": "missing.desktop", "floating": False, "fullscreen": False}]
        )
        launches = []

        session_restore.restore_snapshot(
            path=path,
            env={"XDG_DATA_DIRS": ""},
            desktop_dirs=[applications],
            run=lambda *_args, **_kwargs: SimpleNamespace(stdout="[]"),
            popen=lambda command, **_kwargs: launches.append(command),
            wait_timeout=0,
        )
        self.assertEqual(launches, [])

        path.write_text('{"version":99,"eligible":true,"clients":[]}')
        self.assertEqual(
            session_restore.restore_snapshot(
                path=path, popen=lambda *_args, **_kwargs: self.fail()
            ),
            0,
        )
        self.assertFalse(path.exists())

    def test_launch_failure_does_not_prevent_later_apps(self):
        applications, path = self._eligible_snapshot(
            [
                {
                    "desktopId": "firefox.desktop",
                    "floating": False,
                    "fullscreen": False,
                },
                {"desktopId": "editor.desktop", "floating": False, "fullscreen": False},
            ]
        )
        (applications / "firefox.desktop").write_text(
            "[Desktop Entry]\nType=Application\nName=Firefox\nExec=firefox\n"
        )
        (applications / "editor.desktop").write_text(
            "[Desktop Entry]\nType=Application\nName=Editor\nExec=editor\n"
        )
        launches = []

        def launch(command, **_kwargs):
            if command[-1] == "firefox":
                raise OSError("launch failed")
            launches.append(command)

        result = session_restore.restore_snapshot(
            path=path,
            env={"XDG_DATA_DIRS": ""},
            desktop_dirs=[applications],
            run=lambda *_args, **_kwargs: SimpleNamespace(stdout="[]"),
            popen=launch,
            wait_timeout=0,
        )

        self.assertEqual(result, 1)
        self.assertEqual(launches, [["gtk-launch", "editor"]])

    def _eligible_snapshot(self, clients):
        state_home = tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-restore-"
        )
        self.addCleanup(state_home.cleanup)
        applications = Path(state_home.name) / "applications"
        applications.mkdir()
        path = Path(state_home.name) / "snapshot.json"
        path.write_text(
            json.dumps({"version": 1, "eligible": True, "clients": clients})
        )
        return applications, path

    def test_waits_for_window_and_restores_supported_metadata(self):
        self.assertIsNotNone(session_restore)
        self.assertTrue(hasattr(session_restore, "restore_snapshot"))

        with tempfile.TemporaryDirectory(
            dir=Path(__file__).parent, prefix=".session-restore-"
        ) as state_home:
            applications = Path(state_home) / "applications"
            applications.mkdir()
            (applications / "firefox.desktop").write_text(
                "[Desktop Entry]\nType=Application\nName=Firefox\nExec=firefox\n"
            )
            path = Path(state_home) / "snapshot.json"
            path.write_text(
                json.dumps(
                    {
                        "version": 1,
                        "eligible": True,
                        "activeWorkspace": {"id": 3, "name": "3"},
                        "clients": [
                            {
                                "desktopId": "firefox.desktop",
                                "workspace": {"id": 3, "name": "3"},
                                "monitor": "DP-2",
                                "floating": True,
                                "fullscreen": True,
                                "geometry": {
                                    "x": 0.25,
                                    "y": 0.1,
                                    "width": 0.5,
                                    "height": 0.5,
                                },
                            }
                        ],
                    }
                )
            )
            launched = False
            commands = []

            def fake_run(command, **_kwargs):
                if command[-2:] == ["-j", "monitors"]:
                    return SimpleNamespace(
                        stdout=json.dumps(
                            [
                                {
                                    "id": 0,
                                    "name": "DP-2",
                                    "x": 0,
                                    "y": 0,
                                    "width": 2560,
                                    "height": 1440,
                                    "focused": True,
                                }
                            ]
                        )
                    )
                if command[-2:] == ["-j", "clients"]:
                    clients = (
                        [
                            {
                                "address": "0x1234",
                                "class": "firefox",
                                "monitor": 0,
                                "floating": False,
                            }
                        ]
                        if launched
                        else []
                    )
                    return SimpleNamespace(stdout=json.dumps(clients))
                commands.append(command)
                return SimpleNamespace(stdout="")

            def fake_popen(_command, **_kwargs):
                nonlocal launched
                launched = True
                return SimpleNamespace()

            session_restore.restore_snapshot(
                path=path,
                env={"XDG_DATA_HOME": state_home, "XDG_DATA_DIRS": ""},
                desktop_dirs=[applications],
                run=fake_run,
                popen=fake_popen,
                wait_timeout=1,
            )

            dispatches = [command[2:] for command in commands]
            self.assertIn(
                [
                    'hl.dsp.workspace.move({ workspace = "3", monitor = "DP-2" })',
                ],
                dispatches,
            )
            self.assertIn(
                [
                    'hl.dsp.window.move({ window = "address:0x1234", workspace = "3", follow = false })',
                ],
                dispatches,
            )
            self.assertIn(
                [
                    'hl.dsp.window.float({ window = "address:0x1234", action = "enable" })',
                ],
                dispatches,
            )
            self.assertIn(
                [
                    'hl.dsp.window.fullscreen({ window = "address:0x1234", action = "set", mode = "fullscreen" })',
                ],
                dispatches,
            )
            self.assertIn(
                [
                    'hl.dsp.window.resize({ window = "address:0x1234", x = 1280, y = 720 })',
                ],
                dispatches,
            )
            self.assertIn(
                [
                    'hl.dsp.window.move({ window = "address:0x1234", x = 640, y = 144 })',
                ],
                dispatches,
            )
            self.assertIn(
                ['hl.dsp.focus({ workspace = "3" })'],
                dispatches,
            )


if __name__ == "__main__":
    unittest.main()
