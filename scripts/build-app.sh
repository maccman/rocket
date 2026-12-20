#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export SDKROOT
config=release
if [[ $# -gt 0 && ( "$1" == debug || "$1" == release ) ]]; then config=$1; shift; fi
version=0.8.0
build=1
zip=0
dmg=0
sums=0
preview=0
while [[ $# -gt 0 ]]; do
  case $1 in
    --version) version=$2; shift;;
    --build-number) build=$2; shift;;
    --preview) preview=1;;
    --zip) zip=1;;
    --dmg) dmg=1;;
    --checksums) sums=1;;
    *) echo "Unknown option: $1" >&2; exit 2;;
  esac
  shift
done
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $build =~ ^[0-9]+$ ]] || { echo "Expected x.y.z version and integer build number" >&2; exit 2; }
identity="${SIGN_IDENTITY:--}"
if ((preview)); then
  if ((zip || dmg || sums)) || [[ "$identity" != "-" || -n "${NOTARY_PROFILE:-}${UPDATE_REPOSITORY:-}" ]]; then
    echo "--preview is for local development only. Distribution and update options are unavailable." >&2
    exit 2
  fi
  export BUNDLE_ID=app.rocket.preview
fi
if [[ -n "${NOTARY_PROFILE:-}" && "$identity" == '-' ]]; then echo "Signing identity is required for notarization" >&2; exit 2; fi
swift build --disable-keychain --force-resolved-versions -c "$config" -Xswiftc -warnings-as-errors
bin="$(swift build --disable-keychain --force-resolved-versions -c "$config" --show-bin-path)"
app=build/Rocket.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Rocket" "$app/Contents/MacOS/"
mkdir -p "$app/Contents/Frameworks"
framework="$app/Contents/Frameworks/Sparkle.framework"
ditto "$bin/Sparkle.framework" "$framework"
ditto "$bin/llama.framework" "$app/Contents/Frameworks/llama.framework"
cp Resources/{llama-LICENSE,d3-LICENSE,d3-NOTICE} "$app/Contents/Resources/"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$app/Contents/Resources/Sparkle-LICENSE"
cp -R Resources/Marks "$app/Contents/Resources/"
cp -R Resources/Onboarding "$app/Contents/Resources/"
cp Resources/Sidebar.png Resources/Contact{Dawn,Dusk}.jpg "$app/Contents/Resources/"
# Optional public desktop client for an official distributor or a fork.
if [[ -n "${ROCKET_GOOGLE_CLIENT:-}" ]]; then
  python3 - "$ROCKET_GOOGLE_CLIENT" "$app/Contents/Resources/GoogleDesktopClient.json" <<'PYCLIENT'
import json, sys
with open(sys.argv[1]) as handle:
    spec = json.load(handle)['installed']
assert spec['client_id'].endswith('.apps.googleusercontent.com') and spec['client_secret']
with open(sys.argv[2], 'w') as handle:
    json.dump({'installed': {k: spec[k] for k in ('client_id', 'client_secret')}}, handle)
PYCLIENT
fi
cp scripts/rocket-report scripts/rocket "$app/Contents/Resources/"
cp -R Resources/Skills "$app/Contents/Resources/"
cp LICENSE THIRD_PARTY.md "$app/Contents/Resources/"
./scripts/write-info-plist.sh "$version" "$build"
plist="$app/Contents/Info.plist"
xcrun actool Resources/AppIcon.icon --app-icon AppIcon --platform macosx --target-device mac \
  --minimum-deployment-target "$(plutil -extract LSMinimumSystemVersion raw "$plist")" \
  --compile "$app/Contents/Resources" --output-partial-info-plist build/AppIcon.plist \
  --output-format human-readable-text
test -s "$app/Contents/Resources/Assets.car"
test -s "$app/Contents/Resources/AppIcon.icns"
if ((preview)); then
  plutil -replace CFBundleName -string "Rocket Preview" "$plist"
  plutil -replace CFBundleDisplayName -string "Rocket Preview" "$plist"
  codesign --force --sign - "$app/Contents/Frameworks/llama.framework"
  ./scripts/sign-preview.sh
  codesign --verify --strict --deep --verbose=2 "$app"
  exit 0
fi
./scripts/package-app.sh "$version" "$zip" "$dmg" "$sums"
