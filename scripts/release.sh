#!/usr/bin/env bash
set -euo pipefail

# End-to-end release publisher for Gecko + Homebrew Tap (`zoulux/homebrew-gecko`)
# Usage: ./scripts/release.sh 1.0.1

VERSION="${1:-}"
if [[ -z "$VERSION" ]]; then
    echo "Usage: $0 <version> (e.g. 1.0.1)" >&2
    exit 1
fi
VERSION="${VERSION#v}"
TAG="v${VERSION}"
UPLOAD_BRANCH="_prebuilt-${TAG}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> [1/5] Updating Info.plist to ${VERSION} & building Gecko-${TAG}-macos-arm64.zip..."
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$ROOT_DIR/Resources/Info.plist"
GECKO_NO_INSTALL=1 ./scripts/bundle-app.sh release
strip -x dist/Gecko.app/Contents/MacOS/Gecko dist/Gecko.app/Contents/MacOS/vision_ocr
codesign --force --deep --sign - --identifier "com.gecko.snipaste" dist/Gecko.app

ZIP_NAME="Gecko-${TAG}-macos-arm64.zip"
ZIP_PATH="$ROOT_DIR/dist/$ZIP_NAME"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent dist/Gecko.app "$ZIP_PATH"
SHA256="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
echo "    Archive SHA256: $SHA256"

echo "==> [2/5] Updating Casks/gecko.rb to version ${VERSION}..."
sed -i '' -E "s/^  version \".*\"/  version \"${VERSION}\"/" "$ROOT_DIR/Casks/gecko.rb"
sed -i '' -E "s/^  sha256 \".*\"/  sha256 \"${SHA256}\"/" "$ROOT_DIR/Casks/gecko.rb"

if [[ -n "$(git status --porcelain Resources/Info.plist Casks/gecko.rb .github/workflows/release.yml scripts/release.sh 2>/dev/null)" ]]; then
    git add Resources/Info.plist Casks/gecko.rb .github/workflows/release.yml scripts/release.sh
    git commit -m "chore(release): release ${TAG}"
    git push origin main
fi

echo "==> [3/5] Uploading ephemeral prebuilt asset (${UPLOAD_BRANCH} — auto-deleted on publish)..."
TMP_UPLOAD="$(mktemp -d /tmp/gecko_upload.XXXXXX)"
trap 'rm -rf "$TMP_UPLOAD"' EXIT
cp "$ZIP_PATH" "$TMP_UPLOAD/$ZIP_NAME"
(
    cd "$TMP_UPLOAD"
    git init -b "$UPLOAD_BRANCH" >/dev/null
    git add "$ZIP_NAME"
    git commit -m "prebuilt ${TAG}" >/dev/null
    git remote add origin "$(git -C "$ROOT_DIR" remote get-url origin)"
    git push -f origin "$UPLOAD_BRANCH"
)

echo "==> [4/5] Pushing tag ${TAG} to trigger instant GitHub Release..."
git push origin ":refs/tags/${TAG}" 2>/dev/null || true
git tag -f "$TAG"
git push origin "$TAG"

echo "==> [5/5] Syncing Homebrew Tap (zoulux/homebrew-gecko)..."
chmod +x "$ROOT_DIR/scripts/publish-homebrew-tap.sh"
"$ROOT_DIR/scripts/publish-homebrew-tap.sh"

echo "✅ Release ${TAG} triggered and Homebrew Tap updated (SHA256: ${SHA256})"
