# AGENTS.md

## Build

No Xcode project, no Swift Package Manager. Raw multi-file `swiftc` compilation via `make`.

```bash
make          # builds build/FilenMount.app (Universal arm64 + x86_64 binary)
make run      # builds and runs the app
make clean    # removes the build directory
```

The Makefile compiles for arm64 and x86_64 separately via `swiftc -target`, then merges them into a universal binary via `lipo`. It also converts `icons/icon.png` to `.icns` via `sips` + `iconutil`, and copies `Info.plist` and PDF resources.

## Architecture

- **Multi-file Swift app**: Compiled in a single target.
- **LSUIElement = true**: Menu-bar-only app (no Dock icon, no main window).
- **FilenMount.swift**: Main App Delegate and AppKit status bar menu configuration. Rebuilds menu dynamically on AppState updates.
- **RcloneManager.swift**: Handles rclone executable search, downloading/extracting the universal OS X binary if missing, and rclone-level configuration/remotes management.
- **KeychainHelper.swift**: Securely stores password and API key credentials using Security framework.
- **AppState.swift**: ObservableState bridging class. Manages the mount process, dynamic status indicators, login items, and auto-refresh loops.
- **SettingsView.swift**: SwiftUI settings interface hosted inside a floating NSWindow.

## Key Dependencies

- **rclone**: Checks managed path (`~/Library/Application Support/FilenMount/rclone`), standard paths (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`), then falls back to `which rclone`. Auto-downloads a universal binary if nothing found.
- **macFUSE/osxfuse**: Required on the system for mounting to succeed.
- **Frameworks**: AppKit, Foundation, SwiftUI, Security.

## Gotchas

- **FUSE Mount Cleanup**: Ensures unmounting always happens on quit, SIGTERM, SIGINT, and `atexit` via `performSignalUnmount()` which redirects to `AppState.shared.unmount()`. Guarded against double execution with `_signalUnmountDone`.
- **API Key**: Filen API key can only be obtained via the Filen CLI (`export-api-key`). The Connect popup guides the user regarding this.
- **Login Items**: Handled by writing/unloading a LaunchAgent plist at `~/Library/LaunchAgents/com.filenmount.app.plist`.
- No tests or CI are present. Always verify by compiling with `make` and testing the mount/unmount loops manually.
