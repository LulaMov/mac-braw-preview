#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LABEL="com.lulamov.BRAWPreview.BRAWD"
AGENT_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$AGENT_DIR/$LABEL.plist"
APP_BUNDLE="$ROOT_DIR/build/DerivedData/Build/Products/Debug/BRAW Preview.app"
ACTION="${1:-status}"

shift || true
while [[ $# -gt 0 ]]; do
    case "$1" in
        --app)
            shift
            [[ $# -gt 0 ]] || { echo "Missing value for --app" >&2; exit 2; }
            APP_BUNDLE="$1"
            ;;
        -h|--help)
            echo "Usage: $0 {install|uninstall|status} [--app '/path/to/BRAW Preview.app']"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
    shift
done

UID_NUM="$(id -u)"
DOMAIN="gui/$UID_NUM"
BRAWD_BIN="$APP_BUNDLE/Contents/XPCServices/BRAWD.xpc/Contents/MacOS/BRAWD"

case "$ACTION" in
    install)
        if [[ ! -x "$BRAWD_BIN" ]]; then
            echo "ERROR: BRAWD binary not found or not executable: $BRAWD_BIN" >&2
            echo "Run ./scripts/build.sh first." >&2
            exit 1
        fi
        mkdir -p "$AGENT_DIR"
        cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$BRAWD_BIN</string>
		<string>--mach-service</string>
	</array>
	<key>MachServices</key>
	<dict>
		<key>$LABEL</key>
		<true/>
	</dict>
	<key>ProcessType</key>
	<string>Interactive</string>
	<key>RunAtLoad</key>
	<false/>
</dict>
</plist>
EOF
        plutil -lint "$PLIST_PATH" >/dev/null
        if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
            launchctl bootout "$DOMAIN/$LABEL" >/dev/null 2>&1 || true
            for _ in 1 2 3 4 5 6 7 8 9 10; do
                if ! launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
                    break
                fi
                sleep 0.2
            done
        fi
        launchctl bootstrap "$DOMAIN" "$PLIST_PATH"
        echo "Installed and bootstrapped user LaunchAgent: $DOMAIN/$LABEL -> $BRAWD_BIN"
        ;;
    uninstall)
        launchctl bootout "$DOMAIN/$LABEL" >/dev/null 2>&1 || true
        if [[ -f "$PLIST_PATH" ]]; then
            rm -f "$PLIST_PATH"
        fi
        echo "Uninstalled user LaunchAgent: $PLIST_PATH"
        ;;
    status)
        if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
            echo "LOADED: $DOMAIN/$LABEL"
            launchctl print "$DOMAIN/$LABEL" | grep -E "state =|path =|program =|endpoints" | head -n 10 || true
        else
            echo "NOT LOADED: $DOMAIN/$LABEL"
            exit 1
        fi
        ;;
    *)
        echo "Usage: $0 {install|uninstall|status} [--app /path/to/MacBRAWPreview.app]" >&2
        exit 2
        ;;
esac
