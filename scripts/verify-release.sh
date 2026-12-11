#!/bin/bash
#
# verify-release.sh - Independent verification of a signed/notarized release.
#
# Usage:
#   scripts/verify-release.sh app <App.app> [--notarized] [--no-launch] [--e2e]
#   scripts/verify-release.sh dmg <file.dmg> [--e2e]
#
#   app         Verify signatures, Hardened Runtime, timestamps, entitlements,
#               nested code, linkage, then run smoke tests against the bundle.
#               --notarized also requires a stapled ticket and Gatekeeper
#               acceptance as "Notarized Developer ID".
#   dmg         Verify the final DMG (hdiutil verify, signature, stapled
#               ticket, Gatekeeper "open" assessment), mount it read-only at a
#               fresh mount point and run `app --notarized` on the enclosed
#               app, then repeat the Gatekeeper checks on a quarantined copy
#               (as a browser download would be). Quarantine is never removed.
#   --e2e       Also download a short public video with the bundled
#               yt-dlp + deno + ffmpeg (needs network; YTDLP_E2E_URL overrides).
#
# Exits non-zero on the first failed gate.
#
set -euo pipefail

: "${APPLE_TEAM_ID:=M3NJQ46ZD5}"
: "${EXPECTED_BUNDLE_ID:=com.bytepatrol.youtube4kdownloader}"
# Optional exact-match gates (release-macos.sh sets both):
#   EXPECTED_VERSION     CFBundleShortVersionString and CFBundleVersion
#   EXPECTED_MIN_MACOS   LSMinimumSystemVersion
: "${EXPECTED_VERSION:=}"
: "${EXPECTED_MIN_MACOS:=}"
: "${YTDLP_E2E_URL:=https://www.youtube.com/watch?v=jNQXAC9IVRw}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_ENTITLEMENTS_FILE="$SCRIPT_DIR/entitlements/app.entitlements"

DEVELOPER_ID_REQ='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
# Third-party helpers that keep their upstream Developer ID signature (see sign-macos.sh).
# Pinned team IDs: a change of signer must be reviewed, not silently accepted.
vendor_team_for() {
    case "$1" in
        Contents/Resources/ffmpeg|Contents/Resources/ffprobe) echo "KU3N25YGLU" ;;  # Martin Riedl (ffmpeg.martin-riedl.de)
        Contents/Resources/deno) echo "2H4KBF436B" ;;                               # Deno Land Inc.
        *) echo "" ;;
    esac
}

pass() { echo "  [PASS] $*"; }
info() { echo "  [INFO] $*"; }
fail() { echo "  [FAIL] $*" >&2; exit 1; }
section() { echo ""; echo "== $*"; }

MODE="${1:-}"; TARGET="${2:-}"; shift 2 || true
NOTARIZED=0; LAUNCH=1; E2E=0
for a in "$@"; do
    case "$a" in
        --notarized) NOTARIZED=1 ;;
        --no-launch) LAUNCH=0 ;;
        --e2e) E2E=1 ;;
        *) echo "unknown option: $a" >&2; exit 2 ;;
    esac
done

TMP_ROOT="$(cd "$(mktemp -d -t ytgui-verify)" && pwd -P)"
mounts_under_tmp() { mount | awk -v r="$TMP_ROOT/" 'index($0, " on " r) { sub(/^.* on /, ""); sub(/ \(.*$/, ""); print }'; }
cleanup() {
    # Runs on every exit. Detach the read-only test mounts (found from the
    # live mount table: attach_readonly runs in a subshell), never delete
    # into a still-mounted image, and keep the script's real exit status.
    local rc=$? m i
    set +e
    for i in 1 2 3; do
        while IFS= read -r m; do
            [ -n "$m" ] && { hdiutil detach "$m" -quiet >/dev/null 2>&1 || hdiutil detach "$m" -force -quiet >/dev/null 2>&1; }
        done < <(mounts_under_tmp)
        [ -z "$(mounts_under_tmp)" ] && break
        sleep 2
    done
    if [ -z "$(mounts_under_tmp)" ]; then
        rm -rf "$TMP_ROOT"
    else
        echo "warning: could not detach test mounts under $TMP_ROOT; leaving it in place" >&2
    fi
    exit "$rc"
}
trap cleanup EXIT

sig_info() { codesign -dvv "$1" 2>&1; }

# --------------------------------------------------------------------------
verify_app() {
    local APP="$1"
    [[ -d "$APP" && "$APP" == *.app ]] || fail "not an app bundle: $APP"
    local PLIST="$APP/Contents/Info.plist"
    local MAIN_EXE BUNDLE_ID VERSION
    MAIN_EXE=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PLIST")
    BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")
    VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")

    section "App: $APP"
    info "CFBundleIdentifier=$BUNDLE_ID CFBundleShortVersionString=$VERSION CFBundleExecutable=$MAIN_EXE"
    [[ "$BUNDLE_ID" == "$EXPECTED_BUNDLE_ID" ]] || fail "unexpected bundle id $BUNDLE_ID"
    pass "bundle id $BUNDLE_ID"
    if [[ -n "$EXPECTED_VERSION" ]]; then
        local BUILD_VER; BUILD_VER=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")
        [[ "$VERSION" == "$EXPECTED_VERSION" && "$BUILD_VER" == "$EXPECTED_VERSION" ]] \
            || fail "Info.plist version is $VERSION (build $BUILD_VER), expected $EXPECTED_VERSION"
        pass "Info.plist CFBundleShortVersionString=CFBundleVersion=$VERSION"
    fi

    section "Top-level signature"
    codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | sed 's/^/    /'
    pass "codesign --verify --deep --strict"
    codesign --verify --strict -R="$DEVELOPER_ID_REQ" "$APP" >/dev/null 2>&1 || fail "app does not satisfy the Developer ID requirement"
    local SI; SI=$(sig_info "$APP")
    grep -E '^(Identifier|Format|CodeDirectory|Authority|Timestamp|TeamIdentifier|Runtime Version)' <<<"$SI" | sed 's/^/    /'
    grep -q "^TeamIdentifier=$APPLE_TEAM_ID\$" <<<"$SI" || fail "TeamIdentifier is not $APPLE_TEAM_ID"
    grep -q "^Authority=Developer ID Application: .*($APPLE_TEAM_ID)\$" <<<"$SI" || fail "not signed by Developer ID Application ($APPLE_TEAM_ID)"
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<<"$SI" || fail "Hardened Runtime flag missing"
    grep -q '^Timestamp=' <<<"$SI" || fail "secure timestamp missing"
    pass "Developer ID ($APPLE_TEAM_ID), Hardened Runtime, secure timestamp"

    section "Entitlements (main app)"
    local ENT; ENT=$(codesign -d --entitlements - --xml "$APP" 2>/dev/null || true)
    if [[ -f "$APP_ENTITLEMENTS_FILE" ]]; then
        local want got
        want=$(plutil -convert json -o - "$APP_ENTITLEMENTS_FILE")
        got=$(printf '%s' "$ENT" | plutil -convert json -o - - 2>/dev/null || echo '{}')
        [[ "$want" == "$got" ]] || fail "entitlements differ from reviewed $APP_ENTITLEMENTS_FILE: $got"
        pass "entitlements match reviewed file: $got"
    else
        if [[ -n "$ENT" ]] && [[ "$(printf '%s' "$ENT" | plutil -convert json -o - - 2>/dev/null)" != "{}" ]]; then
            fail "unexpected entitlements: $ENT"
        fi
        pass "no entitlements (none required)"
    fi
    grep -q 'get-task-allow' <<<"$ENT" && fail "get-task-allow present"
    pass "no get-task-allow"

    section "Nested code"
    local LIST="$TMP_ROOT/macho.txt"
    find "$APP" -type f -print0 | xargs -0 file -N -F $'\t' -- | awk -F'\t' '$2 ~ /Mach-O/ && $1 !~ /\(for architecture / {print $1}' | sort > "$LIST"
    local n=0 vendor=0 f rel nsi team want_team
    while IFS= read -r f; do
        rel="${f#"$APP"/}"
        codesign --verify --strict "$f" >/dev/null 2>&1 || fail "invalid signature: $rel"
        codesign --verify --strict -R="$DEVELOPER_ID_REQ" "$f" >/dev/null 2>&1 || fail "not Developer ID signed: $rel"
        nsi=$(sig_info "$f")
        grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<<"$nsi" || fail "no Hardened Runtime: $rel"
        grep -q '^Timestamp=' <<<"$nsi" || fail "no secure timestamp: $rel"
        team=$(sed -n 's/^TeamIdentifier=//p' <<<"$nsi")
        want_team=$(vendor_team_for "$rel")
        if [[ "$team" == "$APPLE_TEAM_ID" ]]; then
            # Our signatures: no entitlements on anything but the app itself.
            if [[ "$rel" != "Contents/MacOS/$MAIN_EXE" ]]; then
                local ne; ne=$(codesign -d --entitlements - --xml "$f" 2>/dev/null || true)
                [[ -z "$ne" || "$(printf '%s' "$ne" | plutil -convert json -o - - 2>/dev/null)" == "{}" ]] || fail "unexpected entitlements on $rel"
            fi
        elif [[ -n "$want_team" && "$team" == "$want_team" ]]; then
            vendor=$((vendor + 1))
            info "vendor-signed helper kept: $rel ($(sed -n 's/^Authority=\(Developer ID Application: .*\)/\1/p' <<<"$nsi"))"
        else
            fail "unexpected signer team '$team' on $rel"
        fi
        n=$((n + 1))
    done < "$LIST"
    pass "$n Mach-O files: valid, Developer ID, Hardened Runtime, timestamped ($vendor vendor-signed helpers)"

    # Contents/MacOS must contain only Mach-O executables (no scripts with xattr signatures)
    local m
    for m in "$APP/Contents/MacOS"/*; do
        file -b "$m" | grep -q 'Mach-O' || fail "non-Mach-O file in Contents/MacOS: $(basename "$m")"
    done
    pass "Contents/MacOS contains only Mach-O executables"

    # Symlinks must stay inside the bundle
    local l target
    while IFS= read -r -d '' l; do
        target=$(cd "$(dirname "$l")" && cd "$(dirname "$(readlink "$l")")" 2>/dev/null && pwd -P)/$(basename "$(readlink "$l")") || fail "dangling symlink: ${l#"$APP"/}"
        [[ "$target" == "$(cd "$APP" && pwd -P)"/* ]] || fail "symlink escapes bundle: ${l#"$APP"/} -> $(readlink "$l")"
    done < <(find "$APP" -type l -print0)
    pass "all symlinks resolve inside the bundle"

    section "Linkage (no development/Homebrew paths)"
    local bad=0 dep
    while IFS= read -r f; do
        rel="${f#"$APP"/}"
        while IFS= read -r dep; do
            case "$dep" in
                /usr/lib/*|/System/*|@rpath/*|@executable_path/*|@loader_path/*) ;;
                *) echo "    $rel -> $dep" >&2; bad=1 ;;
            esac
        done < <(otool -L "$f" | tail -n +2 | grep -v '(architecture' | awk '{print $1}' | grep -v ':$')
        while IFS= read -r dep; do
            case "$dep" in
                @*) ;;
                *) echo "    $rel LC_RPATH $dep" >&2; bad=1 ;;
            esac
        done < <(otool -l "$f" | awk '/cmd LC_RPATH/{getline; getline; print $2}')
    done < "$LIST"
    [[ $bad -eq 0 ]] || fail "absolute non-system library references found"
    pass "all load commands and rpaths are system or bundle-relative"

    section "Architectures / deployment target"
    local archs minos maxminos="0"
    archs=$(lipo -archs "$APP/Contents/MacOS/$MAIN_EXE")
    info "main executable archs: $archs (host: $(uname -m))"
    while IFS= read -r f; do
        lipo -archs "$f" 2>/dev/null | tr ' ' '\n' | grep -qx "$(uname -m)" || fail "$(uname -m) slice missing: ${f#"$APP"/}"
        minos=$(otool -l "$f" | awk '/LC_BUILD_VERSION/{b=1} b && /minos/{print $2; exit}')
        [[ -z "$minos" ]] && minos=$(otool -l "$f" | awk '/LC_VERSION_MIN_MACOSX/{b=1} b && /version/{print $2; exit}')
        if [[ -n "$minos" ]] && [[ "$(printf '%s\n%s\n' "$minos" "$maxminos" | sort -V | tail -1)" == "$minos" ]]; then maxminos="$minos"; fi
    done < "$LIST"
    local LSMIN; LSMIN=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST" 2>/dev/null || true)
    info "LSMinimumSystemVersion=${LSMIN:-unset}; highest Mach-O minos=$maxminos (effective minimum macOS)"
    [[ -n "$LSMIN" ]] || fail "LSMinimumSystemVersion is not set"
    # The declared minimum must cover every Mach-O's minos, otherwise older
    # macOS versions would launch the app and crash instead of refusing it.
    [[ "$(printf '%s\n%s\n' "$LSMIN" "$maxminos" | sort -V | tail -1)" == "$LSMIN" ]] \
        || fail "LSMinimumSystemVersion $LSMIN is lower than the bundle's highest Mach-O minos $maxminos"
    if [[ -n "$EXPECTED_MIN_MACOS" ]]; then
        [[ "$LSMIN" == "$EXPECTED_MIN_MACOS" ]] || fail "LSMinimumSystemVersion is $LSMIN, expected $EXPECTED_MIN_MACOS"
    fi
    pass "LSMinimumSystemVersion=$LSMIN covers highest Mach-O minos $maxminos${EXPECTED_MIN_MACOS:+ (expected $EXPECTED_MIN_MACOS)}"
    pass "all Mach-O files contain $(uname -m)"

    if [[ $NOTARIZED -eq 1 ]]; then
        section "Notarization ticket / Gatekeeper"
        xcrun stapler validate "$APP" 2>&1 | sed 's/^/    /' || fail "no valid notarization ticket stapled to the app"
        pass "stapler validate"
        local GK; GK=$(spctl --assess --type execute --verbose=4 "$APP" 2>&1) || { echo "$GK" >&2; fail "spctl execute assessment rejected"; }
        echo "$GK" | sed 's/^/    /'
        grep -q 'source=Notarized Developer ID' <<<"$GK" || fail "Gatekeeper source is not 'Notarized Developer ID'"
        pass "Gatekeeper: accepted, source=Notarized Developer ID"
        if command -v syspolicy_check >/dev/null 2>&1; then
            syspolicy_check distribution "$APP" 2>&1 | sed 's/^/    /' || fail "syspolicy_check distribution"
            pass "syspolicy_check distribution"
        fi
    fi

    smoke_test "$APP"
}

# --------------------------------------------------------------------------
# Smoke tests. Homebrew prefixes are made unreadable with sandbox-exec so the
# bundle cannot silently fall back to the build machine's Python/Tcl/Tk.
SANDBOX_PROFILE='(version 1)(allow default)(deny file-read* (subpath "/opt/homebrew") (subpath "/usr/local"))'
sbx() { sandbox-exec -p "$SANDBOX_PROFILE" "$@"; }

smoke_test() {
    local APP="$1"
    local R="$APP/Contents/Resources"
    local PY="$APP/Contents/MacOS/python"
    local W="$TMP_ROOT/smoke"; mkdir -p "$W"
    # Same environment py2app's launcher gives the app's `sys.executable -m yt_dlp` child.
    local PYENV=(env -i HOME="$HOME" PATH=/usr/bin:/bin TMPDIR="${TMPDIR:-/tmp}" PYTHONHOME="$R" PYTHONDONTWRITEBYTECODE=1 PYTHONNOUSERSITE=1)

    section "Smoke tests (Homebrew paths blocked)"
    local out
    out=$(cd "$W" && sbx "${PYENV[@]}" "$PY" -B -c '
import sys, ssl, sqlite3, lzma, json
import tkinter, customtkinter, PIL.Image, PIL.ImageTk, requests, certifi, psutil, darkdetect, yt_dlp
t = tkinter.Tcl()
lib = t.eval("info library")
assert "/Contents/lib/tcl" in lib, "Tcl library resolved outside bundle: " + lib
assert sys.prefix.endswith("/Contents/Resources"), sys.prefix
import ctypes
cb = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_int)(lambda x: x + 1)
assert cb(41) == 42
print("python", sys.version.split()[0], "| tcl", t.eval("info patchlevel"), lib, "| yt-dlp", yt_dlp.version.__version__, "| openssl", ssl.OPENSSL_VERSION, "| ctypes callback ok")
' 2>&1) || { echo "$out" >&2; fail "bundled Python import test"; }
    echo "    $out"; pass "bundled Python, stdlib natives, Tcl from bundle, ctypes callbacks, all packages import"

    out=$(cd "$W" && sbx "${PYENV[@]}" "$PY" -B -c '
import tkinter
r = tkinter.Tk(); r.withdraw(); r.update(); print("tk", r.tk.eval("info patchlevel"), r.tk.eval("set tk_library")); r.destroy()' 2>&1) || { echo "$out" >&2; fail "Tk window test"; }
    echo "    $out"; [[ "$out" == *"/Contents/lib/tk"* ]] || fail "Tk library resolved outside bundle"
    pass "Tk initialises with bundled tk library"

    out=$(cd "$W" && sbx "${PYENV[@]}" "$PY" -B -m yt_dlp --version 2>&1) || { echo "$out" >&2; fail "python -m yt_dlp"; }
    pass "yt-dlp via bundled interpreter (sys.executable -m yt_dlp): $out"

    out=$(sbx "$R/ffmpeg" -hide_banner -version 2>&1 | head -1) || fail "ffmpeg -version"
    pass "$out"
    sbx "$R/ffmpeg" -hide_banner -loglevel error -f lavfi -i testsrc=duration=1:size=320x240:rate=25 -f lavfi -i sine=duration=1 \
        -c:v libx264 -c:a aac -shortest "$W/test.mp4" || fail "ffmpeg encode"
    out=$(sbx "$R/ffprobe" -v error -show_entries format=duration -of csv=p=0 "$W/test.mp4") || fail "ffprobe"
    pass "ffmpeg encoded H.264/AAC test clip; ffprobe duration=$out"
    out=$(sbx env -i HOME="$HOME" PATH=/usr/bin:/bin "$R/deno" eval --quiet 'console.log("deno", Deno.version.deno, "v8", Deno.version.v8, 6*7)' 2>&1) || { echo "$out" >&2; fail "deno eval (V8 JIT)"; }
    pass "$out"

    if [[ $E2E -eq 1 ]]; then
        section "End-to-end download (network)"
        out=$(cd "$W" && sbx "${PYENV[@]}" "$PY" -B -m yt_dlp --no-config --no-playlist --js-runtimes "deno:$R/deno" --ffmpeg-location "$R/ffmpeg" \
              -f 'bv*[height<=360]+ba/b[height<=360]/b' --merge-output-format mp4 -o "$W/e2e.%(ext)s" "$YTDLP_E2E_URL" 2>&1) || { echo "$out" | tail -20 >&2; fail "yt-dlp end-to-end download"; }
        local dur; dur=$("$R/ffprobe" -v error -show_entries format=duration -of csv=p=0 "$W/e2e.mp4") || fail "downloaded file unreadable"
        pass "downloaded + merged $YTDLP_E2E_URL -> e2e.mp4 (duration ${dur}s)"
    fi

    if [[ $LAUNCH -eq 1 ]]; then
        section "GUI launch"
        local MAIN_EXE; MAIN_EXE=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")
        local LOG="$W/launch.log" since; since=$(date +%s)
        # 1) Direct exec of the signed main executable with Homebrew blocked.
        # (call sandbox-exec directly, not the sbx function, so $! is the app pid)
        sandbox-exec -p "$SANDBOX_PROFILE" "$APP/Contents/MacOS/$MAIN_EXE" > "$LOG" 2>&1 &
        local pid=$!
        local i; for i in $(seq 1 20); do sleep 1; kill -0 "$pid" 2>/dev/null || break; done
        if kill -0 "$pid" 2>/dev/null; then
            pass "main executable running after 20s (pid $pid, Homebrew blocked)"
            kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
            kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
        else
            tail -40 "$LOG" >&2; fail "app exited during startup"
        fi
        grep -iE 'Traceback|Error:|Library not loaded|code signature' "$LOG" >&2 && fail "errors in launch output"
        # 2) Launch through LaunchServices (as Finder would). Track only the
        #    instance this test starts, and make sure it is gone afterwards.
        local EXE_PATH="$APP/Contents/MacOS/$MAIN_EXE" before lpid=""
        before=" $( (pgrep -f "$EXE_PATH" || true) | tr '\n' ' ') "
        open -n -g "$APP"
        for i in $(seq 1 30); do
            sleep 1
            for p in $(pgrep -f "$EXE_PATH" || true); do
                [[ "$before" == *" $p "* ]] || { lpid="$p"; break; }
            done
            [[ -n "$lpid" ]] && break
        done
        [[ -n "$lpid" ]] || fail "LaunchServices launch did not start the app"
        sleep 10
        kill -0 "$lpid" 2>/dev/null || fail "app exited after LaunchServices launch"
        pass "LaunchServices launch running after 10s (pid $lpid)"
        kill "$lpid" 2>/dev/null || true
        for i in $(seq 1 10); do kill -0 "$lpid" 2>/dev/null || break; sleep 1; done
        kill -9 "$lpid" 2>/dev/null || true
        if pgrep -f "$EXE_PATH" >/dev/null; then
            pkill -f "$EXE_PATH" || true
            fail "test instances of the app were still running after the launch test"
        fi
        # No crash reports for this app since the test started.
        local cr; cr=$(find "$HOME/Library/Logs/DiagnosticReports" -newermt "@$since" \( -name "*YouTube 4K Downloader*" -o -name "python*" \) 2>/dev/null | head -5 || true)
        [[ -z "$cr" ]] || { echo "$cr" >&2; fail "crash report(s) written during smoke test"; }
        pass "no crash reports"
    fi
}

# --------------------------------------------------------------------------
attach_readonly() {   # dmg -> echoes mount point
    local dmg="$1" mp
    mp="$(mktemp -d "$TMP_ROOT/mnt.XXXX")"
    hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mp" "$dmg" >/dev/null || fail "hdiutil attach failed: $dmg"
    echo "$mp"   # detached by cleanup() via the mount table
}

assess_dmg() {
    local DMG="$1" label="$2"
    local GK; GK=$(spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG" 2>&1) || { echo "$GK" >&2; fail "$label: spctl open assessment rejected"; }
    echo "$GK" | sed 's/^/    /'
    grep -q 'source=Notarized Developer ID' <<<"$GK" || fail "$label: Gatekeeper source is not 'Notarized Developer ID'"
    pass "$label: Gatekeeper accepted (open, primary-signature), source=Notarized Developer ID"
}

verify_dmg() {
    local DMG="$1"
    [[ -f "$DMG" && "$DMG" == *.dmg ]] || fail "not a dmg: $DMG"
    DMG="$(cd "$(dirname "$DMG")" && pwd)/$(basename "$DMG")"

    section "DMG: $DMG"
    if [[ -n "$EXPECTED_VERSION" ]]; then
        local date_re='[0-9]{4}-[0-9]{2}-[0-9]{2}'
        [[ -n "${DMG_DATE:-}" ]] && date_re="$DMG_DATE"
        local want_re="_v${EXPECTED_VERSION//./\\.}_${date_re}\\.dmg\$"
        [[ "$(basename "$DMG")" =~ $want_re ]] || fail "DMG name $(basename "$DMG") does not match *_v${EXPECTED_VERSION}_${DMG_DATE:-YYYY-MM-DD}.dmg"
        pass "DMG file name $(basename "$DMG")"
    fi
    info "size=$(stat -f %z "$DMG") sha256=$(shasum -a 256 "$DMG" | awk '{print $1}')"
    hdiutil verify "$DMG" 2>&1 | tail -2 | sed 's/^/    /'
    pass "hdiutil verify"
    hdiutil imageinfo "$DMG" | grep -E '^Format:|Format Description' | sed 's/^/    /'
    codesign --verify --strict --verbose=2 "$DMG" 2>&1 | sed 's/^/    /'
    codesign --verify --strict -R="$DEVELOPER_ID_REQ" "$DMG" >/dev/null 2>&1 || fail "DMG not Developer ID signed"
    local SI; SI=$(sig_info "$DMG")
    grep -E '^(Authority|Timestamp|TeamIdentifier)' <<<"$SI" | sed 's/^/    /'
    grep -q "^TeamIdentifier=$APPLE_TEAM_ID\$" <<<"$SI" || fail "DMG TeamIdentifier is not $APPLE_TEAM_ID"
    grep -q '^Timestamp=' <<<"$SI" || fail "DMG signature has no secure timestamp"
    pass "DMG signature: Developer ID ($APPLE_TEAM_ID), timestamped"
    xcrun stapler validate "$DMG" 2>&1 | sed 's/^/    /' || fail "no valid notarization ticket stapled to the DMG"
    pass "stapler validate (DMG)"
    assess_dmg "$DMG" "DMG"

    section "Mounted read-only at a fresh mount point"
    local MP; MP=$(attach_readonly "$DMG")
    info "mounted at $MP"
    ls -la "$MP" | sed 's/^/    /'
    local APPS=("$MP"/*.app); [[ ${#APPS[@]} -eq 1 && -d "${APPS[0]}" ]] || fail "expected exactly one .app in DMG"
    [[ -L "$MP/Applications" && "$(readlink "$MP/Applications")" == "/Applications" ]] || fail "Applications symlink missing"
    [[ -f "$MP/.background/background.png" ]] || fail "DMG background image missing"
    [[ -f "$MP/.DS_Store" ]] || fail "DMG Finder layout (.DS_Store) missing"
    grep -qiE 'xattr|Open Anyway' "$MP/README.txt" 2>/dev/null && fail "README.txt still contains Gatekeeper workaround text"
    pass "DMG layout: app, Applications symlink, background, Finder layout, README without workarounds"
    NOTARIZED=1 verify_app "${APPS[0]}"

    section "Quarantined copy (simulated browser download; quarantine NOT removed)"
    local Q="$TMP_ROOT/quarantine"; mkdir -p "$Q"
    cp "$DMG" "$Q/"
    local QDMG="$Q/$(basename "$DMG")"
    xattr -w com.apple.quarantine "0083;$(printf '%x' "$(date +%s)");Safari;$(uuidgen)" "$QDMG"
    info "quarantine xattr: $(xattr -p com.apple.quarantine "$QDMG")"
    assess_dmg "$QDMG" "quarantined DMG"
    local QMP; QMP=$(attach_readonly "$QDMG")
    local QAPP=("$QMP"/*.app)
    # Install the way Finder does (copy out of the image); ditto preserves the quarantine attribute.
    ditto "${QAPP[0]}" "$Q/Applications/$(basename "${QAPP[0]}")"
    local IAPP="$Q/Applications/$(basename "${QAPP[0]}")"
    if xattr -p com.apple.quarantine "$IAPP" >/dev/null 2>&1; then
        info "installed copy carries quarantine: $(xattr -p com.apple.quarantine "$IAPP")"
    else
        info "installed copy has no quarantine xattr (not propagated by this mount); applying one to model a Finder copy"
        xattr -w com.apple.quarantine "0083;$(printf '%x' "$(date +%s)");Safari;$(uuidgen)" "$IAPP"
    fi
    local GK; GK=$(spctl --assess --type execute --verbose=4 "$IAPP" 2>&1) || { echo "$GK" >&2; fail "quarantined app rejected by Gatekeeper"; }
    echo "$GK" | sed 's/^/    /'
    grep -q 'source=Notarized Developer ID' <<<"$GK" || fail "quarantined app: Gatekeeper source is not 'Notarized Developer ID'"
    xcrun stapler validate "$IAPP" 2>&1 | sed 's/^/    /' || fail "installed copy has no valid stapled ticket"
    codesign --verify --deep --strict "$IAPP" || fail "installed copy signature invalid"
    pass "quarantined, installed app: signature intact, ticket stapled, Gatekeeper accepted as Notarized Developer ID"
    if command -v syspolicy_check >/dev/null 2>&1; then
        syspolicy_check distribution "$IAPP" 2>&1 | sed 's/^/    /' || fail "syspolicy_check distribution (quarantined copy)"
        pass "syspolicy_check distribution (quarantined copy)"
    fi
}

case "$MODE" in
    app) verify_app "$TARGET" ;;
    dmg) verify_dmg "$TARGET" ;;
    *) sed -n '2,22p' "$0"; exit 2 ;;
esac
echo ""
echo "ALL CHECKS PASSED: $MODE $TARGET"
