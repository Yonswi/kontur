# Kontur 0.6.1 Release Status

Kontur targets Apple Silicon (`arm64`) and macOS 13 or later. Local builds and source releases are signed ad hoc, which preserves integrity checks without supplying an Apple Developer ID or notarization ticket. See [PUBLISH.md](PUBLISH.md) before sharing a binary DMG on GitHub.

## Verification Summary (0.6.1)

During `Scripts/build.sh` and release verification, Kontur executes:

1. **Swift 6 strict compilation** targeting `arm64-apple-macosx13.0` for Kontur, `KonturNetworkClient`, `KonturNetworkDaemon`, and all bundled tools.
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
