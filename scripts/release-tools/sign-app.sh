#!/bin/bash
# Signs a built «AI Hub Bar.app» with the Developer ID certificate (docs/RELEASE.md):
#   scripts/release-tools/sign-app.sh <path to .app>
# Used by scripts/release.sh and by scripts/build-and-install.sh, so a local build carries the same signature as a
# release and macOS keeps its permissions (Accessibility for «Раскладка», Automation) from build to build.
# Keys: $CLAUDEPULT_RELEASE_DIR (default ~/Library/Application Support/ClaudePult-release). The certificate goes into a
# temporary keychain, deleted at the end. Apple's intermediate certificate has to be in the login keychain, or codesign
# can't build the chain (docs/RELEASE.md, one-time setup). SIGN_TIMESTAMP=1 asks Apple for a secure timestamp, which
# notarization needs; a local build goes without, so it works offline.
set -euo pipefail

APP="${1:?usage: sign-app.sh <path to .app>}"
KEYS="${CLAUDEPULT_RELEASE_DIR:-$HOME/Library/Application Support/ClaudePult-release}"
IDENTITY="Developer ID Application: Oleh Demishev (365835Q3S6)"
ENTITLEMENTS="$(cd "$(dirname "$0")" && pwd)/app.entitlements"
TIMESTAMP=()
[[ "${SIGN_TIMESTAMP:-}" == "1" ]] && TIMESTAMP=(--timestamp)
for file in developer-id.p12 developer-id.pass; do
  [[ -f "$KEYS/$file" ]] || { echo "Missing $KEYS/$file — see docs/RELEASE.md (one-time setup)." >&2; exit 1; }
done

KC="$(mktemp -d)/release.keychain-db"
KCPASS="$(openssl rand -hex 16)"
cleanup() { security delete-keychain "$KC" 2>/dev/null || true; }
trap cleanup EXIT
security create-keychain -p "$KCPASS" "$KC"
security set-keychain-settings -lut 900 "$KC"
security unlock-keychain -p "$KCPASS" "$KC"
security import "$KEYS/developer-id.p12" -k "$KC" -P "$(cat "$KEYS/developer-id.pass")" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KCPASS" "$KC" >/dev/null 2>&1
# A disk image is signed as it is.
if [[ "$APP" == *.dmg ]]; then
  codesign --force --keychain "$KC" -s "$IDENTITY" ${TIMESTAMP[@]+"${TIMESTAMP[@]}"} "$APP"
  codesign --verify "$APP"
  exit 0
fi

# Hardened runtime everywhere: notarization requires it. Each part keeps its entitlements (the widget's sandbox) minus
# the debugger's get-task-allow, which a release shouldn't carry.
sign() {
  local target="$1" entitlements
  entitlements="$(mktemp)"
  codesign -d --entitlements - --xml "$target" >"$entitlements" 2>/dev/null || true
  if [[ -s "$entitlements" ]]; then
    /usr/libexec/PlistBuddy -c "Delete :com.apple.security.get-task-allow" "$entitlements" >/dev/null 2>&1 || true
    codesign --force --keychain "$KC" -s "$IDENTITY" --options runtime ${TIMESTAMP[@]+"${TIMESTAMP[@]}"} --entitlements "$entitlements" "$target"
  else
    codesign --force --keychain "$KC" -s "$IDENTITY" --options runtime ${TIMESTAMP[@]+"${TIMESTAMP[@]}"} "$target"
  fi
  rm -f "$entitlements"
}
# Inside out: Sparkle's helpers, the framework, the widget, then the app.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
sign "$SPARKLE/XPCServices/Installer.xpc"
sign "$SPARKLE/XPCServices/Downloader.xpc"
sign "$SPARKLE/Autoupdate"
sign "$SPARKLE/Updater.app"
sign "$APP/Contents/Frameworks/Sparkle.framework"
for extension in "$APP"/Contents/PlugIns/*.appex; do sign "$extension"; done
# «Sign in with Apple» (Settings → «Аккаунт») is a restricted entitlement: macOS starts an app that claims it only when
# a provisioning profile inside the app allows it. With developer-id.provisionprofile among the keys (docs/RELEASE.md)
# the app gets the profile and the entitlement; without the file it is signed as before and the Apple button says it
# works in the installed version only. A profile that does not fit would make an app macOS refuses to start, so it is
# checked before signing and the signed app is started once after.
PROFILE="$KEYS/developer-id.provisionprofile"
TEAM="365835Q3S6"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
APP_ENTITLEMENTS="$ENTITLEMENTS"
WITH_PROFILE=0
rm -f "$APP/Contents/embedded.provisionprofile"
if [[ -f "$PROFILE" ]]; then
  DECODED="$(mktemp)"
  security cms -D -i "$PROFILE" >"$DECODED" 2>/dev/null || { echo "Unreadable provisioning profile: $PROFILE" >&2; exit 1; }
  CERT_SHA1="$(security find-certificate -c "$IDENTITY" -Z "$KC" | awk '/^SHA-1 hash:/ { print $NF }')"
  # Prints «fits», «other» (a profile of another app id: a Debug build is signed without it) or the reason it can't be used.
  VERDICT="$(python3 - "$DECODED" "$TEAM.$BUNDLE_ID" "$CERT_SHA1" <<'PY'
import datetime, hashlib, plistlib, sys
profile = plistlib.load(open(sys.argv[1], "rb"))
rights = profile.get("Entitlements", {})
if rights.get("com.apple.application-identifier") != sys.argv[2]:
    print("other")
elif "Default" not in rights.get("com.apple.developer.applesignin", []):
    print("the profile has no Sign in with Apple")
elif not profile.get("ProvisionsAllDevices"):
    print("not a Developer ID profile")
elif profile["ExpirationDate"] < datetime.datetime.now() + datetime.timedelta(days=30):
    print("the profile expires within a month")
elif sys.argv[3].upper() not in [hashlib.sha1(c).hexdigest().upper() for c in profile.get("DeveloperCertificates", [])]:
    print("the profile is for another certificate")
else:
    print("fits")
PY
)"
  rm -f "$DECODED"
  case "$VERDICT" in
    fits)
      WITH_PROFILE=1
      cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
      APP_ENTITLEMENTS="$(mktemp)"
      cp "$ENTITLEMENTS" "$APP_ENTITLEMENTS"
      /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $TEAM.$BUNDLE_ID" \
        -c "Add :com.apple.developer.team-identifier string $TEAM" \
        -c "Add :com.apple.developer.applesignin array" \
        -c "Add :com.apple.developer.applesignin:0 string Default" "$APP_ENTITLEMENTS" >/dev/null ;;
    other) echo "    $PROFILE is not for $BUNDLE_ID: signed without Sign in with Apple" ;;
    *) echo "Provisioning profile $PROFILE: $VERDICT (docs/RELEASE.md)." >&2; exit 1 ;;
  esac
fi
# The app drives Terminal with Apple Events, which the hardened runtime blocks without this entitlement.
codesign --force --keychain "$KC" -s "$IDENTITY" --options runtime ${TIMESTAMP[@]+"${TIMESTAMP[@]}"} --entitlements "$APP_ENTITLEMENTS" "$APP"
codesign --verify --deep --strict "$APP"
if [[ "$WITH_PROFILE" == "1" ]]; then
  # macOS kills at once an app whose profile does not cover its signature: `--help` prints and exits without starting it.
  EXECUTABLE="$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
  "$EXECUTABLE" --help >/dev/null 2>&1 \
    || { echo "macOS refuses to start the app signed with $PROFILE. Nothing to ship: remove the profile or fix it (docs/RELEASE.md)." >&2; exit 1; }
  echo "    Sign in with Apple: on (provisioning profile embedded)"
fi
codesign -dvv "$APP" 2>&1 | grep '^Authority=' | head -1 | sed 's/^/    /'
