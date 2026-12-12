#!/usr/bin/env python3
"""Capture private Hyprland session snapshots for orderly shutdowns."""

import configparser
import json
import logging
import os
import queue
import re
import selectors
import signal
import socket
import stat
import subprocess
import tempfile
import threading
import time
from datetime import datetime, timezone
from pathlib import Path


SNAPSHOT_VERSION = 1
IPC_TIMEOUT_SECONDS = 1.0
SHUTDOWN_SAFETY_MARGIN_SECONDS = 0.25
LOGGER = logging.getLogger("session_capture")
RELEVANT_EVENTS = {
    "activewindow",
    "activewindowv2",
    "changefloatingmode",
    "closewindow",
    "createworkspace",
    "createworkspacev2",
    "destroyworkspace",
    "destroyworkspacev2",
    "focusedmon",
    "focusedmonv2",
    "fullscreen",
    "movewindow",
    "movewindowv2",
    "moveworkspace",
    "moveworkspacev2",
    "monitoradded",
    "monitoraddedv2",
    "monitorremoved",
    "monitorremovedv2",
    "openwindow",
    "renameworkspace",
    "workspace",
    "workspacev2",
}


def snapshot_path(env=None):
    env = os.environ if env is None else env
    state_home = env.get("XDG_STATE_HOME") or str(
        Path(env.get("HOME", Path.home())) / ".local/state"
    )
    return Path(state_home) / "hyprland-session" / "snapshot.json"


def _private_directory(path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid():
        raise PermissionError(f"unsafe snapshot directory: {path}")
    path.chmod(0o700)


def write_snapshot(payload, path, deadline=None):
    if not isinstance(payload, dict) or payload.get("version") != SNAPSHOT_VERSION:
        raise ValueError("unsupported snapshot version")
    if not isinstance(payload.get("eligible"), bool):
        raise ValueError("snapshot eligibility must be boolean")
    if not isinstance(payload.get("clients"), list):
        raise ValueError("snapshot clients must be a list")

    path = Path(path)
    _private_directory(path.parent)
    if deadline is not None and time.monotonic() >= deadline:
        raise TimeoutError("snapshot deadline exceeded")

    fd, temp_name = tempfile.mkstemp(prefix=".snapshot-", dir=path.parent)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as temp_file:
            json.dump(payload, temp_file, separators=(",", ":"), ensure_ascii=False)
            temp_file.write("\n")
            temp_file.flush()
            os.fsync(temp_file.fileno())
        if deadline is not None and time.monotonic() >= deadline:
            raise TimeoutError("snapshot deadline exceeded")
        os.replace(temp_name, path)
    except BaseException:
        try:
            os.unlink(temp_name)
        except FileNotFoundError:
            pass
        raise


def clear_snapshot_eligibility(path, deadline=None):
    path = Path(path)
    if not path.exists():
        return
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, UnicodeDecodeError) as error:
        LOGGER.warning("Discarding invalid snapshot at %s: %s", path, error)
        path.unlink(missing_ok=True)
        return
    if (
        not isinstance(payload, dict)
        or payload.get("version") != SNAPSHOT_VERSION
        or not isinstance(payload.get("eligible"), bool)
        or not isinstance(payload.get("clients"), list)
    ):
        LOGGER.warning("Discarding invalid snapshot at %s: unsupported schema", path)
        path.unlink(missing_ok=True)
        return
    payload["eligible"] = False
    try:
        write_snapshot(payload, path, deadline)
    except Exception:
        path.unlink(missing_ok=True)
        raise


def handle_shutdown_signal(shutting_down, path, capture=None, deadline=None):
    if not shutting_down:
        clear_snapshot_eligibility(path, deadline)
        return
    clear_snapshot_eligibility(path, deadline)
    if capture is None:
        raise ValueError("shutdown capture callback is required")
    payload = dict(capture())
    payload.update(version=SNAPSHOT_VERSION, eligible=True)
    write_snapshot(payload, path, deadline)


def _desktop_directories(env=None):
    env = os.environ if env is None else env
    data_home = env.get("XDG_DATA_HOME") or str(
        Path(env.get("HOME", Path.home())) / ".local/share"
    )
    data_dirs = env.get("XDG_DATA_DIRS", "/usr/local/share:/usr/share")
    return [Path(data_home) / "applications"] + [
        Path(directory) / "applications"
        for directory in data_dirs.split(":")
        if directory
    ]


def resolve_desktop_id(app_class, desktop_dirs=None):
    if not app_class:
        return None
    sought = app_class.casefold()
    matches = []
    seen = set()
    directories = _desktop_directories() if desktop_dirs is None else desktop_dirs
    for directory in directories:
        directory = Path(directory)
        if not directory.is_dir():
            continue
        for path in sorted(directory.rglob("*.desktop")):
            desktop_id = path.relative_to(directory).as_posix().replace("/", "-")
            if desktop_id in seen:
                continue
            seen.add(desktop_id)
            entry = configparser.ConfigParser(interpolation=None)
            try:
                with path.open(encoding="utf-8") as desktop_file:
                    entry.read_file(desktop_file)
                desktop_entry = entry["Desktop Entry"]
            except (OSError, KeyError, configparser.Error, UnicodeError):
                continue
            wm_class = desktop_entry.get("StartupWMClass", "").casefold()
            if sought in {path.stem.casefold(), wm_class}:
                matches.append(desktop_id)
    if len(matches) == 1:
        return matches[0]
    if not matches:
        LOGGER.warning("Skipping window with unresolved app identity %r", app_class)
    else:
        LOGGER.warning(
            "Skipping window with ambiguous app identity %r: %s",
            app_class,
            ", ".join(matches),
        )
    return None


def _workspace_metadata(workspace):
    if not isinstance(workspace, dict):
        return None
    return {
        key: workspace[key]
        for key in ("id", "name")
        if key in workspace and isinstance(workspace[key], (int, str))
    }


def _normalized_geometry(client, monitor):
    try:
        at_x, at_y = client["at"]
        width, height = client["size"]
        monitor_width = monitor["width"]
        monitor_height = monitor["height"]
        monitor_x = monitor.get("x", 0)
        monitor_y = monitor.get("y", 0)
        if monitor_width <= 0 or monitor_height <= 0:
            return None
        return {
            "x": (at_x - monitor_x) / monitor_width,
            "y": (at_y - monitor_y) / monitor_height,
            "width": width / monitor_width,
            "height": height / monitor_height,
        }
    except (KeyError, TypeError, ValueError, ZeroDivisionError):
        return None


def build_snapshot(clients, monitors, active_workspace, desktop_dirs=None):
    monitor_by_id = {monitor.get("id"): monitor for monitor in monitors}
    saved_clients = []
    for client in clients:
        app_class = (
            client.get("class") or client.get("initialClass") or client.get("appId")
        )
        desktop_id = resolve_desktop_id(app_class, desktop_dirs)
        if desktop_id is None:
            continue
        monitor = monitor_by_id.get(client.get("monitor"), {})
        saved = {
            "desktopId": desktop_id,
            "workspace": _workspace_metadata(client.get("workspace")),
            "monitor": monitor.get("name"),
            "floating": bool(client.get("floating", False)),
            "fullscreen": bool(client.get("fullscreen", 0)),
        }
        if saved["floating"]:
            geometry = _normalized_geometry(client, monitor)
            if geometry is not None:
                saved["geometry"] = geometry
        saved_clients.append(saved)
    return {
        "version": SNAPSHOT_VERSION,
        "eligible": False,
        "capturedAt": datetime.now(timezone.utc).isoformat(),
        "activeWorkspace": _workspace_metadata(active_workspace),
        "clients": saved_clients,
    }


def capture_snapshot(deadline=None, desktop_dirs=None, run=None):
    run = subprocess.run if run is None else run
    results = []
    for query in ("clients", "monitors", "activeworkspace"):
        timeout = IPC_TIMEOUT_SECONDS
        if deadline is not None:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("shutdown snapshot deadline exceeded")
            timeout = min(timeout, remaining)
        result = run(
            ["hyprctl", "-j", query],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=True,
        )
        results.append(json.loads(result.stdout))
    clients, monitors, active_workspace = results
    return build_snapshot(clients, monitors, active_workspace, desktop_dirs)


def parse_logind_signal(line):
    match = re.search(r"\.PrepareForShutdown\s+\((true|false),?\)", line)
    if match is None:
        return None
    return match.group(1) == "true"


def read_logind_events(stream, events, monotonic=None):
    monotonic = time.monotonic if monotonic is None else monotonic
    try:
        for line in stream:
            shutting_down = parse_logind_signal(line)
            if shutting_down is not None:
                events.put((shutting_down, monotonic()))
    except (OSError, ValueError) as error:
        LOGGER.warning("logind signal reader stopped: %s", error)
    finally:
        events.put(None)


def shutdown_deadline(delay_max_usec, now=None):
    current = time.monotonic() if now is None else now
    deadline = current + delay_max_usec / 1_000_000 - SHUTDOWN_SAFETY_MARGIN_SECONDS
    if deadline <= current:
        raise TimeoutError("logind shutdown delay is too short to save a snapshot")
    return deadline


def logind_delay_max_usec(run=None):
    run = subprocess.run if run is None else run
    result = run(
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
        ],
        capture_output=True,
        text=True,
        timeout=1.0,
        check=True,
    )
    match = re.search(r"<uint64\s+(\d+)>", result.stdout)
    if match is None:
        raise ValueError("could not parse logind delay limit")
    return int(match.group(1))


def start_delay_inhibitor(popen=None, sleep=None):
    popen = subprocess.Popen if popen is None else popen
    sleep = time.sleep if sleep is None else sleep
    try:
        process = popen(
            [
                "systemd-inhibit",
                "--what=shutdown",
                "--mode=delay",
                "--who=Hyprland session capture",
                "--why=Writing the final session snapshot",
                "sleep",
                "infinity",
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError as error:
        LOGGER.warning("Could not acquire logind delay inhibitor: %s", error)
        return None
    sleep(0.1)
    if process.poll() is not None:
        LOGGER.warning("logind delay inhibitor exited before acquiring its lock")
        return None
    return process


def release_delay_inhibitor(process):
    if process is None or process.poll() is not None:
        return
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        process.wait(timeout=0.5)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait()


class EventDebouncer:
    def __init__(self, delay):
        self.delay = delay
        self.deadline = None
        self.shutdown_pending = False

    def set_shutdown_pending(self, pending):
        self.shutdown_pending = pending
        if pending:
            self.deadline = None

    def notify(self, event, now=None):
        if self.shutdown_pending or event.partition(">>")[0] not in RELEVANT_EVENTS:
            return False
        self.deadline = (time.monotonic() if now is None else now) + self.delay
        return True

    def due(self, now=None):
        current = time.monotonic() if now is None else now
        return self.deadline is not None and current >= self.deadline


def _start_logind_monitor():
    return subprocess.Popen(
        [
            "gdbus",
            "monitor",
            "--system",
            "--dest",
            "org.freedesktop.login1",
            "--object-path",
            "/org/freedesktop/login1",
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        bufsize=1,
    )


def _handle_shutdown_event(shutting_down, path, inhibitor, signal_time=None):
    if not shutting_down:
        try:
            handle_shutdown_signal(False, path)
        except Exception:
            LOGGER.exception("Could not clear cancelled-shutdown eligibility")
        release_delay_inhibitor(inhibitor)
        return start_delay_inhibitor()

    if inhibitor is None:
        try:
            clear_snapshot_eligibility(path)
        except Exception:
            LOGGER.exception("Could not clear stale snapshot eligibility")
        LOGGER.warning("No logind delay inhibitor; skipping clean-shutdown snapshot")
        return None

    signal_time = time.monotonic() if signal_time is None else signal_time
    marker_cleared = False
    try:
        delay_max = logind_delay_max_usec()
        deadline = shutdown_deadline(delay_max, now=signal_time)

        def capture_final_snapshot():
            nonlocal marker_cleared
            marker_cleared = True
            return capture_snapshot(deadline=deadline)

        handle_shutdown_signal(
            True,
            path,
            capture=capture_final_snapshot,
            deadline=deadline,
        )
        LOGGER.info("Saved eligible snapshot for orderly shutdown")
    except Exception:
        LOGGER.exception("Could not save an eligible shutdown snapshot")
        if not marker_cleared:
            try:
                clear_snapshot_eligibility(path)
            except Exception:
                LOGGER.exception("Could not clear failed-shutdown eligibility")
    finally:
        release_delay_inhibitor(inhibitor)
    return None


def main():
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(message)s",
    )
    signature = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE")
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR")
    if not signature or not runtime_dir:
        LOGGER.error("Hyprland runtime environment is unavailable")
        return 1

    socket_path = Path(runtime_dir) / "hypr" / signature / ".socket2.sock"
    event_socket = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        event_socket.connect(str(socket_path))
        event_socket.setblocking(False)
    except OSError:
        LOGGER.exception("Could not connect to Hyprland event socket %s", socket_path)
        event_socket.close()
        return 1

    selector = selectors.DefaultSelector()
    selector.register(event_socket, selectors.EVENT_READ, "hyprland")
    logind = None
    logind_events = queue.Queue()
    logind_reader = None
    try:
        logind = _start_logind_monitor()
        if logind.stdout is None:
            raise RuntimeError("gdbus monitor has no output stream")
        logind_reader = threading.Thread(
            target=read_logind_events,
            args=(logind.stdout, logind_events),
            daemon=True,
        )
        logind_reader.start()
    except (OSError, RuntimeError):
        LOGGER.exception("Could not monitor logind shutdown signals")
        if logind is not None:
            logind.terminate()
            logind.wait()
        logind = None

    inhibitor = start_delay_inhibitor() if logind is not None else None
    state_path = snapshot_path()
    debouncer = EventDebouncer(delay=0.5)
    session_touched = False
    hypr_buffer = b""
    running = True
    logind_available = logind_reader is not None

    def request_stop(_signum, _frame):
        nonlocal running
        running = False

    def handle_logind_events():
        nonlocal inhibitor, logind_available
        while True:
            try:
                event = logind_events.get_nowait()
            except queue.Empty:
                return
            if event is None:
                if logind_available:
                    LOGGER.warning("logind signal monitor stopped")
                    logind_available = False
                    release_delay_inhibitor(inhibitor)
                    inhibitor = None
                continue
            if logind_available:
                shutting_down, signal_time = event
                debouncer.set_shutdown_pending(shutting_down)
                inhibitor = _handle_shutdown_event(
                    shutting_down, state_path, inhibitor, signal_time=signal_time
                )

    old_sigterm = signal.signal(signal.SIGTERM, request_stop)
    old_sigint = signal.signal(signal.SIGINT, request_stop)
    try:
        while running:
            handle_logind_events()
            timeout = 0.1 if logind_available else 0.5
            if debouncer.deadline is not None:
                timeout = max(0.0, min(timeout, debouncer.deadline - time.monotonic()))
            for key, _ in selector.select(timeout):
                if key.data == "hyprland":
                    try:
                        chunk = event_socket.recv(65536)
                    except OSError:
                        LOGGER.exception("Hyprland event socket failed")
                        running = False
                        break
                    if not chunk:
                        LOGGER.warning("Hyprland event socket closed")
                        running = False
                        break
                    hypr_buffer += chunk
                    while b"\n" in hypr_buffer:
                        line, hypr_buffer = hypr_buffer.split(b"\n", 1)
                        debouncer.notify(line.decode(errors="replace"))

            handle_logind_events()
            if debouncer.due():
                debouncer.deadline = None
                try:
                    if not session_touched:
                        clear_snapshot_eligibility(state_path)
                        session_touched = True
                    write_snapshot(capture_snapshot(), state_path)
                except Exception:
                    LOGGER.exception("Could not write a Hyprland session snapshot")
    except Exception:
        LOGGER.exception("Session capture loop stopped unexpectedly")
        return 1
    finally:
        signal.signal(signal.SIGTERM, old_sigterm)
        signal.signal(signal.SIGINT, old_sigint)
        release_delay_inhibitor(inhibitor)
        if logind is not None:
            logind.terminate()
            try:
                logind.wait(timeout=0.5)
            except subprocess.TimeoutExpired:
                logind.kill()
                logind.wait()
            if logind_reader is not None:
                logind_reader.join(timeout=0.5)
            logind.stdout.close()
        selector.unregister(event_socket)
        selector.close()
        event_socket.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
