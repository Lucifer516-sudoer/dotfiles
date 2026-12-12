import importlib.util
import subprocess
import unittest
from pathlib import Path
from shutil import which
from types import SimpleNamespace
from typing import Any


SCRIPT = (
    Path(__file__).parent.parent
    / "hypr/.config/hypr/scripts/session_start.py"
)
AUTOSTART = (
    Path(__file__).parent.parent
    / "hypr/.config/hypr/hyprland/autostart.lua"
)
spec = importlib.util.spec_from_file_location("session_start", SCRIPT)
session_start: Any = (
    importlib.util.module_from_spec(spec) if SCRIPT.is_file() and spec else None
)
if session_start and spec and spec.loader:
    spec.loader.exec_module(session_start)


class SessionStartTests(unittest.TestCase):
    @unittest.skipUnless(which("lua"), "Lua is required to exercise Hyprland startup config")
    def test_hyprland_startup_keeps_existing_apps_and_runs_session_helper(self):
        harness = r"""
package.preload["hyprland.programs"] = function()
    return {
        file_manager = "file-manager",
        hypridle = "hypridle",
        kanshi = "kanshi",
        polkit_kde = "polkit",
        swaync = "notifications",
        wl_paste_image = "paste-image",
        wl_paste_text = "paste-text",
        awww_daemon = "wallpaper",
        waybar = "waybar",
    }
end
local commands = {}
hl = {
    on = function(event, callback)
        assert(event == "hyprland.start")
        callback()
    end,
    exec_cmd = function(command)
        table.insert(commands, command)
    end,
}
dofile(os.getenv("AUTOSTART_PATH"))
assert(#commands == 10)
assert(commands[1] == "file-manager")
assert(commands[10] == "python3 ~/.config/hypr/scripts/session_start.py")
"""
        result = subprocess.run(
            ["lua", "-"],
            input=harness,
            text=True,
            capture_output=True,
            env={**__import__("os").environ, "AUTOSTART_PATH": str(AUTOSTART)},
            check=False,
        )

        self.assertEqual(result.returncode, 0, result.stderr)

    def test_waits_for_ipc_before_restoring_and_starting_capture(self):
        self.assertIsNotNone(session_start, "session startup helper is missing")
        events = []
        attempts = 0

        def fake_run(*_args, **_kwargs):
            nonlocal attempts
            attempts += 1
            events.append("ipc")
            if attempts < 3:
                raise subprocess.CalledProcessError(1, "hyprctl")
            return SimpleNamespace(stdout="[]")

        result = session_start.start_session(
            run=fake_run,
            restore=lambda: events.append("restore"),
            popen=lambda command, **_kwargs: events.append(command),
            timeout=1,
            interval=0,
            capture_script="/config/hypr/scripts/session_capture.py",
            executable="/usr/bin/python3",
        )

        self.assertEqual(result, 0)
        self.assertEqual(
            events,
            [
                "ipc",
                "ipc",
                "ipc",
                "restore",
                ["/usr/bin/python3", "/config/hypr/scripts/session_capture.py"],
            ],
        )

    def test_ipc_timeout_does_not_consume_or_start_session_capture(self):
        events = []
        result = session_start.start_session(
            run=lambda *_args, **_kwargs: (_ for _ in ()).throw(
                subprocess.CalledProcessError(1, "hyprctl")
            ),
            restore=lambda: events.append("restore"),
            popen=lambda *_args, **_kwargs: events.append("capture"),
            timeout=0,
            interval=0,
            capture_script="/config/hypr/scripts/session_capture.py",
            executable="/usr/bin/python3",
        )

        self.assertEqual(result, 1)
        self.assertEqual(events, [])


if __name__ == "__main__":
    unittest.main()
