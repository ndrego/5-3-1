#!/bin/sh
# Stamp the built Info.plist with the git commit count (CFBundleVersion) and
# short hash (GitCommit, "+" if there were uncommitted changes), so the phone
# and watch can show exactly which build they're running. Both targets run
# this against the same checkout, so their CFBundleVersions always match
# (required for an embedded watch app).
set -e
PLIST="$TARGET_BUILD_DIR/$INFOPLIST_PATH"
COUNT=$(git -C "$SRCROOT" rev-list --count HEAD 2>/dev/null || echo 1)
HASH=$(git -C "$SRCROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)
if ! git -C "$SRCROOT" diff --quiet HEAD -- . ':(exclude).claude' 2>/dev/null; then
    HASH="$HASH+"
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $COUNT" "$PLIST"
/usr/libexec/PlistBuddy -c "Delete :GitCommit" "$PLIST" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c "Add :GitCommit string $HASH" "$PLIST"
