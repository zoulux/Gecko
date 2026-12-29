#!/usr/bin/env bash
set -euo pipefail

# Syncs Casks/gecko.rb to git@github.com:zoulux/homebrew-gecko.git
# Once https://github.com/zoulux/homebrew-gecko exists, users can install in one command:
#   brew install --cask zoulux/gecko/gecko

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TAP_REMOTE="${1:-git@github.com:zoulux/homebrew-gecko.git}"
WORK_DIR="$(mktemp -d /tmp/homebrew_gecko_tap.XXXXXX)"
trap 'rm -rf "$WORK_DIR"' EXIT

mkdir -p "$WORK_DIR/Casks"
cp "$ROOT_DIR/Casks/gecko.rb" "$WORK_DIR/Casks/gecko.rb"

cat << 'EOF' > "$WORK_DIR/README.md"
# Homebrew Tap for Gecko

Install **Gecko** on macOS 15+ (Apple Silicon) with a single command:

```bash
brew install --cask zoulux/gecko/gecko
```

Main repository: https://github.com/zoulux/Gecko
EOF

cd "$WORK_DIR"
git init -b main
git add Casks/gecko.rb README.md
git commit -m "cask(gecko): sync Casks/gecko.rb"
git remote add origin "$TAP_REMOTE"
git push -f origin main
echo "✅ Synced Casks/gecko.rb to $TAP_REMOTE"
