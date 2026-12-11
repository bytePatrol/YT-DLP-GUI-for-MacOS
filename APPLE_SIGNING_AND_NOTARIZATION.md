# Apple Signing and Notarization — macOS Release Standard

**Version:** 1.0 | **Verified baseline:** December 8, 2026 | **Owner:** Ryan Lenahan

## 1. Mission and agent instructions

This file is a reusable project policy for Claude Code, OpenAI Codex, Codz, and other coding agents. Place it in the repository root or `docs/` and reference it from `AGENTS.md` and `CLAUDE.md`. Follow it when implementing or executing macOS release builds. It applies to native Swift/SwiftUI/AppKit, Xcode, Swift Package Manager, Python-packaged apps, and hybrid applications distributed outside the Mac App Store.

The goal is a repeatable release pipeline that produces properly signed, notarized, stapled, tested distribution artifacts without weakening macOS security or requiring repeated owner interaction. Notarization is not App Store review and is not a guarantee of application security or functionality.

**Agent operating contract:** inspect the existing project first; reuse its build system and release scripts; implement only missing functionality; preserve bundle identifiers, necessary entitlements and existing functionality; run appropriate tests; record evidence; and stop on a failed release gate. Do not redesign the project merely to implement signing. Do not claim a release passed unless actual command results demonstrate it.

An explicit owner request to produce a signed/notarized release authorizes that release's build, signing and upload to Apple. Ordinary coding, testing or a request to implement release automation does not authorize signing or uploading a release. Ask only for consequential missing decisions or credentials/permissions that require owner action. Never publish to GitHub, deploy, install over a production app, or transfer credentials without separate authorization.

## 2. Verified owner configuration

| Setting | Value |
|---|---|
| Developer | Ryan Lenahan |
| Developer Team ID | `M3NJQ46ZD5` |
| Signing identity | `Developer ID Application: Ryan Lenahan (M3NJQ46ZD5)` |
| Current certificate SHA-1 fingerprint | `93572E61000DE4E7680724E1511F4FA05B86D93F` |
| Notary Keychain profile | `APPLE_NOTARY` |
| Primary release host | `RyansMacStudio` |
| Signing certificate expiry | January 7, 2028 |
| Membership renewal | December 8, 2027 |
| Distribution channel | Developer ID, outside Mac App Store |

These are non-secret configuration values. The fingerprint and dates describe the current certificate, not permanent requirements; certificate rotation requires owner approval. Verify the actual identity and team at release time. The private key and app-specific password must remain in Keychain. Do not assume another Mac, VM, remote runner, or service account has access to this identity or profile.

```bash
export APPLE_TEAM_ID='M3NJQ46ZD5'
export CODESIGN_IDENTITY='Developer ID Application: Ryan Lenahan (M3NJQ46ZD5)'
export NOTARY_KEYCHAIN_PROFILE='APPLE_NOTARY'
```

### Qualification evidence

On December 8, 2026, a disposable Swift application successfully compiled, signed, uploaded, received `Accepted`, stapled, validated, and passed Gatekeeper as `source=Notarized Developer ID`.

- Submission ID: `807b20c6-ef79-4291-8de1-642358360b65`
- Test artifact: `SigningTest-Notarized.zip`
- This proves the basic workflow and credentials worked on the Mac Studio; it does not qualify any other application or future release.

## 3. Build modes

| Mode | Signing | Notarization | Use |
|---|---|---|---|
| Development | Existing local/development signing as required | No | Iteration and tests |
| Local release | Developer ID if explicitly requested | Optional, only if authorized | Owner testing |
| Distribution | Developer ID + hardened runtime + timestamp | Mandatory | Deliverable to other Macs/users |

Do not notarize every commit. Keep release signing separate from regular test targets. Never silently fall back to ad hoc signing in distribution mode.

## 4. Preflight (read-only)

Run on the designated signing host under the authorized account:

```bash
sw_vers
uname -m
xcode-select -p
xcodebuild -version
security find-identity -v -p codesigning
xcrun notarytool history --keychain-profile "$NOTARY_KEYCHAIN_PROFILE"
```

Require the expected Developer ID identity to be valid and the notary command to succeed. Empty history is valid. Confirm disk space, network availability, project version, build configuration, target architectures, deployment target, bundle ID, and authorized release scope. Check source status and record the commit and any dirty changes; never misrepresent a dirty build as a clean commit. Stop if the release source is ambiguous or unauthorized. Avoid concurrent releases for the same project/version using a project-specific lock.

If Keychain prompts for access, ask the owner to approve the intended operation locally. Do not unlock a Keychain using a password in a script or grant blanket private-key access. If credentials are missing, provide the owner with the one-time command in §12 and stop.

## 5. Inspect and build the project

Identify the existing project/workspace, scheme, target(s), build instructions, tests, package manager, entitlements, and embedded code. Build the Release configuration using the project's supported tools. For Xcode, prefer its archive/export workflow when compatible with the project. Inspect the installed Xcode's `xcodebuild -help` for supported export options; use Developer ID distribution, not App Store distribution. Do not hardcode a scheme, workspace, or generic export plist without checking the project.

For custom signing, build into a dedicated staging directory, never modify an installed app in `/Applications` or the only copy of a working artifact. Complete all resource copying, dependency relocation, install-name adjustments, architecture processing and Info.plist edits before signing. Do not alter signed content afterward except supported stapling/packaging operations.

Run existing unit, integration and relevant UI tests. Check the actual executable architectures (`file`, `lipo -archs`) and deployment target. Universal binaries are optional unless required by the project; do not advertise Intel compatibility without verifying all dependencies. For Python applications, test the bundled interpreter, native modules and runtime data without relying on the developer's virtual environment or Homebrew paths. Review external dependency licenses and ensure no local secrets, development databases, or unnecessary source files are packaged.

## 6. Signing rules

- Sign executable code with the verified Developer ID Application identity; include secure timestamps and Hardened Runtime for applicable executable targets.
- Use stable, unique application bundle identifiers. Preserve established identifiers and signing requirements unless the owner approves a migration.
- For nested code, create a manifest and sign from the innermost components outward: embedded Mach-O binaries and libraries, frameworks, helper tools/apps, XPC services, plug-ins and extensions as applicable, then the main app. Respect framework layout and symlinks. Verify each code object. Do not blindly sign every file or follow symlinks outside staging.
- Do not use `codesign --deep` as a signing shortcut. Recursive verification with `--deep` is useful but does not replace targeted checks.
- Apply reviewed, target-specific entitlements. Do not copy the main app's entitlements onto all dependencies. Do not introduce `get-task-allow=true` in distribution builds. Avoid disabling library validation or adding JIT/unsigned executable memory exceptions unless genuinely necessary, documented and approved.
- Developer ID apps do not universally require a provisioning profile; restricted capabilities may require a Developer ID provisioning profile and additional Apple approval. Handle these per target.
- Preserve privacy usage descriptions and any required app sandbox configuration. Never disable Gatekeeper, SIP, quarantine, TCC or certificate trust checks to make a release pass.

### Simple app signing example (no embedded executable code)

```bash
codesign --force --options runtime --timestamp \
  --sign "$CODESIGN_IDENTITY" "$APP"
```

For an app with reviewed entitlements, add `--entitlements "$ENTITLEMENTS"` to the relevant signing invocation. Do not use the simple example for an app with unsigned nested code. For complex projects, use Xcode's appropriate export workflow or an explicit project-specific signing manifest and script; do not re-sign a correctly exported app unnecessarily.

### Signature verification

```bash
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --verbose=4 "$APP" 2>&1
codesign -d --entitlements :- "$APP"
```

Require the correct TeamIdentifier and Developer ID authority, runtime flag, secure timestamp, and expected entitlements. Inspect nested components as well. Absence of a valid identity or any signature failure is a hard stop.

## 7. Notarize and package

Use the current `xcrun notarytool`, not deprecated `altool`. Upload only the authorized release artifact to Apple. Treat all commands below as staging-only examples; resolve actual paths and validate inputs. If a project uses Xcode-managed notarization, verify the exported artifact rather than duplicating uploads.

### ZIP workflow (default)

This Bash example assumes a fully signed, verified `.app` and a newly created empty output directory. Set `APP` and `OUT` to absolute paths first. Run only after authorization. It uses Python 3 to parse Apple's JSON response; ensure it is available or use an equivalent structured parser. Keep the result and log as release evidence.

```bash
#!/bin/bash
set -euo pipefail
: "${APP:?Set APP to the staged signed .app}"
: "${OUT:?Set OUT to an existing empty output directory}"
: "${NOTARY_KEYCHAIN_PROFILE:=APPLE_NOTARY}"
[[ -d "$APP" && "$APP" == *.app && -d "$OUT" ]]
[[ -z "$(ls -A "$OUT")" ]]
NAME="$(basename "$APP" .app)"
codesign --verify --deep --strict --verbose=2 "$APP"
ditto -c -k --keepParent "$APP" "$OUT/submission.zip"
# Preserve response even on failure; never assume exit status implies acceptance.
if ! xcrun notarytool submit "$OUT/submission.zip" \
  --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" --wait \
  --output-format json > "$OUT/notary-result.json"; then
  echo 'Submission command failed; inspect saved response before retrying.' >&2
  exit 1
fi
ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$OUT/notary-result.json")"
STATUS="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["status"])' "$OUT/notary-result.json")"
xcrun notarytool log "$ID" --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" "$OUT/notary-log.json"
[[ "$STATUS" == Accepted ]] || { echo "Notarization: $STATUS" >&2; exit 1; }
# Review notary-log.json for warnings before release approval.
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
spctl --assess --type execute --verbose=4 "$APP"
if command -v syspolicy_check >/dev/null 2>&1; then
  syspolicy_check distribution "$APP"
fi
ditto -c -k --keepParent "$APP" "$OUT/$NAME-Notarized.zip"
shasum -a 256 "$OUT/$NAME-Notarized.zip" > "$OUT/SHA256SUMS.txt"
```

The initial ZIP is for submission, not distribution. ZIP archives themselves cannot be stapled; staple the app, then create a fresh ZIP. The script is a reference implementation, not a complete project release system: it assumes preflight identity/entitlement checks, external owner authorization, warning review and final artifact testing. Do not automatically publish its output.

### DMG workflow

If the project requires a DMG, first qualify and staple the app as above, then create the final read-only DMG using the project packaging tool or `hdiutil`. Sign the DMG using Developer ID Application and a timestamp, submit the final DMG with `notarytool`, require `Accepted`, save the log, staple and validate the DMG. Verify the image (`hdiutil verify`), assess the signed image (`spctl --assess --type open --context context:primary-signature --verbose=4`), mount it read-only and test its enclosed app. Hash the final DMG after stapling. The second submission is an intentionally conservative policy to qualify both app and final container.

### PKG workflow (only if required)

Sign the app and nested components first. A signed flat installer requires a separate **Developer ID Installer** certificate, not the Application certificate. That identity has not been configured in the verified baseline. Stop and request owner setup if needed. Use `productbuild`/`productsign` as appropriate, verify with `pkgutil --check-signature`, notarize the final package, staple and validate it, assess with `spctl --assess --type install --verbose=4`, and test installation in a disposable environment. Do not request administrator rights merely for release packaging.

## 8. Mandatory final release gates

A distribution build is releasable only after all applicable checks pass:

- Authorized source revision, version/build number, platform/architecture and supported OS verified.
- Tests pass and application-specific release smoke tests pass.
- Correct Developer ID team, secure timestamp, Hardened Runtime and reviewed entitlements verified.
- All nested signatures valid; no unexpected executable or absolute development dependency paths.
- Apple notarization status explicitly `Accepted`; log reviewed and warnings resolved or explicitly accepted by owner.
- Stapler validation and Gatekeeper assessment pass on final delivered content.
- Extract the actual final ZIP or mount the final DMG in a fresh location; verify the enclosed app again and confirm it launches and performs its essential functions.
- For public releases, test a realistically downloaded/quarantined copy on a clean supported macOS account or VM, preferably on each supported architecture. Do not remove quarantine to make this test pass. Report limitations if clean-machine testing is unavailable and do not label the release fully qualified without owner acceptance.
- Final artifact SHA-256 generated and release evidence saved. No mutation after final hash.

Notarization does not eliminate normal first-launch confirmations, Full Disk Access, Accessibility, Screen Recording, microphone/camera or other privacy prompts. A switch from an old ad hoc/self-signed identity can require renewed privacy permissions; plan migration explicitly, especially for existing production apps.

## 9. Failure and retry policy

Fail closed. Never distribute a failed or unverified artifact. Preserve logs and submission IDs. On a timeout or interrupted wait, query existing submission before considering a new upload:

```bash
xcrun notarytool info "$SUBMISSION_ID" --keychain-profile APPLE_NOTARY
xcrun notarytool log "$SUBMISSION_ID" --keychain-profile APPLE_NOTARY
```

| Symptom | Response |
|---|---|
| Zero valid signing identities | Check private key pairing, keychain availability and Apple intermediate chain; no manual trust override |
| Certificate not trusted | Check correct Apple Developer ID intermediate and default trust settings |
| HTTP 401/403 | Check account/team/profile and agreements; contact owner; do not regenerate or expose credentials automatically |
| Invalid notarization | Retrieve log; fix actual signing/build problem; rebuild and reverify before new authorized submission |
| In Progress / timeout | Poll existing ID with bounded backoff; do not blindly resubmit |
| Stapling fails | Confirm accepted submission matches artifact; bounded retry for transient service errors; stop otherwise |
| Gatekeeper fails | Investigate final artifact, signatures, ticket and policy; never bypass checks |
| Runtime crash after signing | Inspect crash logs, entitlements, nested dependencies and library validation; do not weaken security indiscriminately |

For transient failures, default to at most three retries for non-upload operations with increasing delays. Do not automatically retry an upload whose outcome is unknown. If a submission ID was not captured, inspect history and contact owner when ambiguous. Never loop indefinitely. Report the exact blocker and next safe action.

## 10. Suggested repository integration

Adapt to existing conventions, not a mandatory directory migration:

```text
APPLE_SIGNING_AND_NOTARIZATION.md
AGENTS.md / CLAUDE.md
scripts/
  release-macos.sh           # explicit authorized release entry point
  sign-macos.sh              # project-specific nested signing if needed
  verify-release.sh          # independent verification
release/                     # ignored local output; no secrets
```

Recommended agent workflow: one implementer updates build/signing scripts, another independently reviews entitlement changes, credential boundaries, error handling and test results. Use existing CI for build/test without signing secrets. Keep actual signing on the trusted host under owner control. A prompt or environment variable is not a security boundary: if agents share the signing account, enforce authorization using OS account separation and/or a restricted owner-controlled release process when stronger isolation is needed. Do not allow arbitrary agent-controlled code to run with access to signing credentials. Never commit `.p12`, private keys, app-specific passwords or unredacted credential logs.

A suitable `AGENTS.md` / `CLAUDE.md` reference:

> For macOS release work, read `APPLE_SIGNING_AND_NOTARIZATION.md` and follow its release gates. Implement and test release automation without accessing credentials or submitting artifacts unless the owner has explicitly authorized a release. Stop and report failed gates; never bypass macOS security.

## 11. Required release report

Return a concise report with:

```text
Project / version / build:
Source commit and dirty status:
Release host / toolchain:
Architectures / minimum macOS:
Build and test results:
Signing identity / Team ID / fingerprint:
Hardened Runtime / timestamp / entitlement review:
Nested signing verification:
Notarization submission ID and status:
Notary warnings and disposition:
Stapler validation:
Gatekeeper assessment:
Final artifact smoke test / clean-machine test:
Artifact path / size / SHA-256:
Evidence log paths:
Unresolved blockers / exceptions:
Release verdict: PASS / BLOCKED
Publication: NOT PUBLISHED unless separately authorized
```

Store sanitized evidence alongside release artifacts or in an approved evidence directory. Retain previous known-good releases according to project policy. Never report PASS merely because a build or submission completed.

## 12. Owner-only setup and recovery reference

Already completed on the Mac Studio; do not repeat unless needed.

```bash
# Owner runs interactively; never supply password on command line.
xcrun notarytool store-credentials APPLE_NOTARY \
  --apple-id '<owner-apple-id>' \
  --team-id 'M3NJQ46ZD5'
security find-identity -v -p codesigning
xcrun notarytool history --keychain-profile APPLE_NOTARY
```

Generate app-specific passwords at https://account.apple.com/ when necessary. Certificate portal: https://developer.apple.com/account/resources/certificates/list . Apple certificate authorities: https://www.apple.com/certificateauthority/ . The original setup required manual CSR issuance and installation of the Developer ID G2 intermediate. Initial account provisioning returned HTTP 403 until activation completed; do not treat that historical issue as a current failure.

Owner should export the Developer ID certificate **with its private key** as an encrypted `.p12` from Keychain Access, use a strong unique password, and keep the backup and password securely separated from repositories and agents. Backup completion has not been verified. Owner controls certificate rotation/revocation and renewal. If a key is compromised, stop signing and contact Apple Developer Support. Do not export keys as part of normal release automation.

## 13. References and maintenance

Official Apple references (consult for toolchain changes):

- [Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
- [Customizing the notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)
- [Apple Developer ID](https://developer.apple.com/developer-id/)
- [Apple Developer certificate authority](https://www.apple.com/certificateauthority/)
- [Apple Developer System Status](https://developer.apple.com/system-status/)
- Local authoritative CLI references: `man codesign`, `man spctl`, `xcrun notarytool --help`, `xcrun stapler --help`, `xcodebuild -help`.

Update this policy when certificates, owner authorization rules, Apple requirements or build tooling change. The reference ZIP script and project-specific recommendations have not been executed against every project; validate them in a disposable build before adopting them for production.
