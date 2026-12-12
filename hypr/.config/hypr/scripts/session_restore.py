#!/usr/bin/env python3
"""Restore recognized clients from an eligible Hyprland session snapshot."""

import configparser
import json
import logging
import os
import stat
import subprocess
import tempfile
import time
from pathlib import Path


SNAPSHOT_VERSION = 1
LOGGER = logging.getLogger("session_restore")


def _snapshot_path(env):
    state_home = env.get("XDG_STATE_HOME") or str(
        Path(env.get("HOME", Path.home())) / ".local/state"
    )
    return Path(state_home) / "hyprland-session" / "snapshot.json"


def _desktop_directories(env):
    data_home = env.get("XDG_DATA_HOME") or str(
        Path(env.get("HOME", Path.home())) / ".local/share"
    )
    data_dirs = env.get("XDG_DATA_DIRS", "/usr/local/share:/usr/share")
    return [Path(data_home) / "applications"] + [
        Path(directory) / "applications"
        for directory in data_dirs.split(":")
        if directory
    ]


def _valid_snapshot(payload):
    if (
        not isinstance(payload, dict)
        or payload.get("version") != SNAPSHOT_VERSION
        or payload.get("eligible") is not True
        or not isinstance(payload.get("clients"), list)
    ):
        return False
    return all(
        isinstance(client, dict)
        and isinstance(client.get("desktopId"), str)
        and client["desktopId"].endswith(".desktop")
        and "/" not in client["desktopId"]
        and "\\" not in client["desktopId"]
        and isinstance(client.get("floating"), bool)
        and isinstance(client.get("fullscreen"), bool)
        for client in payload["clients"]
    )


def _write_snapshot(payload, path):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.parent.chmod(0o700)
    fd, temp_name = tempfile.mkstemp(prefix=".snapshot-", dir=path.parent)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as snapshot_file:
            json.dump(payload, snapshot_file, separators=(",", ":"), ensure_ascii=False)
            snapshot_file.write("\n")
            snapshot_file.flush()
            os.fsync(snapshot_file.fileno())
        os.replace(temp_name, path)
    except BaseException:
        try:
            os.unlink(temp_name)
        except FileNotFoundError:
            pass
        raise


def consume_snapshot(path):
    path = Path(path)
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
        LOGGER.warning("Discarding unsafe session snapshot at %s", path)
        path.unlink(missing_ok=True)
        return None
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError, UnicodeDecodeError) as error:
        LOGGER.warning("Discarding invalid session snapshot at %s: %s", path, error)
        path.unlink(missing_ok=True)
        return None
    if not _valid_snapshot(payload):
        LOGGER.warning("Discarding invalid or ineligible session snapshot at %s", path)
        if isinstance(payload, dict) and payload.get("eligible") is not True:
            return None
        path.unlink(missing_ok=True)
        return None

    payload["eligible"] = False
    try:
        _write_snapshot(payload, path)
    except Exception:
        LOGGER.exception("Could not consume session snapshot at %s", path)
        path.unlink(missing_ok=True)
        return None
    return payload


def _desktop_entry(desktop_id, desktop_dirs):
    if not desktop_id.endswith(".desktop") or "/" in desktop_id or "\\" in desktop_id:
        LOGGER.warning("Skipping unsupported desktop identity %r", desktop_id)
        return None
    for directory in desktop_dirs:
        directory = Path(directory)
        if not directory.is_dir():
            continue
        matches = [
            path
            for path in sorted(directory.rglob("*.desktop"))
            if path.relative_to(directory).as_posix().replace("/", "-") == desktop_id
        ]
        if not matches:
            continue
        if len(matches) != 1:
            LOGGER.warning("Skipping ambiguous desktop identity %r", desktop_id)
            return None
        entry = configparser.ConfigParser(interpolation=None)
        try:
            with matches[0].open(encoding="utf-8") as desktop_file:
                entry.read_file(desktop_file)
            desktop = entry["Desktop Entry"]
        except (OSError, KeyError, configparser.Error, UnicodeError) as error:
            LOGGER.warning("Skipping invalid desktop entry %r: %s", desktop_id, error)
            return None
        try:
            supported = (
                desktop.get("Type") == "Application"
                and not desktop.getboolean("Hidden", fallback=False)
                and not desktop.getboolean("NoDisplay", fallback=False)
            )
        except ValueError as error:
            LOGGER.warning("Skipping invalid desktop entry %r: %s", desktop_id, error)
            return None
        if not supported:
            LOGGER.warning("Skipping unsupported desktop entry %r", desktop_id)
            return None
        return desktop
    LOGGER.warning("Skipping uninstalled desktop identity %r", desktop_id)
    return None


def _hyprctl_json(query, run):
    result = run(
        ["hyprctl", "-j", query],
        capture_output=True,
        text=True,
        timeout=1,
        check=True,
    )
    return json.loads(result.stdout)


def _workspace_name(record):
    workspace = record.get("workspace")
    if not isinstance(workspace, dict):
        return None
    name = workspace.get("name")
    if (
        isinstance(name, str)
        and name
        and all(character.isalnum() or character in "_.:+-" for character in name)
    ):
        return name
    workspace_id = workspace.get("id")
    if isinstance(workspace_id, int) and not isinstance(workspace_id, bool):
        return str(workspace_id)
    return None


def _lua_string(value):
    if (
        not isinstance(value, str)
        or not value
        or not all(character.isalnum() or character in "_.:+-" for character in value)
    ):
        return None
    return json.dumps(value)


def _address(client):
    address = client.get("address")
    if (
        isinstance(address, str)
        and address.startswith("0x")
        and all(character in "0123456789abcdefABCDEF" for character in address[2:])
    ):
        return f"address:{address}"
    return None


def _app_classes(desktop_id, desktop):
    classes = {Path(desktop_id).stem.casefold()}
    wm_class = desktop.get("StartupWMClass", "").casefold()
    if wm_class:
        classes.add(wm_class)
    return classes


def _matching_clients(clients, classes, known_addresses):
    matches = []
    for client in clients:
        address = _address(client)
        client_class = (
            client.get("class") or client.get("initialClass") or ""
        ).casefold()
        if address and address not in known_addresses and client_class in classes:
            known_addresses.add(address)
            matches.append(client)
    return matches


def _dispatch(run, expression):
    try:
        run(
            ["hyprctl", "dispatch", expression],
            capture_output=True,
            text=True,
            timeout=1,
            check=True,
        )
    except Exception:
        LOGGER.exception("Could not apply Hyprland session placement")


def _restore_client(record, client, monitor, run):
    address = _address(client)
    workspace = _workspace_name(record)
    if address is None:
        LOGGER.warning("Skipping placement for a window without a valid address")
        return
    window = _lua_string(address)
    workspace_value = _lua_string(workspace) if workspace is not None else None
    monitor_name = monitor.get("name") if isinstance(monitor, dict) else None
    monitor_value = _lua_string(monitor_name) if monitor_name else None

    if workspace_value is not None:
        _dispatch(
            run,
            "hl.dsp.window.move({ window = "
            + window
            + ", workspace = "
            + workspace_value
            + ", follow = false })",
        )
        if monitor_value is not None:
            _dispatch(
                run,
                "hl.dsp.workspace.move({ workspace = "
                + workspace_value
                + ", monitor = "
                + monitor_value
                + " })",
            )

    saved_floating = record.get("floating")
    if isinstance(saved_floating, bool) and client.get("floating") != saved_floating:
        action = "enable" if saved_floating else "disable"
        _dispatch(
            run,
            "hl.dsp.window.float({ window = "
            + window
            + ', action = "'
            + action
            + '" })',
        )

    saved_fullscreen = record.get("fullscreen")
    current_fullscreen = bool(client.get("fullscreen", 0))
    if isinstance(saved_fullscreen, bool) and current_fullscreen != saved_fullscreen:
        action = "set" if saved_fullscreen else "unset"
        _dispatch(
            run,
            "hl.dsp.window.fullscreen({ window = "
            + window
            + ', action = "'
            + action
            + '", mode = "fullscreen" })',
        )

    geometry = record.get("geometry")
    if saved_floating and isinstance(geometry, dict) and monitor:
        try:
            x = round(monitor["x"] + geometry["x"] * monitor["width"])
            y = round(monitor["y"] + geometry["y"] * monitor["height"])
            width = round(geometry["width"] * monitor["width"])
            height = round(geometry["height"] * monitor["height"])
            if min(width, height) <= 0:
                raise ValueError("non-positive restored window size")
        except (KeyError, TypeError, ValueError):
            LOGGER.warning("Skipping invalid floating geometry")
        else:
            _dispatch(
                run,
                f"hl.dsp.window.resize({{ window = {window}, x = {width}, y = {height} }})",
            )
            _dispatch(
                run,
                f"hl.dsp.window.move({{ window = {window}, x = {x}, y = {y} }})",
            )


def _restore_active_workspace(workspace, run):
    name = _workspace_name({"workspace": workspace})
    workspace_value = _lua_string(name) if name is not None else None
    if workspace_value is not None:
        _dispatch(run, f"hl.dsp.focus({{ workspace = {workspace_value} }})")


def restore_snapshot(
    path=None,
    env=None,
    desktop_dirs=None,
    run=None,
    popen=None,
    wait_timeout=10,
):
    env = os.environ if env is None else env
    path = _snapshot_path(env) if path is None else Path(path)
    run = subprocess.run if run is None else run
    popen = subprocess.Popen if popen is None else popen
    directories = _desktop_directories(env) if desktop_dirs is None else desktop_dirs

    snapshot = consume_snapshot(path)
    if snapshot is None:
        return 0
    try:
        monitors = _hyprctl_json("monitors", run)
        current_clients = _hyprctl_json("clients", run)
    except Exception:
        LOGGER.exception("Could not query Hyprland before restoring the session")
        return 0

    monitors_by_name = {
        monitor["name"]: monitor
        for monitor in monitors
        if isinstance(monitor, dict) and isinstance(monitor.get("name"), str)
    }
    fallback_monitor = next(
        (
            monitor
            for monitor in monitors
            if isinstance(monitor, dict) and monitor.get("focused")
        ),
        monitors[0] if monitors else None,
    )
    used_addresses = set()
    launched = 0
    for record in snapshot["clients"]:
        desktop_id = record["desktopId"]
        desktop = _desktop_entry(desktop_id, directories)
        if desktop is None:
            continue
        classes = _app_classes(desktop_id, desktop)
        candidates = _matching_clients(current_clients, classes, used_addresses)
        client = candidates.pop(0) if candidates else None
        if client is None:
            try:
                popen(
                    ["gtk-launch", desktop_id.removesuffix(".desktop")],
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    env=env,
                    start_new_session=True,
                )
                launched += 1
            except Exception:
                LOGGER.exception("Could not launch desktop identity %r", desktop_id)
                continue

            deadline = time.monotonic() + max(0, wait_timeout)
            while True:
                try:
                    current_clients = _hyprctl_json("clients", run)
                except Exception:
                    LOGGER.exception("Could not query Hyprland clients during restore")
                    break
                matches = _matching_clients(current_clients, classes, used_addresses)
                if matches:
                    client = matches[0]
                    break
                if time.monotonic() >= deadline:
                    LOGGER.warning("Timed out waiting for window from %r", desktop_id)
                    break
                time.sleep(min(0.1, deadline - time.monotonic()))
        if client is None:
            continue

        monitor_name = record.get("monitor")
        monitor = (
            monitors_by_name.get(monitor_name)
            if isinstance(monitor_name, str)
            else None
        )
        if monitor is None:
            monitor = fallback_monitor
            monitor_name = monitor.get("name") if isinstance(monitor, dict) else None
        _restore_client(record, client, monitor, run)
    _restore_active_workspace(snapshot.get("activeWorkspace"), run)
    return launched


def main():
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(message)s",
    )
    restore_snapshot()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
