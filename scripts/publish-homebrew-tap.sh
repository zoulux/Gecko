#!/usr/bin/env bash
set -euo pipefail

# Syncs Casks/gecko.rb to git@github.com:zoulux/homebrew-gecko.git as a clean fast-forward commit
# so `brew update` (`git rebase origin/main`) never encounters unrelated-history conflicts.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TAP_REMOTE="${1:-git@github.com:zoulux/homebrew-gecko.git}"
WORK_DIR="$(mktemp -d /tmp/homebrew_gecko_tap.XXXXXX)"
trap 'rm -rf "$WORK_DIR"' EXIT

if git clone --branch main "$TAP_REMOTE" "$WORK_DIR/repo" 2>/dev/null; then
    cd "$WORK_DIR/repo"
else
    mkdir -p "$WORK_DIR/repo"
    cd "$WORK_DIR/repo"
    git init -b main
    git remote add origin "$TAP_REMOTE"
fi

mkdir -p Casks
cp "$ROOT_DIR/Casks/gecko.rb" Casks/gecko.rb

cat << 'EOF' > README.md
# Homebrew Tap for Gecko

Install **Gecko** on macOS 15+ (Apple Silicon) with a single command:

```bash
brew install --cask zoulux/gecko/gecko
```

Upgrade to the latest version:

```bash
brew update && brew upgrade --cask gecko
```

Main repository: https://github.com/zoulux/Gecko
EOF

VERSION="$(grep -E '^  version "' Casks/gecko.rb | sed -E 's/.*"([^"]+)".*/\1/' || echo "latest")"

git add Casks/gecko.rb README.md
if [[ -z "$(git status --porcelain)" ]]; then
    echo "ℹ️  Homebrew Tap is already up to date (v${VERSION})"
    exit 0
fi

git commit -m "gecko ${VERSION}"
git push origin main
echo "✅ Synced Casks/gecko.rb (v${VERSION}) to $TAP_REMOTE"
