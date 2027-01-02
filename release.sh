#!/bin/bash
# Makes a GitHub release: the universal app and its update feed.
#   ./release.sh             builds and prepares everything in dist/, publishes nothing
#   ./release.sh --publish   publishes what is in dist/: this reaches everyone who has the app
# Installed copies read appcast.xml from the *latest* release, so every release must carry it.
# The notes are the entries of WHATSNEW.md newer than the last release on GitHub: versions in between may only have gone to TestFlight.
set -euo pipefail
cd "$(dirname "$0")"
REPO=Frankynov/BirdCamera
RELEASES="https://github.com/$REPO/releases"
VERSION=$(sed -nE 's/^APP_VERSION="([0-9.]+)"/\1/p' build.sh)
APP="build/release/Bird Camera.app"
ZIP="Bird-Camera-$VERSION-universal.zip"

if [ "${1:-}" = --publish ]; then
  [ -f "dist/$ZIP" ] && [ -f dist/appcast.xml ] || { echo "✗ version $VERSION isn't prepared: run ./release.sh first"; exit 1; }
  [ -z "$(git status --porcelain)" ] || { echo "✗ commit your changes first, so the release matches the code"; exit 1; }
  [ "$(cat dist/commit)" = "$(git rev-parse HEAD)" ] || { echo "✗ the code changed since dist/ was prepared: run ./release.sh again"; exit 1; }
  git push origin HEAD
  gh release create "v$VERSION" "dist/$ZIP" dist/appcast.xml -R "$REPO" --target "$(git rev-parse HEAD)" \
    --title "Bird Camera $VERSION" --notes-file dist/notes.md
  exit
fi

[ -z "$(git status --porcelain)" ] || { echo "✗ commit your changes first, so the release matches the code"; exit 1; }
rm -rf dist; mkdir -p dist
LAST=$(gh release view -R "$REPO" --json tagName --jq .tagName)
python3 - "$VERSION" "${LAST#v}" <<'PY'
import html, re, sys
number = lambda v: tuple(map(int, v.split(".")))
entries = [e.split("\n", 1) for e in re.split(r"^## (?=\d)", open("WHATSNEW.md").read(), flags=re.M)[1:]]
if not entries[0][0].strip().endswith("· " + sys.argv[1]): sys.exit(f"✗ the newest entry of WHATSNEW.md isn't {sys.argv[1]}")
lines = []
for title, body in entries:
    version = title.split("·")[-1].strip()
    if number(version) <= number(sys.argv[2]): break
    parts = re.split(r"^### (.+)\n", body, flags=re.M)
    lines += [l[2:] for text in [parts[0]] + [t for n, t in zip(parts[1::2], parts[2::2]) if n.strip() == "Mac"] for l in text.splitlines() if l.startswith("- ")]
if not lines: sys.exit("✗ nothing for the Mac in WHATSNEW.md since the last release")
open("dist/notes.html", "w").write("<ul>" + "".join(f"<li>{html.escape(l)}</li>" for l in lines) + "</ul>")
open("dist/notes.md", "w").write("\n".join("- " + l for l in lines) + f"""

## Install

Download **Bird-Camera-{sys.argv[1]}-universal.zip**, unzip, and drag *Bird Camera* to Applications. From version 0.5.0, the app updates itself.

Universal build (Apple and Intel chips), macOS 14 or later. You need a camera running My Naturewatch Camera Server 1.7.
""")
PY
UPDATE_FEED_URL="$RELEASES/latest/download/appcast.xml" ./build.sh universal
../DeveloperID/notarize.sh "$APP"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
../Updates/updatekit.sh release "$APP" --out "$work" --base-url "$RELEASES/download/v$VERSION" --notes dist/notes.html
# The signature covers the bytes, not the name.
mv "$work/BirdCamera-$VERSION.zip" "dist/$ZIP"
sed "s|/BirdCamera-$VERSION\.zip\"|/$ZIP\"|" "$work/appcast.xml" > dist/appcast.xml
grep -q "/v$VERSION/$ZIP\"" dist/appcast.xml || { echo "✗ the feed doesn't point to $ZIP"; exit 1; }
# The list of updates is signed too, last, since any later edit breaks it: installed copies refuse a list that isn't.
SIGN_UPDATE=.build/artifacts/sparkle/Sparkle/bin/sign_update
[ -x "$SIGN_UPDATE" ] || SIGN_UPDATE=.build/universal-arm64/artifacts/sparkle/Sparkle/bin/sign_update
key() { security find-generic-password -s updatekit-ed25519 -a sparkle -w; }
key | "$SIGN_UPDATE" --ed-key-file - dist/appcast.xml
key | "$SIGN_UPDATE" --verify --ed-key-file - dist/appcast.xml || { echo "✗ the signature of the update list doesn't match"; exit 1; }
git rev-parse HEAD > dist/commit
echo "▸ Ready in dist/. Publish with ./release.sh --publish"
