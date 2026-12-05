# Plan: QML intellisense for QuickShell

Status: in progress

Tasks (each verifiable):

1. ✅ `docs/SPEC.md` — goals, non-goals, config model, acceptance criteria (approved)
2. ✅ `docs/DECISIONS.md` — record extension, path, install method, existing-key preservation
3. `vscode/extensions.txt` — append `darealshinji.qml-vscode`
   - Test: `grep -q "darealshinji.qml-vscode" vscode/extensions.txt`
4. `vscode/.config/vscode/settings.json` — add `qml.qmlImportPaths` and `qml.qmlTypesPaths` pointing at `/usr/lib/qt6/qml/Quickshell`, keep `kiroAgent.configureMCP`
   - Test: JSON parses; both QML keys present with `/usr/lib/qt6/qml/Quickshell`; no existing keys removed or reordered
5. Verify QuickShell `.qmltypes` exist for imported modules (Bluetooth, Services.Mpris, Services.Notifications)
   - Test: `ls /usr/lib/qt6/qml/Quickshell/Bluetooth/*.qmltypes /usr/lib/qt6/qml/Quickshell/Services/Mpris/*.qmltypes /usr/lib/qt6/qml/Quickshell/Services/Notifications/*.qmltypes`
6. Manual step (documented, not scripted): install `darealshinji.qml-vscode` in VS Code OSS
   - Test: `code --list-extensions | grep darealshinji.qml-vscode` (optional, user-performed)
7. Commit as its own concern (QML/vscode only); do not bundle unrelated changes
   - Test: `git status --short` shows only `vscode/` + `docs/` files

Done = intellisense works for Quickshell types in `shell.qml` after stow + extension install.
