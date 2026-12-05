# Spec: QML intellisense for QuickShell in VS Code

## Goal
Give VS Code language intellisense (completion, hover docs, go-to-definition) for QuickShell QML types (`PanelWindow`, `NotificationServer`, `Mpris`, `BluetoothAdapter`, and every Quickshell module) when editing QML files under `mshell/.config/quickshell/`, via the QML Language Server extension consuming QuickShell's shipped `.qmltypes` files.

## Users
- lucifer (single-user dotfiles; edits `mshell/.config/quickshell/*.qml`)

## Constraints
- VS Code OSS, config stowed from `vscode/.config/vscode/` to `~/.config/vscode/`
- Extension list source of truth: `vscode/extensions.txt`
- QuickShell QML modules installed system-wide at `/usr/lib/qt6/qml/Quickshell`, each with `qmldir` + `.qmltypes`
- No secrets, no network calls, no CI, no container
- "Nothing less, nothing more": only editor config for QML intellisense; no new tooling, no package installs, no changes to `shell.qml`

## Non-goals
- Installing the extension automatically via CLI (install manually from `extensions.txt`)
- Formatting/linting QML, or a QML debugger
- Generating `.qmltypes` (QuickShell already ships them)
- Changing how QuickShell runs or is packaged
- Multi-machine portability beyond this workstation (absolute path is fine)

## Config model
- `vscode/extensions.txt`: append `darealshinji.qml-vscode`
- `vscode/.config/vscode/settings.json`: add QML Language Server settings
  - `qml.qmlImportPaths: ["/usr/lib/qt6/qml/Quickshell"]`
  - `qml.qmlTypesPaths: ["/usr/lib/qt6/qml/Quickshell"]`
  - `kiroAgent.configureMCP` lives in `./.vscode/settings.json` (repo workspace settings), not in this stowed user settings file — out of scope for this change, nothing to preserve here

## Edge cases
- If QuickShell is reinstalled elsewhere, paths go stale — user updates settings.json
- Extension must be installed manually before settings take effect
- `.qmltypes` provide types; `qmldir` alone would also work but types give hover docs

## Acceptance criteria
- `darealshinji.qml-vscode` present in `vscode/extensions.txt`
- `settings.json` contains both QML path settings pointing at `/usr/lib/qt6/qml/Quickshell`
- Existing `kiroAgent.configureMCP` setting preserved
- After stowing + installing the extension + opening `mshell/.config/quickshell/shell.qml`: `PanelWindow`, `NotificationServer`, `Mpris.players`, `BluetoothAdapter.name` complete and show hover info
- Committed as its own concern (QML/vscode only)

---
Reply "approved" to proceed to design/plan, or request changes.