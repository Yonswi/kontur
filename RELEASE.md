# Kontur release verification

Kontur targets Apple Silicon (`arm64`) and macOS 13 or later. Local builds and source releases are signed ad hoc, which preserves integrity checks without supplying an Apple Developer ID or notarization ticket. See [PUBLISH.md](PUBLISH.md) before sharing a binary DMG on GitHub.

## Verification summary

During `Scripts/build.sh` and release verification, Kontur executes:

1. **Swift 6 strict compilation** targeting `arm64-apple-macosx13.0` for Kontur, `KonturUpdater`, `KonturNetworkDaemon`, and all bundled tools.
2. **`test-tg-policy.py`**: TLS certificate hostname validation and strict no-HTTP-downgrade enforcement inside TG WS Proxy.
3. **`test-network-approval`**: Helper protocol (`READY`/`RESTORED`), non-blocking transport leases, automatic daemon-to-Direct-Mode failover, route teardown grace timing, approval state machine, and `ProxySwitchButton` UI geometry invariants (`11 / 20 / 29`).
4. **`test-routing-recovery`**: Network daemon lease ownership, crash/disconnect exponential backoff, and partial-apply recovery.
5. **`test-language`**: System, manual Russian/English overrides, and fallback resolution.
6. **`test-telegram-security`**: Atomic `0600` secret creation, symlink defense, and verified Telegram Desktop deep-link filtering.
7. **`test-auto-repair`**: Full root-cause priority analysis across offline/VPN/proxy/backup/port/key/service/runtime scenarios, `lsof`/`ps`/`scutil` parser accuracy (excluding live watcher children & probes), safe symlink-resistant `telegram.key` regeneration, and live loopback TCP socket contention checks.
8. **`test-app-installation`** & **`smoke-proxies.py`**: Atomic `/Applications/Kontur.app` installation/update validation, strict nested `codesign`, and live `tpws` + TG proxy startup/teardown tests.

## Security & Operational Notes

| Area | Details & Limitations |
| --- | --- |
| Source artifact | `Scripts/package-public-source.sh` creates a clean allowlisted zip excluding `.DS_Store`, `dist/`, `AGENTS.md`, tool directories, binary files, absolute home paths, symlinks, and any `gitleaks` findings. |
| Network control | Works automatically with either approved `SMAppService` helper or Touch ID Direct Mode (`SCPreferencesCreateWithAuthorization`). |
| Auto-Repair actions | Never kills root/system processes (e.g. third-party VPN daemons) or unknown apps silently. Only orphaned Kontur processes belonging to the current UID are cleaned automatically; user-owned third-party processes holding a busy port require an explicit confirmation button. |
| Active Spaces | Auxiliary windows (`Auto-Repair`, `Zapret Setup`, `Settings`) request `.moveToActiveSpace` before app activation. Verified with the DMG copy that Auto-Repair, left open on Desktop 2, appears on Desktop 1 when reopened from its menu there. |
| DMG integrity | Packaging verifies the image checksum and the strict nested signature of `Kontur.app` on the mounted image before writing the release file. |
| Distribution gate | Ad hoc DMG releases require **System Settings → Privacy & Security → Open Anyway** on other Macs unless notarized with an Apple Developer ID certificate. |

## Automatic updates

The installed app checks the latest stable release in `Yonswi/kontur` at startup
and every 24 hours while automatic updates are enabled. Settings also supports a
manual check and install. The release description appears in the menu bar popover
after a successful restart.

The publisher's public key lives in `Scripts/update-public-key.txt`. The first
update-capable version must be installed via the DMG.

1. Bump the marketing version and the integer build number. Push the commit
   with the subject `Release Kontur <version>` to `main`. CI builds and tests
   the app, then uploads the release files as an Actions artifact.
2. Get the exact `Kontur-update.json` bytes from that artifact or decode the
   base64 manifest printed by the successful build. Compile the macOS signer
   with `swiftc Scripts/sign-update.swift -o sign-update`. Confirm that
   `./sign-update public` matches the committed public key, then run
   `./sign-update sign Kontur-update.json Kontur-update.sig` and confirm
   the macOS authorization prompt.
3. Commit `Scripts/update-release.json` with `version` (without a leading
   `v`), `run` (the successful build run ID), `commit` (the full build
   commit SHA), and `signature` (the base64 DER signature). Push it with the
   subject `Publish signed Kontur <version>`. CI verifies the manifest and
   checksums before publishing over GitHub Releases.
4. Verify the public release and update assets. The release description and the published
   `Kontur-update-notes.md` asset must match the UTF-8 bytes authenticated by
   the manifest. The signed manifest also covers the DMG and source ZIP.
   The app reads release assets directly from GitHub Releases.

The signer keeps the raw P-256 key inside Secure Enclave. The local Keychain
stores only a device-bound encrypted reference. The signing machine is
required for future releases using this public key. GitHub only receives the
public key and signatures.

Release and candidate builds fetch the pinned Python archive and wheels directly.
Use Python 3.12 with pip for the build. Both wheel archives and the files selected
for distribution are checked against SHA-256 manifests. For an offline build,
point `KONTUR_TG_PYTHON_ROOT` and `KONTUR_TG_WHEEL_TREE` at verified, unmodified
Python and wheel trees. Installed apps contain compacted binaries and cannot
serve as that cache. The build checks both OpenSSL versions before packaging.

The scheduled GitHub Actions workflow checks the upstream releases for Zapret
and TG WS Proxy and runs the normal macOS build against newer candidates.
Review the candidate source changes and patch results before promoting its
vendor files and checksums, updating `Scripts/component-versions.sh` and the
third-party notices, and signing a Kontur release.
