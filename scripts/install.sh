#!/bin/bash
# Builds GradeLink from source, installs it to ~/Applications and opens it. Run it again to update.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 15 ]; then
    echo "GradeLink needs macOS 15 or later." >&2
    exit 1
fi
if ! xcrun --find swift >/dev/null 2>&1; then
    echo "Install Apple's developer tools first: xcode-select --install" >&2
    exit 1
fi
scripts/make-signing-identity.sh
scripts/build-app.sh
pkill -f 'GradeLink.app/Contents/MacOS/gradelink' || true
for _ in $(seq 50); do pgrep -f 'GradeLink.app/Contents/MacOS/gradelink' >/dev/null || break; sleep 0.1; done
mkdir -p ~/Applications
rsync -a --delete dist/GradeLink.app/ ~/Applications/GradeLink.app/
open ~/Applications/GradeLink.app
echo "Installed to ~/Applications/GradeLink.app. GradeLink is in the menu bar."
