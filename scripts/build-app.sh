#!/bin/zsh
# Builds an app (release) and installs it to ~/Applications.
#
#   scripts/build-app.sh            build + install Monarch.app
#   scripts/build-app.sh --run      build + install + (re)launch
#   scripts/build-app.sh --release  universal (arm64 + x86_64) build, zipped to dist/, not installed
#   --app shot | displays           Monarch Shot.app / Monarch Displays.app instead (default: monarch)
#   --all                           all three apps, one after the other (with --run or --release)
#
# Monarch and Monarch Shot carry Monarch OCR.app in Contents/Helpers: the text reader they share
# (one compiled copy of macOS's text model per user instead of one per app).
#
# Signing: macOS ties the Accessibility grant to the app's code signature. An ad-hoc
# signature changes on every build, which would make you re-grant Accessibility each
# time. So this script creates a local self-signed "Monarch Local Signing" certificate
# once, in its own keychain (no system password prompt), and signs every build with it.
# Keep a copy of that keychain: a new certificate means granting Accessibility again (and
# for anyone who installed a release, a different app identity). If the keychain is missing
# and MONARCH_SIGNING_BACKUP (a folder with signing.keychain-db and signing-keychain.password)
# exists, it's restored from there instead of a new certificate being made.
#
# Release signing and notarization (optional, for --release). With an Apple Developer account:
#   MONARCH_DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)"   signs with it instead
#   MONARCH_NOTARY_PROFILE=monarch-notary                                 notarizes and staples
# Create the notary profile once with:
#   xcrun notarytool store-credentials monarch-notary --apple-id you@example.com --team-id TEAMID
set -euo pipefail

ROOT=${0:A:h:h}
RELEASE=0 RUN=0 APP=monarch ALL=0
while (( $# )); do
  case "$1" in
    --release) RELEASE=1 ;;
    --run) RUN=1 ;;
    --app) APP="${2:?--app needs monarch, shot or displays}"; shift ;;
    --all) ALL=1 ;;
    *) echo "unknown option: $1"; exit 2 ;;
  esac
  shift
done
if (( ALL )); then
  flags=(); (( RELEASE )) && flags+=(--release); (( RUN )) && flags+=(--run)
  for a in monarch shot displays; do "$0" --app "$a" "${flags[@]}"; done
  exit 0
fi

# PRODUCT: the SwiftPM executable (and the bundle's executable). APP_NAME: the .app's name.
case "$APP" in
  monarch)  PRODUCT=Monarch         APP_NAME="Monarch"          BUNDLE_ID=dev.monarch.Monarch ;;
  shot)     PRODUCT=MonarchShot     APP_NAME="Monarch Shot"     BUNDLE_ID=dev.monarch.Shot ;;
  displays) PRODUCT=MonarchDisplays APP_NAME="Monarch Displays" BUNDLE_ID=dev.monarch.Displays ;;
  *) echo "unknown app: $APP (monarch, shot or displays)"; exit 2 ;;
esac
VERSION=0.1.4
DEST="$HOME/Applications/$APP_NAME.app"
# Monarch's folder holds the signing keychain all three apps are signed with.
SUPPORT="$HOME/Library/Application Support/Monarch"
KEYCHAIN="$SUPPORT/signing.keychain-db"
KEYPASS_FILE="$SUPPORT/signing.pass"
IDENTITY="Monarch Local Signing"
SIGNING_BACKUP="${MONARCH_SIGNING_BACKUP:-$HOME/Documents/Work/secrets/monarch/macos-codesign}"

cd "$ROOT"
# A failed build must stop here: otherwise the previous binary would be signed and installed
# as if it were new.
build() {   # build <product> [triple]: builds it, prints nothing on success but warnings
  local args=(-c release --product "$1")
  [[ -n "${2:-}" ]] && args+=(--triple "$2")
  echo "→ swift build ${args[*]}"
  local log; log="$(mktemp -t monarch-build)"
  if ! swift build "${args[@]}" > "$log" 2>&1; then
    grep -vE '^\[[0-9]+/[0-9]+\]' "$log" | tail -40
    echo "build failed: nothing installed"
    rm -f "$log"
    exit 1
  fi
  grep -E 'warning:|error:' "$log" | sort -u | head -20 || true
  rm -f "$log"
}
binary() {   # binary <product>: builds it (universal with --release) and sets BUILT to its path
  local product=$1
  if (( RELEASE )); then
    # Two single-architecture builds joined with lipo: a multi-arch `swift build` needs Xcode.
    BUILT="$(mktemp -d)/$product"
    for triple in arm64-apple-macosx15.0 x86_64-apple-macosx15.0; do build "$product" "$triple"; done
    lipo -create -output "$BUILT" \
      "$(swift build -c release --triple arm64-apple-macosx15.0 --show-bin-path)/$product" \
      "$(swift build -c release --triple x86_64-apple-macosx15.0 --show-bin-path)/$product"
    echo "→ universal binary ($product): $(lipo -archs "$BUILT")"
  else
    build "$product"
    BUILT="$(swift build -c release --show-bin-path)/$product"
  fi
  [[ -x "$BUILT" ]] || { echo "build failed: no binary"; exit 1; }
}
binary "$PRODUCT"; BIN=$BUILT
# The shared text reader, for the apps that read text.
OCR_ID=dev.monarch.OCR
HAS_OCR=0; [[ "$APP" != displays ]] && HAS_OCR=1
if (( HAS_OCR )); then binary MonarchOCR; OCR_BIN=$BUILT; fi

# --- signing identity (one time) -------------------------------------------------
ensure_identity() {
  mkdir -p "$SUPPORT"
  chmod 700 "$SUPPORT"                   # it holds the signing keychain password
  if [[ ! -f "$KEYCHAIN" && -f "$SIGNING_BACKUP/signing.keychain-db" && -f "$SIGNING_BACKUP/signing-keychain.password" ]]; then
    echo "→ restoring \"$IDENTITY\" from $SIGNING_BACKUP"
    (umask 077; cp "$SIGNING_BACKUP/signing.keychain-db" "$KEYCHAIN"; cp "$SIGNING_BACKUP/signing-keychain.password" "$KEYPASS_FILE")
  fi
  if [[ ! -f "$KEYPASS_FILE" ]]; then
    (umask 077; openssl rand -hex 24 > "$KEYPASS_FILE")
  fi
  local pass; pass=$(<"$KEYPASS_FILE")
  if [[ ! -f "$KEYCHAIN" ]]; then
    security create-keychain -p "$pass" "$KEYCHAIN"
    security set-keychain-settings "$KEYCHAIN"            # no auto-lock
  fi
  security unlock-keychain -p "$pass" "$KEYCHAIN"
  if ! security find-certificate -c "$IDENTITY" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "→ creating local signing certificate \"$IDENTITY\""
    local tmp; tmp=$(mktemp -d)
    cat > "$tmp/cfg" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cfg" \
      -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
    # macOS's importer only reads the legacy PKCS#12 ciphers (OpenSSL 3 defaults to AES).
    openssl pkcs12 -export -legacy -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$IDENTITY" \
      -passout pass:monarch -out "$tmp/id.p12" 2>/dev/null \
      || openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$IDENTITY" \
           -passout pass:monarch -out "$tmp/id.p12"
    security import "$tmp/id.p12" -k "$KEYCHAIN" -P monarch -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$KEYCHAIN" >/dev/null
    rm -rf "$tmp"
  fi
}

# --- bundle ----------------------------------------------------------------------
echo "→ assembling $APP_NAME.app"
STAGE="$(mktemp -d)/$APP_NAME.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$BIN" "$STAGE/Contents/MacOS/$PRODUCT"
strip -x "$STAGE/Contents/MacOS/$PRODUCT"
# The app icon (scripts/make-icons.swift draws them).
cp "$ROOT/Resources/AppIcons/$PRODUCT.icns" "$STAGE/Contents/Resources/AppIcon.icns"
# The commit this build is from, for logs and diagnostics reports ("-dirty": uncommitted changes).
COMMIT=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)
if [[ "$COMMIT" != unknown ]] && ! git -C "$ROOT" diff --quiet HEAD -- Sources Package.swift 2>/dev/null; then COMMIT="$COMMIT-dirty"; fi
cat > "$STAGE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>$PRODUCT</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>MonarchCommit</key><string>$COMMIT</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

# Monarch OCR.app: background only (no Dock icon, no menu), its own bundle id so macOS keeps one
# compiled text model for both apps (~/Library/Caches/dev.monarch.OCR).
if (( HAS_OCR )); then
HELPER="$STAGE/Contents/Helpers/Monarch OCR.app"
mkdir -p "$HELPER/Contents/MacOS"
cp "$OCR_BIN" "$HELPER/Contents/MacOS/MonarchOCR"
strip -x "$HELPER/Contents/MacOS/MonarchOCR"
cat > "$HELPER/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$OCR_ID</string>
  <key>CFBundleName</key><string>Monarch OCR</string>
  <key>CFBundleExecutable</key><string>MonarchOCR</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>MonarchCommit</key><string>$COMMIT</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSBackgroundOnly</key><true/>
</dict>
</plist>
EOF
fi

# Signs the helper (if any), then the app: an app's signature covers the code inside it, so
# the inside is signed first. sign_app <codesign options…>
sign_app() {
  if (( HAS_OCR )); then codesign "$@" --identifier "$OCR_ID" "$HELPER"; fi
  codesign "$@" --identifier "$BUNDLE_ID" "$STAGE"
}

# Launch agent (Monarch only): starts Monarch at login and restarts it after a crash, not
# after Quit. Registered from the app's menu (Launch at Login) with SMAppService. Monarch Shot
# and Monarch Displays are plain login items (SMAppService.mainApp).
if [[ "$APP" == monarch ]]; then
mkdir -p "$STAGE/Contents/Library/LaunchAgents"
cat > "$STAGE/Contents/Library/LaunchAgents/$BUNDLE_ID.agent.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$BUNDLE_ID.agent</string>
  <key>BundleProgram</key><string>Contents/MacOS/$PRODUCT</string>
  <key>AssociatedBundleIdentifiers</key><array><string>$BUNDLE_ID</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>5</integer>
  <key>ProcessType</key><string>Interactive</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict>
</plist>
PLIST
fi

if (( RELEASE )); then
  mkdir -p "$ROOT/dist"
  ZIP="$ROOT/dist/$PRODUCT-$VERSION.zip"
  rm -f "$ZIP"
  if [[ -n "${MONARCH_DEVELOPER_ID:-}" ]]; then
    sign_app --force --options runtime --timestamp --sign "$MONARCH_DEVELOPER_ID"
    echo "→ signed with \"$MONARCH_DEVELOPER_ID\""
    if [[ -n "${MONARCH_NOTARY_PROFILE:-}" ]]; then
      echo "→ notarizing (this takes a few minutes)"
      ditto -c -k --keepParent "$STAGE" "$ZIP"
      xcrun notarytool submit "$ZIP" --keychain-profile "$MONARCH_NOTARY_PROFILE" --wait
      xcrun stapler staple "$STAGE"
      rm -f "$ZIP"
    else
      echo "  not notarized: set MONARCH_NOTARY_PROFILE to notarize"
    fi
  else
    ensure_identity || true
    HASH=$(security find-identity -p codesigning 2>/dev/null | awk -v id="\"$IDENTITY\"" '$0 ~ id {print $2; exit}')
    if [[ -n "$HASH" ]]; then
      security unlock-keychain -p "$(<"$KEYPASS_FILE")" "$KEYCHAIN"
      sign_app --force --options runtime --sign "$HASH"
      echo "→ signed with \"$IDENTITY\" (not notarized: users must right-click → Open)"
    else
      sign_app --force --sign -
      echo "→ ad-hoc signed (not notarized: users must right-click → Open)"
    fi
  fi
  ditto -c -k --keepParent "$STAGE" "$ZIP"
  rm -rf "${STAGE:h}"
  echo "→ $ZIP"
  echo "  SHA-256: $(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
  exit 0
fi

ensure_identity || true
# codesign only sees keychains in the user's search list. Adding ours is a one-time step
# you run yourself (the script never changes your keychain settings):
#   security list-keychains -d user -s ~/Library/Keychains/login.keychain-db "$KEYCHAIN"
HASH=$(security find-identity -p codesigning 2>/dev/null | awk -v id="\"$IDENTITY\"" '$0 ~ id {print $2; exit}')
if [[ -n "$HASH" ]]; then
  security unlock-keychain -p "$(<"$KEYPASS_FILE")" "$KEYCHAIN"
  sign_app --force --options runtime --sign "$HASH"
  echo "→ signed with \"$IDENTITY\" (Accessibility permission survives rebuilds)"
else
  sign_app --force --sign -
  echo "→ ad-hoc signed: macOS will ask for Accessibility again after each rebuild."
  echo "  To make the permission stick, run once:"
  echo "    security list-keychains -d user -s ~/Library/Keychains/login.keychain-db \"$KEYCHAIN\""
fi

# --- install ---------------------------------------------------------------------
# Is Launch at Login (the login agent) on? Asked of the installed copy, before replacing it.
AGENT_ON=0
if [[ "$APP" == monarch ]]; then
  if [[ -x "$DEST/Contents/MacOS/$PRODUCT" ]] && "$DEST/Contents/MacOS/$PRODUCT" --login-status 2>/dev/null | grep -q "login agent: enabled"; then
    AGENT_ON=1
  fi
  # A repair was cut off between unregister and register (a quit in that second): the opened
  # copy finishes it. Not otherwise: an agent switched off stays off.
  if [[ "$(defaults read "$BUNDLE_ID" loginRepairPending 2>/dev/null)" == "1" ]]; then
    AGENT_ON=1
  fi
fi
if (( RUN )) || [[ $AGENT_ON == 1 ]]; then
  # Monarch: SIGUSR1, a clean quit for a restart (keeps parked windows parked); launchd doesn't
  # restart it. The others: SIGTERM, a normal quit. Wait until it has really exited: a copy
  # opened while the old one runs just leaves.
  signal=TERM; [[ "$APP" == monarch ]] && signal=USR1
  if pkill -$signal -x "$PRODUCT" 2>/dev/null; then
    for _ in $(seq 1 50); do pgrep -x "$PRODUCT" >/dev/null || break; sleep 0.1; done
  fi
fi
mkdir -p "$HOME/Applications"
# Update in place (same folder): the login agent's background-item record points at this
# folder, and launchd refuses to start a bundle that was deleted and re-created.
if [[ -d "$DEST" ]]; then
  rsync -a --delete "$STAGE/" "$DEST/"
  rm -rf "${STAGE:h}"
else
  mv "$STAGE" "$DEST"
fi
echo "→ installed $DEST ($(du -sh "$DEST" | cut -f1))"
# A running text reader has the old code: stop it (between reads), the next read starts the new one.
if (( HAS_OCR )); then pkill -TERM -x MonarchOCR 2>/dev/null || true; fi
codesign -dr - "$DEST" 2>&1 | sed -n 's/^designated => /  designated requirement: /p'

if [[ $AGENT_ON == 1 ]] || (( RUN )); then
  # With Launch at Login on, the opened copy registers the login agent again (launchd pins the
  # agent to the code it was registered with and won't start a rebuilt one until then); the
  # agent's copy then starts from the new build and takes over, so crash restarts stay on.
  open "$DEST"
  echo "→ launched"
fi
