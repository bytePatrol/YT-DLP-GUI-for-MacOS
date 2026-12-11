#!/bin/bash
#
# sign-macos.sh - Sign a py2app-built .app bundle from the inside out.
#
# Usage:
#   scripts/sign-macos.sh <App.app> <identity> [app-entitlements.plist]
#
#   <identity>  "-" for ad-hoc (development builds only), or a
#               "Developer ID Application: ..." identity for distribution.
#               Distribution signing adds Hardened Runtime (--options runtime)
#               and a secure timestamp (--timestamp) to every signature.
#
# Signing order (no `codesign --deep`):
#   1. Every Mach-O file in the bundle (Python extension modules, dylibs,
#      framework binaries, Contents/MacOS/python, ...), deepest path first.
#   2. Nested bundles (Python.framework/Versions/X.Y, nested .app/.bundle),
#      deepest first, so each seals its already-signed contents.
#   3. The top-level .app (seals everything; applies app entitlements only).
#
# Vendor helpers (ffmpeg, ffprobe, deno in Contents/Resources) are shipped by
# their upstream projects already signed with Developer ID + Hardened Runtime
# + secure timestamp, and are executed as separate processes (never loaded
# into our process). Their vendor signatures are kept as-is when they pass
# strict verification against Apple's Developer ID requirement. deno's
# signature carries V8 JIT entitlements; re-signing it under our identity
# would require granting those entitlements ourselves, so if its vendor
# signature is ever invalid we fail closed instead of re-signing.
#
set -euo pipefail

APP="${1:?usage: sign-macos.sh <App.app> <identity> [entitlements]}"
IDENTITY="${2:?usage: sign-macos.sh <App.app> <identity> [entitlements]}"
APP_ENTITLEMENTS="${3:-}"

[[ -d "$APP" && "$APP" == *.app ]] || { echo "error: not an .app bundle: $APP" >&2; exit 1; }
APP="$(cd "$APP" && pwd)"
[[ -z "$APP_ENTITLEMENTS" || -f "$APP_ENTITLEMENTS" ]] || { echo "error: entitlements not found: $APP_ENTITLEMENTS" >&2; exit 1; }

PLIST="$APP/Contents/Info.plist"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")

if [[ "$IDENTITY" == "-" ]]; then
    SIGN=(codesign --force --sign -)
else
    SIGN=(codesign --force --sign "$IDENTITY" --options runtime --timestamp)
fi

# Apple's designated requirement for Developer ID-signed code.
DEVELOPER_ID_REQ='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'

VENDOR_HELPERS=("Contents/Resources/ffmpeg" "Contents/Resources/ffprobe" "Contents/Resources/deno")
VENDOR_MUST_KEEP=("Contents/Resources/deno")

contains() { local x="$1"; shift; local e; for e in "$@"; do [[ "$e" == "$x" ]] && return 0; done; return 1; }

vendor_signature_ok() {
    local f="$1" info
    codesign --verify --strict -R="$DEVELOPER_ID_REQ" "$f" >/dev/null 2>&1 || return 1
    info=$(codesign -dvv "$f" 2>&1) || return 1
    grep -q '^Timestamp=' <<<"$info" || return 1
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<<"$info" || return 1
}

echo "Signing: $APP"
echo "Identity: $IDENTITY"
echo "Bundle ID: $BUNDLE_ID"
echo "App entitlements: ${APP_ENTITLEMENTS:-<none>}"

# codesign rewrites files in place: make sure they are writable (some copied
# Homebrew dylibs are read-only). Remove Finder info / resource forks etc.
# that codesign rejects as detritus. (This runs on freshly built, never
# downloaded content; it is not used to bypass Gatekeeper.)
chmod -R u+w "$APP"
xattr -cr "$APP"

# ---- 1. Manifest of Mach-O files (regular files only; symlinks are skipped)
MANIFEST=$(mktemp -t sign-manifest)
trap 'rm -f "$MANIFEST"' EXIT
find "$APP" -type f -print0 \
    | xargs -0 file -N -F $'\t' -- \
    | awk -F'\t' '$2 ~ /Mach-O/ && $1 !~ /\(for architecture / {print $1}' \
    | awk -F/ '{print NF "\t" $0}' | sort -t$'\t' -k1,1nr -k2,2 | cut -f2- > "$MANIFEST"

count=0; kept=0
while IFS= read -r f; do
    rel="${f#"$APP"/}"
    if contains "$rel" "${VENDOR_HELPERS[@]}"; then
        if vendor_signature_ok "$f"; then
            echo "  keep vendor signature: $rel ($(codesign -dvv "$f" 2>&1 | sed -n 's/^Authority=\(Developer ID Application: .*\)/\1/p'))"
            kept=$((kept + 1))
            continue
        fi
        if contains "$rel" "${VENDOR_MUST_KEEP[@]}" && [[ "$IDENTITY" != "-" ]]; then
            echo "error: $rel has no valid vendor Developer ID signature; refusing to re-sign it with JIT entitlements" >&2
            exit 1
        fi
        echo "  vendor signature invalid, signing ourselves: $rel"
    fi
    "${SIGN[@]}" --prefix "$BUNDLE_ID." "$f"
    count=$((count + 1))
done < "$MANIFEST"
echo "Signed $count Mach-O files; kept $kept vendor signatures."

# ---- 2. Nested bundles, deepest first (framework versions are signed per version)
NESTED=$(mktemp -t sign-nested)
find "$APP/Contents" -type d \( -name '*.framework' -o -name '*.app' -o -name '*.bundle' -o -name '*.plugin' -o -name '*.xpc' -o -name '*.appex' \) -print \
    | awk -F/ '{print NF "\t" $0}' | sort -t$'\t' -k1,1nr -k2,2 | cut -f2- > "$NESTED"
while IFS= read -r b; do
    if [[ "$b" == *.framework && -d "$b/Versions" ]]; then
        for v in "$b"/Versions/*; do
            [[ -L "$v" || ! -d "$v" ]] && continue
            echo "  bundle: ${v#"$APP"/}"
            "${SIGN[@]}" "$v"
        done
    else
        echo "  bundle: ${b#"$APP"/}"
        "${SIGN[@]}" "$b"
    fi
done < "$NESTED"
rm -f "$NESTED"

# ---- 3. Top-level app (only the app gets the app entitlements)
if [[ -n "$APP_ENTITLEMENTS" ]]; then
    "${SIGN[@]}" --entitlements "$APP_ENTITLEMENTS" "$APP"
else
    "${SIGN[@]}" "$APP"
fi

codesign --verify --deep --strict --verbose=2 "$APP"
echo "Signing complete."
