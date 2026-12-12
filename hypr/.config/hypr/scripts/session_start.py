#!/usr/bin/env python3
"""Wait for Hyprland IPC, restore the prior session, then start capture."""

import logging
import subprocess
import sys
import time
from pathlib import Path


LOGGER = logging.getLogger("session_start")


def start_session(run, restore, popen, timeout, interval, capture_script, executable):
    deadline = time.monotonic() + timeout
    while True:
        try:
            run(
                ["hyprctl", "-j", "clients"],
                capture_output=True,
                text=True,
                check=True,
            )
        except Exception:
            if time.monotonic() >= deadline:
                LOGGER.error("Timed out waiting for Hyprland IPC")
                return 1
            remaining = deadline - time.monotonic()
            time.sleep(max(0.0, min(interval, remaining)) if interval > 0 else 0)
            continue
        break

    try:
        restore()
    except Exception:
        LOGGER.exception("Session restore failed")
    popen(
        [executable, capture_script],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    return 0


def main():
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(message)s",
    )
    scripts_dir = str(Path(__file__).resolve().parent)
    if scripts_dir not in sys.path:
        sys.path.insert(0, scripts_dir)
    import session_restore

    return start_session(
        run=subprocess.run,
        restore=session_restore.restore_snapshot,
        popen=subprocess.Popen,
        timeout=10,
        interval=0.2,
        capture_script=Path(__file__).with_name("session_capture.py"),
        executable=sys.executable,
    )


if __name__ == "__main__":
    raise SystemExit(main())
