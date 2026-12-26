import CryptoKit
import Darwin
import Foundation
import Security
import ServiceManagement

@MainActor
enum NetworkAccess {
    enum RouteMode: Equatable {
        case none, daemon, direct
    }

    static let service = SMAppService.daemon(plistName: "local.kontur.network.plist")
    private static let transport = NetworkLeaseTransport()
    static let preferDirectKey = "network.preferDirect"

    static let installationURL = URL(fileURLWithPath: "/Applications/Kontur.app")
    static let installedDaemonURL = URL(fileURLWithPath: "/Library/PrivilegedHelperTools/local.kontur.network")
    // Keep launchd registration separate from the retired SMAppService and the stable XPC endpoint.
    nonisolated static let daemonLabel = "local.kontur.routing"
    static let installedPlistURL = URL(fileURLWithPath: "/Library/LaunchDaemons/\(daemonLabel).plist")
    static var isInstalled: Bool { isCanonical(bundle: Bundle.main.bundleURL) }

    static var expectedDaemonSHA256: String? {
        if let embedded = EmbeddedNetworkDaemon.sha256,
           embedded.count == 64,
           embedded.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) {
            return embedded
        }
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "KonturNetworkDaemonSHA256") as? String,
              raw.count == 64,
              raw.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        return raw
    }

    static var currentAppCDHash: String? {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &info
        ) == errSecSuccess,
        let dict = info as? [String: Any],
        let unique = dict[kSecCodeInfoUnique as String] as? Data,
        unique.count == 20 else {
            return nil
        }
        return unique.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func verifyCurrentBundleIntegrity() -> Bool {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else { return false }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(staticCode, flags, nil) == errSecSuccess
    }

    static var hasPackagedService: Bool {
        FileManager.default.isExecutableFile(atPath: Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/KonturNetworkDaemon").path)
            && expectedDaemonSHA256 != nil
    }

    static var isHelperInstalledForCurrentBuild: Bool {
        guard hasPackagedService,
              let expectedCDHash = currentAppCDHash,
              let expectedSHA = expectedDaemonSHA256,
              FileManager.default.isExecutableFile(atPath: installedDaemonURL.path),
              let plistData = try? Data(contentsOf: installedPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              plist["Label"] as? String == daemonLabel,
              plist["RunAtLoad"] as? Bool == true,
              plist["MachServices"] as? [String: Bool] == [konturNetworkServiceName: true],
              let args = plist["ProgramArguments"] as? [String],
              args == [installedDaemonURL.path, expectedCDHash],
              let installedData = try? Data(contentsOf: installedDaemonURL) else {
            return false
        }
        let digest = SHA256.hash(data: installedData).map { String(format: "%02x", $0) }.joined()
        return digest == expectedSHA
    }

    private(set) static var legacyRetirementError: String?

    static func retireLegacyService() async {
        guard isInstalled else { return }
        if service.status == .enabled || service.status == .requiresApproval {
            do {
                try await service.unregister()
                legacyRetirementError = nil
            } catch let error as NSError {
                let serviceError = error.domain == "SMAppServiceErrorDomain" || error.domain == "kSMErrorDomainFramework"
                if serviceError && error.code == Int(kSMErrorJobNotFound) {
                    legacyRetirementError = nil
                } else {
                    legacyRetirementError = error.localizedDescription
                }
            }
        }
    }

    static func daemonPlist(cdhash: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>Label</key>
        \t<string>\(daemonLabel)</string>
        \t<key>MachServices</key>
        \t<dict>
        \t\t<key>local.kontur.network</key>
        \t\t<true/>
        \t</dict>
        \t<key>ProgramArguments</key>
        \t<array>
        \t\t<string>\(installedDaemonURL.path)</string>
        \t\t<string>\(cdhash)</string>
        \t</array>
        \t<key>RunAtLoad</key>
        \t<true/>
        </dict>
        </plist>
        """
    }

    static func isHelperLoaded() async -> Bool {
        await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            proc.arguments = ["print", "system/" + daemonLabel]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                return proc.terminationStatus == 0
            } catch {
                return false
            }
        }.value
    }

    static func isHelperReadyForCurrentBuild() async -> Bool {
        guard isHelperInstalledForCurrentBuild else { return false }
        return await isHelperLoaded()
    }

    private static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func installHelperScript(
        daemonSource: String,
        daemonDest: String,
        plistDest: String,
        expectedSHA: String,
        plistContent: String
    ) -> String {
        let quotedSource = shellSingleQuote(daemonSource)
        let quotedDest = shellSingleQuote(daemonDest)
        let quotedPlist = shellSingleQuote(plistDest)
        let plistBase64 = Data(plistContent.utf8).base64EncodedString()
        return """
        set -e
        /bin/mkdir -p /Library/PrivilegedHelperTools /Library/LaunchDaemons
        tmp_daemon="$(/usr/bin/mktemp /Library/PrivilegedHelperTools/.kontur.daemon.XXXXXX)"
        tmp_plist="$(/usr/bin/mktemp /Library/LaunchDaemons/.kontur.plist.XXXXXX)"
        saved=""
        trap '/bin/rm -f "$tmp_daemon" "$tmp_plist"; [ -z "$saved" ] || /bin/rm -rf "$saved"' EXIT
        /bin/cp -X \(quotedSource) "$tmp_daemon"
        /usr/bin/xattr -d com.apple.quarantine "$tmp_daemon" 2>/dev/null || true
        /usr/sbin/chown root:wheel "$tmp_daemon"
        /bin/chmod 700 "$tmp_daemon"
        actual_sha="$(/usr/bin/shasum -a 256 "$tmp_daemon" | /usr/bin/awk '{print $1}')"
        [ "$actual_sha" = "\(expectedSHA)" ]
        /usr/bin/codesign --verify --strict "$tmp_daemon"
        /bin/chmod 755 "$tmp_daemon"
        /usr/bin/printf '%s' '\(plistBase64)' | /usr/bin/base64 -d > "$tmp_plist"
        /usr/bin/plutil -lint "$tmp_plist" >/dev/null
        /usr/sbin/chown root:wheel "$tmp_plist"
        /bin/chmod 644 "$tmp_plist"
        saved="$(/usr/bin/mktemp -d /Library/PrivilegedHelperTools/.kontur.backup.XXXXXX)"
        daemon=\(quotedDest)
        plist=\(quotedPlist)
        legacy=/Library/LaunchDaemons/local.kontur.network.plist
        [ ! -f "$daemon" ] || /bin/cp -p "$daemon" "$saved/daemon"
        [ ! -f "$plist" ] || /bin/cp -p "$plist" "$saved/plist"
        old_loaded=0
        current_loaded=0
        /bin/launchctl print system/local.kontur.network >/dev/null 2>&1 && old_loaded=1
        /bin/launchctl print system/\(daemonLabel) >/dev/null 2>&1 && current_loaded=1
        rollback() {
            set +e
            /bin/launchctl bootout system/\(daemonLabel) 2>/dev/null
            if [ -f "$saved/daemon" ]; then /bin/mv -f "$saved/daemon" "$daemon"; else /bin/rm -f "$daemon"; fi
            if [ -f "$saved/plist" ]; then /bin/mv -f "$saved/plist" "$plist"; else /bin/rm -f "$plist"; fi
            [ "$old_loaded" = 0 ] || [ ! -f "$legacy" ] || /bin/launchctl bootstrap system "$legacy"
            [ "$current_loaded" = 0 ] || [ ! -f "$plist" ] || /bin/launchctl bootstrap system "$plist"
            /bin/rm -f "$tmp_daemon" "$tmp_plist"
            /bin/rm -rf "$saved"
        }
        trap rollback EXIT
        [ "$old_loaded" = 0 ] || /bin/launchctl bootout system/local.kontur.network 2>/dev/null || true
        [ "$current_loaded" = 0 ] || /bin/launchctl bootout system/\(daemonLabel) 2>/dev/null || true
        for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
            /bin/launchctl print system/local.kontur.network >/dev/null 2>&1 || /bin/launchctl print system/\(daemonLabel) >/dev/null 2>&1 || break
            /bin/sleep 0.2
        done
        /bin/mv -f "$tmp_daemon" "$daemon"
        /bin/mv -f "$tmp_plist" "$plist"
        /bin/launchctl enable system/\(daemonLabel) 2>/dev/null || true
        /bin/launchctl bootstrap system "$plist"
        /bin/launchctl print system/\(daemonLabel) >/dev/null
        /bin/rm -f "$legacy"
        trap - EXIT
        /bin/rm -rf "$saved"
        """
    }

    private nonisolated static func runAdminShell(_ shell: String, failureMessage: String) async throws {
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try proc.run()
                try? errPipe.fileHandleForWriting.close()
                let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                try? errPipe.fileHandleForReading.close()
                proc.waitUntilExit()
                if Task.isCancelled {
                    throw CancellationError()
                }
                if proc.terminationStatus != 0 {
                    if errText.contains("-128") || errText.lowercased().contains("cancel") {
                        throw SystemSOCKS.Failure("Authorization was canceled", "Авторизация отменена")
                    }
                    let detail = errText.trimmingCharacters(in: .whitespacesAndNewlines)
                        .replacingOccurrences(of: "\n", with: " ")
                    let suffix = detail.isEmpty ? "" : ": " + String(detail.prefix(180))
                    throw Failure(failureMessage + suffix)
                }
            }.value
        } onCancel: {
            if proc.isRunning { proc.terminate() }
        }
    }

    static func installPrivilegedHelper() async throws {
        guard isInstalled else {
            throw Failure(L10n.text("Move Kontur to Applications and open it from there", "Перемести Kontur в папку «Программы» и открой оттуда"))
        }
        guard hasPackagedService,
              let cdhash = currentAppCDHash,
              let expectedSHA = expectedDaemonSHA256 else {
            throw Failure(L10n.text("The bundled network helper is missing", "Встроенная сетевая служба отсутствует"))
        }
        let validBundle = await Task.detached(priority: .userInitiated) {
            verifyCurrentBundleIntegrity()
        }.value
        guard validBundle else {
            throw Failure(L10n.text("Kontur’s signature could not be verified. Reinstall Kontur from a fresh download.", "Подпись Kontur не прошла проверку. Переустанови Kontur из свежей сборки."))
        }
        let daemonSource = installationURL.appendingPathComponent("Contents/Helpers/KonturNetworkDaemon").path
        let daemonDest = installedDaemonURL.path
        let plistDest = installedPlistURL.path
        let plistContent = daemonPlist(cdhash: cdhash)
        let shell = installHelperScript(
            daemonSource: daemonSource,
            daemonDest: daemonDest,
            plistDest: plistDest,
            expectedSHA: expectedSHA,
            plistContent: plistContent
        )
        try await runAdminShell(
            shell,
            failureMessage: L10n.text("Could not install the Kontur network service", "Не удалось установить сетевую службу Kontur")
        )
        resetDaemonFallback()
    }

    static func uninstallPrivilegedHelper() async throws {
        let daemonDest = shellSingleQuote(installedDaemonURL.path)
        let plistDest = shellSingleQuote(installedPlistURL.path)
        let shell = [
            "/bin/launchctl bootout system/local.kontur.network 2>/dev/null || true",
            "/bin/launchctl bootout system/\(daemonLabel) 2>/dev/null || true",
            "/bin/rm -rf /Library/LaunchDaemons/local.kontur.network.plist \(plistDest) \(daemonDest) /Library/Preferences/local.kontur.network.plist /Library/PrivilegedHelperTools/.kontur.backup.*",
        ].joined(separator: " && ")
        try await runAdminShell(
            shell,
            failureMessage: L10n.text("Could not remove the Kontur network service", "Не удалось удалить сетевую службу Kontur")
        )
        await retireLegacyService()
    }

    private(set) static var activeMode: RouteMode = .none

    static func adoptDirectRoute() {
        activeMode = .direct
    }

    private static var daemonRetryAfter: ContinuousClock.Instant?
    static var daemonBrokenForBuild: Bool {
        guard let daemonRetryAfter else { return false }
        return .now < daemonRetryAfter
    }

    static var prefersDirectMode: Bool {
        !hasPackagedService || UserDefaults.standard.bool(forKey: preferDirectKey)
    }

    static var usingDirectMode: Bool {
        !isHelperInstalledForCurrentBuild || daemonBrokenForBuild || activeMode == .direct || UserDefaults.standard.bool(forKey: preferDirectKey)
    }

    static func markDaemonUnavailable() {
        markDaemonBroken()
    }

    private static func markDaemonBroken() {
        daemonRetryAfter = .now + .seconds(30)
    }

    static func resetDaemonFallback() {
        daemonRetryAfter = nil
        UserDefaults.standard.removeObject(forKey: "network.daemonBrokenFingerprint")
        UserDefaults.standard.removeObject(forKey: preferDirectKey)
    }

    static func isCanonical(bundle: URL) -> Bool {
        bundle.standardizedFileURL.resolvingSymlinksInPath().path == installationURL.path
    }

    static func register() throws {
        guard hasPackagedService else { throw Failure(L10n.text("This build uses direct macOS authorization", "Эта сборка использует прямое разрешение macOS")) }
        guard isInstalled else { throw Failure(L10n.text("Move Kontur to Applications and open it from there", "Перемести Kontur в папку «Программы» и открой оттуда")) }
        try service.register()
    }

    static func requireApproval() throws {
        guard isInstalled, service.status == .enabled else {
            throw Failure(L10n.text("Approve the network service in Kontur settings", "Разреши сетевую службу в настройках Kontur"))
        }
    }

    static func enable(
        port: Int,
        allowInteraction: Bool = false,
        allowHelperInstall: Bool = true,
        disconnected: @escaping @Sendable () -> Void
    ) async throws {
        guard isInstalled else {
            throw Failure(L10n.text("Move Kontur to Applications and open it from there", "Перемести Kontur в папку «Программы» и открой оттуда"))
        }
        if SystemSOCKS.isVPNPrimary() {
            throw Failure(L10n.text("A VPN is active — disconnect it before enabling Zapret", "Активен VPN — отключи его перед запуском Zapret"))
        }
        if !hasPackagedService {
            try await Task.detached(priority: .userInitiated) {
                try SystemSOCKS.enable(port: port, allowInteraction: allowInteraction)
            }.value
            activeMode = .direct
            return
        }

        if isHelperInstalledForCurrentBuild && !SystemSOCKS.hasBackup {
            UserDefaults.standard.removeObject(forKey: preferDirectKey)
        }
        var preferDirect = UserDefaults.standard.bool(forKey: preferDirectKey)
        let helperReady = await isHelperReadyForCurrentBuild()
        if !helperReady && allowInteraction && allowHelperInstall && !preferDirect && !daemonBrokenForBuild {
            do {
                try await installPrivilegedHelper()
                preferDirect = false
            } catch let error as SystemSOCKS.Failure {
                throw error
            } catch {
                markDaemonBroken()
            }
        }
        let usedDaemon = try await enableWithFallback(
            tryDaemon: {
                guard !preferDirect, !daemonBrokenForBuild, allowHelperInstall || helperReady, isHelperInstalledForCurrentBuild else {
                    throw Failure(L10n.text("The Kontur network service did not respond", "Сетевая служба Kontur не ответила"))
                }
                do {
                    try await transport.enable(port: port, disconnected: disconnected)
                } catch {
                    if isDaemonInfrastructureFailure(error) { markDaemonBroken() }
                    throw error
                }
            },
            enableDirect: {
                try await Task.detached(priority: .userInitiated) {
                    try SystemSOCKS.enable(port: port, allowInteraction: allowInteraction)
                }.value
            },
            isDaemonFailure: isDaemonInfrastructureFailure
        )
        activeMode = usedDaemon ? .daemon : .direct
        if usedDaemon {
            SystemSOCKS.clearUserBackupRecord()
        }
    }

    static func enableWithFallback(
        tryDaemon: () async throws -> Void,
        enableDirect: () async throws -> Void,
        isDaemonFailure: (Error) -> Bool = isDaemonInfrastructureFailure
    ) async throws -> Bool {
        do {
            try await tryDaemon()
            return true
        } catch {
            guard isDaemonFailure(error) else { throw error }
            try await enableDirect()
            return false
        }
    }

    static func restore(ports: Set<Int> = [], services: [String] = [], allowInteraction: Bool = false) async throws {
        let mode = activeMode
        if mode == .daemon {
            do {
                let restoredViaDaemon = try await transport.restore()
                activeMode = .none
                if !restoredViaDaemon && allowInteraction && !ports.isEmpty {
                    try await Task.detached(priority: .userInitiated) {
                        let ownRoutePresent = ports.contains {
                            SystemSOCKS.isActive(port: $0)
                                || SystemSOCKS.isConfiguredInPreferences(port: $0, services: services)
                        }
                        if ownRoutePresent {
                            try SystemSOCKS.forceResetStaleBackup(ports: ports, services: services, allowInteraction: true)
                        }
                    }.value
                }
            } catch {
                activeMode = .none
                if allowInteraction && !ports.isEmpty {
                    try await Task.detached(priority: .userInitiated) {
                        try SystemSOCKS.forceResetStaleBackup(ports: ports, services: services, allowInteraction: true)
                    }.value
                } else {
                    throw error
                }
            }
        } else if mode == .direct || SystemSOCKS.hasBackup {
            try await Task.detached(priority: .userInitiated) {
                try SystemSOCKS.restore(allowInteraction: allowInteraction)
            }.value
            activeMode = .none
        } else if allowInteraction && !ports.isEmpty {
            try await Task.detached(priority: .userInitiated) {
                let ownRoutePresent = ports.contains {
                    SystemSOCKS.isActive(port: $0)
                        || SystemSOCKS.isConfiguredInPreferences(port: $0, services: services)
                }
                if ownRoutePresent {
                    try SystemSOCKS.forceResetStaleBackup(ports: ports, services: services, allowInteraction: true)
                }
            }.value
            activeMode = .none
        } else {
            activeMode = .none
        }
    }

    nonisolated static func isDaemonInfrastructureFailure(_ error: Error) -> Bool {
        let message = error.localizedDescription
        let infrastructureMessages = [
            "Сетевая служба Kontur не ответила",
            "The Kontur network service did not respond",
            "Сетевой клиент отключился",
            "The network client disconnected",
            "Сетевая служба недоступна",
            "The network service is unavailable",
            "Сетевая служба Kontur вернула неожиданный ответ",
            "The Kontur network service returned an unexpected response",
            "Связь с сетевой службой потеряна",
            "Lost connection to the network service",
        ]
        if infrastructureMessages.contains(message) { return true }
        let prefixes = [
            "Нет связи с сетевой службой Kontur: ",
            "Could not connect to the Kontur network service: ",
        ]
        return prefixes.contains { message.hasPrefix($0) }
    }

    static func waitForRouteRelease(
        active: () -> Bool, listenerRunning: () -> Bool, onPending: () -> Void,
        graceChecks: Int = 0, maxWaits: Int? = nil,
        pause: () async -> Void = {
            // Route cleanup must continue after the supervisor was cancelled.
            await Task { try? await Task.sleep(for: .milliseconds(250)) }.value
        }
    ) async -> Bool {
        var waits = 0
        var notified = false
        while active(), listenerRunning() {
            if let maxWaits, waits >= maxWaits { break }
            if !notified, waits >= graceChecks {
                notified = true
                onPending()
            }
            await pause()
            waits += 1
        }
        return !active()
    }

    nonisolated static func localizedHelperError(_ helperMessage: String) -> String {
        switch helperMessage {
        case "Недопустимый порт SOCKS5":
            return L10n.text("Invalid SOCKS5 port", "Недопустимый порт SOCKS5")
        case "Системный прокси уже управляется другой копией Контура":
            return L10n.text("Another copy of Kontur already controls the system proxy", "Системный прокси уже управляется другой копией Kontur")
        case "Network client disconnected":
            return L10n.text("The network client disconnected", "Сетевой клиент отключился")
        case "Не удалось сохранить прежние настройки сети":
            return L10n.text("Could not save the previous network settings", "Не удалось сохранить прежние настройки сети")
        case "Прежние настройки сети ещё не восстановлены":
            return L10n.text("The previous network settings have not been restored yet", "Прежние настройки сети ещё не восстановлены")
        case "Сохранённые настройки сети повреждены":
            return L10n.text("The saved network settings are corrupted", "Сохранённые настройки сети повреждены")
        case "Сетевая служба недоступна":
            return L10n.text("The network service is unavailable", "Сетевая служба недоступна")
        case "Нет активной сетевой службы macOS":
            return L10n.text("No active macOS network service", "Нет активной сетевой службы macOS")
        case "В активной сети уже настроен системный прокси":
            return L10n.text("The active network already has a system proxy", "В активной сети уже настроен системный прокси")
        case "Активен VPN — отключи его перед запуском Zapret":
            return L10n.text("A VPN is active — disconnect it before enabling Zapret", "Активен VPN — отключи его перед запуском Zapret")
        case "macOS не выдала разрешение на изменение прокси":
            return L10n.text("macOS did not grant permission to change proxy settings", "macOS не выдала разрешение на изменение прокси")
        case "Авторизация отменена":
            return L10n.text("Authorization was canceled", "Авторизация отменена")
        case "Не удалось открыть настройки сети macOS":
            return L10n.text("Could not open macOS network settings", "Не удалось открыть настройки сети macOS")
        case "Не найдены настройки прокси выбранной сети":
            return L10n.text("Could not find proxy settings for the selected network", "Не найдены настройки прокси выбранной сети")
        case "Не удалось применить настройки сети":
            return L10n.text("Could not apply the network settings", "Не удалось применить настройки сети")
        case "macOS не применила настройки прокси":
            return L10n.text("macOS did not apply the proxy settings", "macOS не применила настройки прокси")
        default:
            let prefix = "Нет связи с сетевой службой Контура: "
            if helperMessage.hasPrefix(prefix) {
                let details = helperMessage.dropFirst(prefix.count)
                return L10n.text("Could not connect to the Kontur network service: ",
                                 "Нет связи с сетевой службой Kontur: ") + details
            }
            return L10n.text("The Kontur network service returned an unexpected response",
                             "Сетевая служба Kontur вернула неожиданный ответ")
        }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}

private final class DisconnectBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: @Sendable () -> Void
    private var armed = false
    private var pendingFire = false
    private var expectedClose = false

    init(_ handler: @escaping @Sendable () -> Void) {
        self.handler = handler
    }

    func replaceHandlerIfActive(_ handler: @escaping @Sendable () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard armed, !expectedClose, !pendingFire else { return false }
        self.handler = handler
        return true
    }

    func arm() {
        lock.lock()
        guard !expectedClose else {
            lock.unlock()
            return
        }
        armed = true
        let shouldFire = pendingFire
        let callback = handler
        if shouldFire { expectedClose = true }
        lock.unlock()
        if shouldFire { callback() }
    }

    func markExpectedClose() {
        lock.lock()
        expectedClose = true
        pendingFire = false
        lock.unlock()
    }

    func fireIfUnexpected() {
        lock.lock()
        guard !expectedClose else {
            lock.unlock()
            return
        }
        if !armed {
            pendingFire = true
            lock.unlock()
            return
        }
        let callback = handler
        expectedClose = true
        lock.unlock()
        callback()
    }
}

private final class XPCOnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func succeed() {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume()
    }

    func fail(_ error: Error) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}

// Direct XPC transport owned by the Kontur app binary itself (no standalone CLI client).
actor NetworkLeaseTransport {
    private struct ActiveLease {
        let id: UUID
        let connection: NSXPCConnection
        let port: Int
        let onDisconnect: DisconnectBox
    }

    private var lease: ActiveLease?
    private var inFlightRestore: (id: UUID, task: Task<Void, Error>)?

    func enable(port: Int, disconnected: @escaping @Sendable () -> Void = {}) async throws {
        while let pending = inFlightRestore {
            _ = try? await pending.task.value
        }
        if let lease {
            if lease.port == port && lease.onDisconnect.replaceHandlerIfActive(disconnected) {
                return
            }
            try await restore()
        }
        clearLease()

        let leaseID = UUID()
        let connection = NSXPCConnection(machServiceName: konturNetworkServiceName, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: KonturNetworkService.self)
        let disconnectBox = DisconnectBox(disconnected)
        connection.invalidationHandler = { [weak self] in
            disconnectBox.fireIfUnexpected()
            Task { await self?.dropIfMatching(leaseID) }
        }
        connection.interruptionHandler = { [weak self] in
            disconnectBox.fireIfUnexpected()
            Task { await self?.dropIfMatching(leaseID) }
        }
        connection.resume()
        lease = ActiveLease(id: leaseID, connection: connection, port: port, onDisconnect: disconnectBox)

        do {
            try await callXPC(connection: connection, timeout: .seconds(6)) { proxy, finish in
                proxy.enable(port) { problem in
                    finish(problem)
                }
            }
            guard lease?.id == leaseID else {
                disconnectBox.markExpectedClose()
                if inFlightRestore?.id != leaseID {
                    connection.invalidate()
                }
                throw NetworkAccess.Failure(L10n.text(
                    "Lost connection to the network service",
                    "Связь с сетевой службой потеряна"
                ))
            }
            disconnectBox.arm()
        } catch {
            disconnectBox.markExpectedClose()
            if inFlightRestore?.id != leaseID {
                connection.invalidate()
            }
            clearLease(matching: leaseID)
            throw error
        }
    }

    @discardableResult
    func restore() async throws -> Bool {
        if let pending = inFlightRestore {
            try await pending.task.value
            return true
        }
        guard let current = lease else { return false }
        lease = nil
        current.onDisconnect.markExpectedClose()
        let task = Task<Void, Error> {
            defer {
                current.connection.invalidate()
                if self.inFlightRestore?.id == current.id {
                    self.inFlightRestore = nil
                }
            }
            try await self.callXPC(connection: current.connection, timeout: .seconds(6)) { proxy, finish in
                proxy.restore { problem in
                    finish(problem)
                }
            }
        }
        inFlightRestore = (current.id, task)
        try await task.value
        return true
    }

    private func dropIfMatching(_ id: UUID) {
        guard let current = lease, current.id == id else { return }
        lease = nil
        current.connection.invalidate()
    }

    private func clearLease(matching id: UUID? = nil) {
        guard let current = lease else { return }
        if let id, current.id != id { return }
        lease = nil
        current.onDisconnect.markExpectedClose()
        current.connection.invalidate()
    }

    private func callXPC(
        connection: NSXPCConnection,
        timeout: Duration,
        _ invoke: @escaping @Sendable (KonturNetworkService, @escaping @Sendable (String?) -> Void) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = XPCOnceGate(continuation)
            let timer = Task.detached {
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                gate.fail(NetworkAccess.Failure(L10n.text(
                    "The Kontur network service did not respond",
                    "Сетевая служба Kontur не ответила"
                )))
            }
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                gate.fail(NetworkAccess.Failure(L10n.text(
                    "Could not connect to the Kontur network service: ",
                    "Нет связи с сетевой службой Kontur: "
                ) + error.localizedDescription))
                timer.cancel()
            } as? KonturNetworkService
            guard let proxy else {
                gate.fail(NetworkAccess.Failure(L10n.text(
                    "The network service is unavailable",
                    "Сетевая служба недоступна"
                )))
                timer.cancel()
                return
            }
            invoke(proxy) { problem in
                if let problem {
                    gate.fail(NetworkAccess.Failure(NetworkAccess.localizedHelperError(problem)))
                } else {
                    gate.succeed()
                }
                timer.cancel()
            }
        }
    }
}
