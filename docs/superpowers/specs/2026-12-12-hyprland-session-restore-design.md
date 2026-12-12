# Hyprland Session Restore

**Status:** Design approved in chat; awaiting written-spec review  
**Date:** 2026-12-12

## Summary

Add best-effort restoration of Hyprland GUI windows after an orderly system
shutdown or reboot. The feature snapshots Hyprland window and workspace
metadata while the session is running, marks the latest snapshot eligible only
when systemd-logind reports an orderly shutdown, and consumes it once during
the next Hyprland startup.

This restores launchable applications and approximate workspace placement. It
does not checkpoint process memory or replace application-specific recovery for
documents, tabs, or unsaved work.

## Goals

- Restore recognized GUI applications and approximate their workspaces and
  floating-window placement after an orderly `poweroff`, reboot, or graceful
  physical power-button press.
- Keep snapshot state per user under `$XDG_STATE_HOME`, falling back to
  `~/.local/state`.
- Restore a snapshot at most once.
- Continue normal startup and shutdown when the snapshot is missing, invalid,
  or only partially restorable.
- Avoid persisting private window titles or arbitrary process arguments.

## Non-goals

- Resuming exact process memory, shell child processes, background daemons, or
  unsaved application state.
- Guaranteeing restoration after a crash, forced power cut, or loss of power.
- Restoring from suspend; suspend already preserves the running session.
- Guaranteeing exact tiling order, duplicate-window behavior, or layout across
  different monitor topologies.
- Installing a system-wide power policy override. On the inspected host,
  systemd-logind currently reports `HandlePowerKey=poweroff`; a short press
  already requests orderly shutdown.

## Architecture

### Session helper

A per-user helper is started from the existing Hyprland startup hook in
[`hyprland/autostart.lua`](../../../hypr/.config/hypr/hyprland/autostart.lua).
It inherits the compositor environment and performs two jobs:

1. Subscribe to Hyprland's event socket and debounce relevant window,
   workspace, and monitor changes.
2. Observe systemd-logind's `PrepareForShutdown` signal on the system D-Bus.

For Hyprland state, the helper queries the compositor's JSON IPC responses
rather than trying to infer the layout from process state. The logind signal
provides the orderly-shutdown boundary shared by terminal `poweroff` and the
physical power button when it is handled by logind.

### Snapshot lifecycle

- On helper startup, read and validate any eligible snapshot from the previous
  session, then atomically clear its eligibility before attempting launches.
  Keep the validated data only for this one restore attempt; do not retry it on
  later starts.
- On relevant Hyprland events, write the latest snapshot to a temporary file
  and atomically rename it into place.
- On `PrepareForShutdown(true)`, take one final snapshot, mark it eligible, and
  release the bounded shutdown-delay inhibitor.
- On `PrepareForShutdown(false)`, clear eligibility because shutdown was
  cancelled.
- At the next Hyprland startup, restore the validated prior snapshot once.
  Then begin recording the new session. A missing or unclean snapshot is not
  restored.

The helper may hold a logind delay inhibitor so it can finish the final quick
write. It must release the inhibitor as soon as the write completes. If the
helper fails or exceeds logind's configured delay limit, shutdown proceeds and
the snapshot must not be marked eligible.

### Snapshot contents and application resolution

Use a versioned JSON format. Store only the information needed for best-effort
reconstruction:

- App identity resolved from the Hyprland client class/app ID and installed
  XDG desktop entries.
- Workspace and monitor identity.
- Floating/fullscreen state.
- Normalized geometry for floating windows.
- The last active workspace.

Do not store client titles, raw command lines, URLs, or process IDs as persistent
launch data. Resolve launchable applications through desktop entries without
evaluating untrusted text as a shell command. If identity resolution is
ambiguous or unavailable, skip that client and log why.

At restore time, launch recognized applications, wait briefly for their
windows to appear, and reapply workspace and supported placement metadata via
Hyprland IPC. Where one application owns multiple windows or does not expose
enough metadata to recreate them, restoration is best-effort and may differ
from the previous layout.

## Failure behavior and privacy

- A failed IPC query, D-Bus subscription, snapshot write, or schema validation
  is reported explicitly; it must not prevent shutdown or normal Hyprland
  startup.
- Shutdown proceeds when the bounded delay expires. A failed final save must
  not set the clean-shutdown marker.
- Consume the marker before relaunching apps so partial failures cannot create
  an automatic duplicate-launch loop.
- Log missing or unsupported app identities and continue restoring the
  remaining recognized apps.
- Keep the state directory private to the user and create snapshot files with
  owner-only permissions.

## Verification

Focused automated tests should use temporary state directories and mocked
Hyprland/logind inputs. Cover:

- Debounced event updates and atomic snapshot replacement.
- Clean shutdown eligibility versus crash/unclean startup.
- Cancelled shutdown clearing eligibility.
- Invalid or unsupported snapshot versions.
- Unknown app identities being logged and skipped.
- One-shot consumption before launches and partial restore failures.
- Floating geometry fallback when monitor dimensions differ.

Tests must simulate notifications; they must never invoke actual system
poweroff or reboot commands. Manual validation should confirm that the helper
starts with Hyprland, a graceful shutdown writes an eligible snapshot, and the
next login restores recognized applications without blocking startup.

## References

- [Hyprland IPC documentation](https://wiki.hypr.land/IPC/)
- [systemd-logind D-Bus API](https://www.freedesktop.org/software/systemd/man/latest/org.freedesktop.login1.html)
- [systemd logind configuration](https://www.freedesktop.org/software/systemd/man/latest/logind.conf.html)
