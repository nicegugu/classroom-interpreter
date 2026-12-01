#!/bin/zsh
# Build 课堂同传.app (menu bar app with the floating subtitle window). Needs only the Command Line Tools.
set -euo pipefail
cd "${0:A:h}/.."

swift build -c release --product LectureFloat 2>&1 | tail -1

APP="课堂同传.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/defaults/glossaries"
cp .build/release/LectureFloat "$APP/Contents/MacOS/LectureFloat"
cp App/Info.plist "$APP/Contents/Info.plist"
# Starter glossaries; copied to ~/Library/Application Support/LectureFloat/terms on first launch (user edits are kept).
cp glossary.tsv corrections.tsv "$APP/Contents/Resources/defaults/"
cp glossaries/*.tsv "$APP/Contents/Resources/defaults/glossaries/"
codesign --force --sign - "$APP" 2>&1 | grep -v "replacing existing signature" || true
echo "built $APP"
