#!/bin/bash
# Opens a synthetic PDF in the built app and waits for its recognized text to be saved,
# which covers launching, sandboxed file access, OCR, page composition, and the cache.
# It deletes the app's saved text and quits any running copy, so outside CI it asks for a flag.
set -euo pipefail
if [ -z "${CI:-}" ] && [ "${1:-}" != "--clear-saved-text" ]; then
    echo "This deletes PDFCopy's saved text. To continue: bash scripts/smoke-test.sh --clear-saved-text"; exit 2
fi
cd "$(dirname "$0")/.."
APP="$PWD/dist/PDFCopy.app"
CONTAINER="$HOME/Library/Containers/local.pdfcopy.app"
SAVED="$CONTAINER/Data/Library/Caches/PDFCopy"
UNSANDBOXED="$HOME/Library/Caches/PDFCopy"

swift scripts/make-sample.swift
pkill -x PDFCopy || true
trap 'pkill -x PDFCopy || true' EXIT
# Text saved by a build from before the sandbox must be cleaned up, not orphaned.
# macOS migrates it only when it creates the app's container.
if [ ! -e "$CONTAINER" ]; then
    mkdir -p "$UNSANDBOXED/Recognized-v3"
    echo old > "$UNSANDBOXED/Recognized-v3/old.pdf"
    CHECK_OLD=("$UNSANDBOXED/Recognized-v3" "$SAVED/Recognized-v3")
fi
rm -rf "$SAVED"

open -a "$APP" "$PWD/dist/Sample.pdf"
for _ in $(seq 60); do
    if compgen -G "$SAVED/Recognized-v4/*.pdf" > /dev/null; then break; fi
    sleep 1
done
ls -lR "$SAVED" || true
pgrep -x PDFCopy > /dev/null || { echo "PDFCopy is not running"; exit 1; }
SAVED_PDF=$(compgen -G "$SAVED/Recognized-v4/*.pdf" | head -1) || { echo "No recognized text was saved"; exit 1; }
swift - "$SAVED_PDF" <<'SWIFT'
import Foundation
import PDFKit
let text = PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments.last!))?.string ?? ""
for expected in ["This sentence is an image until OCR runs.", "This sentence already has selectable text."] where !text.contains(expected) {
    print("Missing: \(expected)\n\(text)"); exit(1)
}
SWIFT
for old in ${CHECK_OLD[@]+"${CHECK_OLD[@]}"}; do
    if [ -e "$old" ]; then echo "Outdated saved text was left at $old"; exit 1; fi
done
echo "Smoke test passed"
