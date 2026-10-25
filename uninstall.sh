#!/bin/zsh
# Removes StorageBar, its login item and its saved history.
LABEL=com.abdulfatiraziz.storagebar
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
pkill -x StorageBar 2>/dev/null || true
rm -rf "$HOME/Applications/StorageBar.app" "$HOME/Library/Application Support/StorageBar"
defaults delete "$LABEL" 2>/dev/null || true
echo "StorageBar removed."
