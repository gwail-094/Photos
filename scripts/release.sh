#!/bin/bash
# Builds an unsigned IPA, publishes it as a GitHub release and points apps.json at it.
# Usage: scripts/release.sh 0.2 "What changed"
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$1"
NOTES="$2"
BUILD=$(git rev-list --count HEAD)
WORK=$(mktemp -d)

xcodebuild -project ImmichPhotos.xcodeproj -scheme ImmichPhotos -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$WORK/dd" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" \
  CODE_SIGNING_ALLOWED=NO DEBUG_INFORMATION_FORMAT=dwarf-with-dsym build > "$WORK/build.log" \
  || { grep -E "error:" "$WORK/build.log"; exit 1; }

mkdir "$WORK/Payload"
cp -R "$WORK/dd/Build/Products/Release-iphoneos/ImmichPhotos.app" "$WORK/Payload/"
# Drop symbols, which would carry folder names from this Mac.
strip -x -S "$WORK/Payload/ImmichPhotos.app/ImmichPhotos"
(cd "$WORK" && zip -qry ImmichPhotos.ipa Payload)

gh release create "v$VERSION" "$WORK/ImmichPhotos.ipa" --title "v$VERSION" --notes "$NOTES" --target main

python3 -I - "$VERSION" "$BUILD" "$NOTES" "$(stat -f %z "$WORK/ImmichPhotos.ipa")" <<'PY'
import datetime, json, sys
version, build, notes, size = sys.argv[1:]
repo = "gwail-094/Photos"
url = f"https://github.com/{repo}/releases/download/v{version}/ImmichPhotos.ipa"
date = datetime.date.today().isoformat()
with open("apps.json") as f:
    source = json.load(f)
app = source["apps"][0]
entry = {"version": version, "buildVersion": build, "date": date, "localizedDescription": notes,
         "downloadURL": url, "size": int(size), "minOSVersion": "27.0"}
app["versions"] = [entry] + [v for v in app.get("versions", []) if v["version"] != version]
# Older sideloading apps read these instead of the list.
app.update(version=version, versionDate=date, versionDescription=notes, downloadURL=url, size=int(size))
with open("apps.json", "w") as f:
    json.dump(source, f, indent=2)
    f.write("\n")
PY
git add apps.json
git commit -qm "Release $VERSION" -m "Co-Authored-By: Claude Sonnet 5.6 <noreply@anthropic.com>"
git push -q origin main
echo "Released $VERSION"
