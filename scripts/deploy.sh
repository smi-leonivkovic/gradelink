#!/bin/bash
# Builds the app, copies it to the MacBook and starts the receiver there.
# Usage: scripts/deploy.sh <ssh target> [ssh options...]
set -euo pipefail
cd "$(dirname "$0")/.."
target=${1:?ssh target of the MacBook missing}
shift
./scripts/build-app.sh
ssh "$@" "$target" 'mkdir -p ~/Applications; pkill -x gradelink || true'
rsync -a --delete -e "ssh $*" dist/GradeLink.app/ "$target:Applications/GradeLink.app/"
ssh "$@" "$target" 'open -n ~/Applications/GradeLink.app --stderr ~/Library/Logs/GradeLink.log --args receive'
