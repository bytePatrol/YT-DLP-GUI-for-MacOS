#!/bin/bash
#
# release-macos.sh - Authorized Developer ID release of YouTube 4K Downloader.
#
# Produces a Developer ID signed, notarized and stapled .app inside a signed,
# notarized and stapled DMG, plus release evidence, under
# release/v<version>/<UTC timestamp>/ (git-ignored).
#
# Usage:
#   scripts/release-macos.sh [--skip-build] [--e2e]
#
#   --skip-build  Sign the existing dist/*.app instead of rebuilding.
#   --e2e         Include the network end-to-end yt-dlp download smoke test.
#
# Environment (defaults are the owner's verified configuration):
#   CODESIGN_IDENTITY        Developer ID Application: Ryan Lenahan (M3NJQ46ZD5)
#   APPLE_TEAM_ID            M3NJQ46ZD5
#   NOTARY_KEYCHAIN_PROFILE  APPLE_NOTARY   (xcrun notarytool store-credentials)
#   BUILD_PYTHON             $(uv python find --managed-python 3.13)
#                            Relocatable python-build-standalone CPython with
#                            Tcl/Tk (macOS 11 deployment target). Homebrew
#                            bottles target the build Mac's own macOS version,
#                            which would raise the app's minimum macOS.
#                            Install once with: uv python install 3.13
#   DMG_DATE                 YYYY-MM-DD in the DMG name (default: today, local);
#                            DMG is named <App_Name>_v<version>_<DMG_DATE>.dmg
#   ALLOW_DIRTY=1            Permit building from a dirty tree (recorded as DIRTY).
#
# Running this script uploads the app and DMG to Apple's notary service. Only
# run it for an authorized release. It never publishes anything; uploading the
# DMG to GitHub is a separate, manual step.
#
set -euo pipefail

: "${CODESIGN_IDENTITY:=Developer ID Application: Ryan Lenahan (M3NJQ46ZD5)}"
: "${APPLE_TEAM_ID:=M3NJQ46ZD5}"
: "${NOTARY_KEYCHAIN_PROFILE:=APPLE_NOTARY}"
export APPLE_TEAM_ID
# Shipped Info.plist gates enforced by verify-release.sh (version set below).
: "${EXPECTED_MIN_MACOS:=12.0}"
export EXPECTED_MIN_MACOS

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

SKIP_BUILD=0; E2E_FLAG=()
for a in "$@"; do
    case "$a" in
        --skip-build) SKIP_BUILD=1 ;;
        --e2e) E2E_FLAG=(--e2e) ;;
        # Print the whole leading comment block (after the shebang) so the
        # help never falls out of sync with the header as it grows.
        -h|--help) awk 'NR == 1 { next } /^#/ { print; next } { exit }' "$0"; exit 0 ;;
        *) echo "unknown option: $a" >&2; exit 2 ;;
    esac
done

# Project metadata comes from build_app.sh (sourcing it does not run a build).
# shellcheck source=/dev/null
eval "$(bash -c 'source ./build_app.sh >/dev/null 2>&1; printf "MAIN_SCRIPT=%q\nAPP_NAME=%q\nBUNDLE_ID=%q\n" "$MAIN_SCRIPT" "$APP_NAME" "$BUNDLE_ID"')"
VERSION=$(grep -E "^APP_VERSION\s*=" "$MAIN_SCRIPT" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
[[ -n "$VERSION" ]] || { echo "error: could not read APP_VERSION from $MAIN_SCRIPT" >&2; exit 1; }
export EXPECTED_VERSION="$VERSION"
# Final DMG name, dated (DMG_DATE=YYYY-MM-DD pins the date; default: today, local time).
DMG_NAME="$(bash -c 'source ./build_app.sh >/dev/null 2>&1; dmg_filename "$1"' _ "$VERSION")" \
    || { echo "error: invalid DMG_DATE '${DMG_DATE:-}' (expected YYYY-MM-DD)" >&2; exit 1; }
[[ "$DMG_NAME" == *.dmg ]] || { echo "error: could not compute DMG name" >&2; exit 1; }
export DMG_DATE="${DMG_NAME%.dmg}"; DMG_DATE="${DMG_DATE##*_}"
ENTITLEMENTS="$ROOT/scripts/entitlements/app.entitlements"   # optional; none needed today

mkdir -p "$ROOT/release"
LOCK="$ROOT/release/.lock-v$VERSION"
mkdir "$LOCK" 2>/dev/null || { echo "error: another release of v$VERSION appears to be running ($LOCK)" >&2; exit 1; }
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
OUT="$ROOT/release/v$VERSION/$STAMP"
mkdir -p "$OUT"
exec > >(tee -a "$OUT/release.log") 2>&1

step() { echo ""; echo "######## $*  ($(date '+%Y-%m-%d %H:%M:%S %Z'))"; }
die() { echo "RELEASE BLOCKED: $*" >&2; echo "BLOCKED: $*" > "$OUT/VERDICT.txt"; exit 1; }
json_field() { /usr/bin/python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2],""))' "$1" "$2"; }

# ---------------------------------------------------------------- preflight
step "Preflight"
{
    echo "release_started_utc=$STAMP"
    echo "project=$APP_NAME version=$VERSION bundle_id=$BUNDLE_ID main_script=$MAIN_SCRIPT"
    echo "dmg_name=$DMG_NAME"
    echo "host=$(scutil --get ComputerName 2>/dev/null || hostname) arch=$(uname -m)"
    sw_vers
    echo "xcode_select=$(xcode-select -p)"
    xcodebuild -version
    echo "git_head=$(git rev-parse HEAD)"
    echo "git_branch=$(git rev-parse --abbrev-ref HEAD)"
    if [[ -n "$(git status --porcelain)" ]]; then echo "git_status=DIRTY"; git status --porcelain; else echo "git_status=clean"; fi
    df -h "$ROOT" | tail -1
} | tee "$OUT/preflight.txt"

if [[ -n "$(git status --porcelain)" && "${ALLOW_DIRTY:-0}" != "1" ]]; then
    die "working tree is dirty; commit first or set ALLOW_DIRTY=1 (will be recorded as DIRTY)"
fi

IDENT_LINE=$(security find-identity -v -p codesigning | grep -F "\"$CODESIGN_IDENTITY\"" | head -1 || true)
[[ -n "$IDENT_LINE" ]] || die "signing identity not found/valid: $CODESIGN_IDENTITY"
[[ "$CODESIGN_IDENTITY" == *"($APPLE_TEAM_ID)" ]] || die "identity is not for team $APPLE_TEAM_ID"
echo "signing_identity=$CODESIGN_IDENTITY sha1=$(awk '{print $2}' <<<"$IDENT_LINE")" | tee -a "$OUT/preflight.txt"
xcrun notarytool history --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" --output-format json > /dev/null \
    || die "notarytool cannot use keychain profile $NOTARY_KEYCHAIN_PROFILE"
echo "notary_profile=$NOTARY_KEYCHAIN_PROFILE ok" | tee -a "$OUT/preflight.txt"

# ---------------------------------------------------------------- build
if [[ $SKIP_BUILD -eq 0 ]]; then
    step "Build (py2app, unsigned)"
    : "${BUILD_PYTHON:=$(uv python find --managed-python 3.13 2>/dev/null || true)}"
    [[ -n "$BUILD_PYTHON" && -x "$BUILD_PYTHON" ]] || die "BUILD_PYTHON not found (install with: uv python install 3.13)"
    BUILD_PYTHON="$(cd "$(dirname "$BUILD_PYTHON")" && pwd -P)/$(basename "$BUILD_PYTHON")"
    BUILD_VENV="$ROOT/release/.build-venv"
    rm -rf "$BUILD_VENV"   # fresh dependency resolution for every release
    {
        echo "build_python=$BUILD_PYTHON"
        "$BUILD_PYTHON" -c 'import sys, sysconfig, tkinter; print("build_python_version=" + sys.version.replace(chr(10), " ")); print("build_python_macosx_deployment_target=" + str(sysconfig.get_config_var("MACOSX_DEPLOYMENT_TARGET"))); print("build_tcl_tk=" + tkinter.Tcl().eval("info patchlevel"))'
    } | tee -a "$OUT/preflight.txt"
    RELEASE_SIGNING=1 VENV_DIR="$BUILD_VENV" BUILD_PYTHON="$BUILD_PYTHON" \
        bash -c 'source ./build_app.sh && build_app "$MAIN_SCRIPT"' </dev/null > "$OUT/build.log" 2>&1 \
        || { tail -40 "$OUT/build.log"; die "build failed (see build.log)"; }
    "$BUILD_VENV/bin/python" -m pip freeze > "$OUT/build-pip-freeze.txt"
    grep -E '^(py2app|yt-dlp|yt_dlp|customtkinter|pillow|Pillow)==' "$OUT/build-pip-freeze.txt" || true
    tail -3 "$OUT/build.log"
else
    step "Build skipped (--skip-build): using existing dist/"
    echo "WARNING: dist/ was not rebuilt by this run" | tee -a "$OUT/preflight.txt"
fi
SRC_APP="$ROOT/dist/$APP_NAME.app"
[[ -d "$SRC_APP" ]] || die "built app not found: $SRC_APP"

# ---------------------------------------------------------------- stage + sign
step "Stage and sign (inside-out, Hardened Runtime, secure timestamp)"
STAGE="$OUT/stage"; mkdir -p "$STAGE"
APP="$STAGE/$APP_NAME.app"
ditto "$SRC_APP" "$APP"
ENT_ARG=(); [[ -f "$ENTITLEMENTS" ]] && ENT_ARG=("$ENTITLEMENTS")
"$ROOT/scripts/sign-macos.sh" "$APP" "$CODESIGN_IDENTITY" "${ENT_ARG[@]+"${ENT_ARG[@]}"}" > "$OUT/sign.log" 2>&1 \
    || { tail -30 "$OUT/sign.log"; die "signing failed (see sign.log)"; }
grep -E "keep vendor|Signed [0-9]+|valid on disk|satisfies" "$OUT/sign.log" || true

step "Verify signed app + smoke tests (pre-notarization)"
if ! "$ROOT/scripts/verify-release.sh" app "$APP" "${E2E_FLAG[@]+"${E2E_FLAG[@]}"}" 2>&1 | tee "$OUT/verify-app-signed.txt"; then
    die "signed app verification failed (see verify-app-signed.txt)"
fi

# ---------------------------------------------------------------- notarize helper
notarize() {   # <artifact> <label>
    local art="$1" label="$2"
    local res="$OUT/notary-$label-submit.json"
    echo "Submitting $(basename "$art") to Apple notary service..."
    # Never auto-retry an upload; keep the response even on failure.
    if ! xcrun notarytool submit "$art" --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" \
            --wait --timeout 2h --output-format json > "$res" 2> "$OUT/notary-$label-submit.stderr"; then
        cat "$OUT/notary-$label-submit.stderr" >&2 || true
        cat "$res" >&2 || true
        local sid; sid=$(json_field "$res" id 2>/dev/null || true)
        die "notarytool submit for $label did not complete cleanly (submission id: ${sid:-unknown}); query it with 'xcrun notarytool info <id>' before any new upload"
    fi
    local id status
    id=$(json_field "$res" id); status=$(json_field "$res" status)
    echo "$label: submission_id=$id status=$status" | tee -a "$OUT/notary-submissions.txt"
    local i
    for i in 1 2 3; do
        xcrun notarytool log "$id" --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" "$OUT/notary-$label-log.json" >/dev/null 2>&1 && break
        sleep $((i * 10))
    done
    [[ -f "$OUT/notary-$label-log.json" ]] || die "could not retrieve notary log for $id"
    [[ "$status" == "Accepted" ]] || die "notarization of $label: $status (see notary-$label-log.json)"
    local issues
    issues=$(/usr/bin/python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); i=d.get("issues") or []; print(len(i)); [print(" ", x.get("severity"), x.get("path"), x.get("message")) for x in i]' "$OUT/notary-$label-log.json")
    echo "$label notary log issues: $issues"
    [[ "$(head -1 <<<"$issues")" == "0" ]] || die "notary log for $label reports issues; resolve or obtain owner acceptance"
}

staple() {     # <artifact>
    local i
    for i in 1 2 3; do
        xcrun stapler staple "$1" && xcrun stapler validate "$1" && return 0
        echo "stapling attempt $i failed; retrying" >&2; sleep $((i * 15))
    done
    die "stapling failed for $1"
}

# ---------------------------------------------------------------- notarize app
step "Notarize + staple app"
ditto -c -k --keepParent "$APP" "$OUT/app-submission.zip"
notarize "$OUT/app-submission.zip" app
rm -f "$OUT/app-submission.zip"   # submission container only; not distributed
staple "$APP"
if ! "$ROOT/scripts/verify-release.sh" app "$APP" --notarized --no-launch 2>&1 | tee "$OUT/verify-app-notarized.txt"; then
    die "notarized app verification failed"
fi

# ---------------------------------------------------------------- DMG
step "Build DMG (existing layout/background) from stapled app"
( RELEASE_SIGNING=1 bash -c 'source ./build_app.sh && create_dmg "$1" "$2"' _ "$APP" "$VERSION" ) </dev/null > "$OUT/dmg.log" 2>&1 \
    || { tail -30 "$OUT/dmg.log"; die "DMG creation failed (see dmg.log)"; }
[[ -f "$ROOT/$DMG_NAME" ]] || die "DMG not produced: $DMG_NAME"
DMG="$OUT/$DMG_NAME"
mv "$ROOT/$DMG_NAME" "$DMG"
# The local custom file icon (resource fork/Finder info) never survives a web
# download and is not part of the image; drop it so the signed, hashed file is
# byte-for-byte what users download.
xattr -c "$DMG"
hdiutil verify "$DMG" | tail -1

step "Sign DMG"
codesign --force --sign "$CODESIGN_IDENTITY" --timestamp "$DMG"
codesign --verify --strict --verbose=2 "$DMG"

step "Notarize + staple DMG"
notarize "$DMG" dmg
staple "$DMG"

# ---------------------------------------------------------------- final gates
step "Final verification of delivered DMG"
if ! "$ROOT/scripts/verify-release.sh" dmg "$DMG" "${E2E_FLAG[@]+"${E2E_FLAG[@]}"}" 2>&1 | tee "$OUT/verify-dmg.txt"; then
    die "final DMG verification failed (see verify-dmg.txt)"
fi

step "Hash"
( cd "$OUT" && shasum -a 256 "$DMG_NAME" | tee SHA256SUMS.txt )
SHA=$(awk '{print $1}' "$OUT/SHA256SUMS.txt")
{
    echo "PASS"
    echo "artifact=$DMG"
    echo "size_bytes=$(stat -f %z "$DMG")"
    echo "sha256=$SHA"
    cat "$OUT/notary-submissions.txt"
} > "$OUT/VERDICT.txt"

step "Release PASS"
cat "$OUT/VERDICT.txt"
echo "Evidence: $OUT"
echo "Not published. Upload is a separate, explicitly authorized step."
