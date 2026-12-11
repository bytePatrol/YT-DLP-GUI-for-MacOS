# AGENTS.md

Guidance for coding agents (Claude Code, Codex and others) working in this
repository. `CLAUDE.md` imports this file; keep project guidance here.

## Project

YouTube 4K Downloader is a Python/CustomTkinter macOS app
(`yt_dlp_gui_v<major>_<minor>_<patch>.py`), bundled into a `.app` with py2app
by `build_app.sh`. ffmpeg/ffprobe and deno are bundled, and yt-dlp runs through
the bundled Python. The bundle ID is `com.bytepatrol.youtube4kdownloader`;
never change it.

## macOS releases

Read [`APPLE_SIGNING_AND_NOTARIZATION.md`](APPLE_SIGNING_AND_NOTARIZATION.md)
before any release work and follow its release gates. Stop on any failed gate
and report it; never bypass macOS security to make a gate pass.

### Authorization
- Signing with the Developer ID, uploading to Apple's notary service,
  creating tags and publishing GitHub releases each require **explicit owner
  authorization for that specific release**. A request to change code or
  release tooling does not authorize a release.
- Never distribute an ad hoc signed build. `./build_app.sh` ad hoc signs
  through `scripts/sign-macos.sh <App.app> -`, and that output is for local
  testing only.
- Never add Gatekeeper workaround instructions (`xattr -cr`, removing
  quarantine, right-click/"Open Anyway", disabling Gatekeeper) to the README,
  the DMG's `README.txt`, release notes or anywhere else. Distributed builds
  are notarized and need none.

### Tooling
- `scripts/release-macos.sh` is the **single release entry point**. It runs
  preflight (signing identity, notary profile, clean tree, per-version lock),
  then a fresh build, inside-out signing, app notarization and stapling, the
  DMG build, DMG signing, DMG notarization and stapling, final verification,
  and the SHA-256. It uploads to Apple, but it **never publishes** anything.
- `scripts/sign-macos.sh` signs every nested Mach-O deepest-first, then nested
  bundles, then the app. Distribution signatures get Hardened Runtime and a
  secure timestamp. It never signs with `codesign --deep`, and no
  entitlements are needed or used today. The release script would apply a
  reviewed `scripts/entitlements/app.entitlements` to the app only if one is
  added. ffmpeg, ffprobe and deno keep their upstream Developer ID signatures.
- `scripts/verify-release.sh` runs independent gates. It is invoked by the
  release script and can also be run on its own:
  - `scripts/verify-release.sh app <App.app> [--notarized] [--no-launch] [--e2e]`
  - `scripts/verify-release.sh dmg <file.dmg> [--e2e]`

  When it is run directly, set `EXPECTED_VERSION=<ver>` (with `DMG_DATE`,
  `EXPECTED_MIN_MACOS=12.0`) to enable the exact version, filename and
  minimum-macOS gates; `release-macos.sh` sets these itself.

### Running a release (owner-authorized only)

One-time prerequisites on the signing Mac:
- `uv python install 3.13`: the build uses uv's relocatable
  python-build-standalone CPython, located with
  `uv python find --managed-python 3.13`.
- The `Developer ID Application: Ryan Lenahan (M3NJQ46ZD5)` identity in the
  Keychain.
- An `APPLE_NOTARY` notarytool keychain profile.

From a clean checkout of the commit being released:

```bash
DMG_DATE=2026-12-10 scripts/release-macos.sh --e2e
```

- **`DMG_DATE=YYYY-MM-DD`** must be a valid date. It defaults to today's
  local date; set it explicitly so a run that crosses midnight keeps the
  intended date. The DMG is created, signed, notarized and stapled directly as
  **`YouTube_4K_Downloader_v<ver>_<YYYY-MM-DD>.dmg`** (via `dmg_filename()` in
  `build_app.sh`). Never rename it afterwards.
- **`--e2e`** adds a real network download smoke test; use it for releases.
  `--skip-build` re-signs an existing `dist/` app and is not for releases.
- **Other environment variables** (the defaults are the owner's
  configuration): `CODESIGN_IDENTITY`, `APPLE_TEAM_ID`,
  `NOTARY_KEYCHAIN_PROFILE`, `BUILD_PYTHON`, `EXPECTED_MIN_MACOS` (default
  `12.0`), and `ALLOW_DIRTY=1`. The run is recorded as DIRTY with that last
  one, so don't use it for real releases.
- **Pass condition:** the run must end with `Release PASS`, and
  `release/v<ver>/<UTC timestamp>/VERDICT.txt` must read `PASS`, with both
  notary submissions `Accepted`.

**Evidence** goes to the git-ignored `release/` directory, at
`release/v<ver>/<UTC timestamp>/`:
- the final DMG and `SHA256SUMS.txt`
- the preflight, build, signing and DMG logs
- the notary submission JSON and logs
- every `verify-*.txt` output
- `VERDICT.txt`

Never commit `release/`, certificates, keys or credentials.

**Publishing** (a separate authorized step) uses the exact verified DMG,
unmodified, plus its SHA-256 in the release notes. Afterwards, re-download
the public asset and check its SHA-256 plus
`spctl --assess --type open --context context:primary-signature -v <dmg>` on
a quarantined copy.

### Version bumps
Update all of these together, and leave the bundle ID unchanged:
- **Main script filename:** `git mv yt_dlp_gui_v<old>.py yt_dlp_gui_v<new>.py`.
  `build_app.sh` auto-detects the highest-versioned `yt_dlp_gui_v*.py`, so
  rename the file rather than copying it.
- **`APP_VERSION = "<new>"`** in that script. It sets Info.plist
  `CFBundleShortVersionString`/`CFBundleVersion`, the release and DMG version,
  and the in-app version strings. Add the release to the script's changelog
  docstring as well.
- **`README.md`:** the run-from-source script name and the example DMG name.
- **`CHANGELOG.md`:** a new `## [<new>] - <date>` entry.

### Minimum macOS
Distributed builds require **macOS 12 or later on Apple Silicon**.
`build_app.sh` sets `LSMinimumSystemVersion` to `'12.0'`, and the release
gates require it to equal `EXPECTED_MIN_MACOS` (12.0) and to be at least the
highest `LC_BUILD_VERSION minos` in the bundle. If a dependency raises that
minimum, raise `LSMinimumSystemVersion` and the README requirements to match;
never lower the declared minimum below what the binaries need.
