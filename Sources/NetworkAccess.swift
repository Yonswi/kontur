import Darwin
import Foundation
import ServiceManagement

@MainActor
enum NetworkAccess {
    enum RouteMode: Equatable {
        case none, daemon, direct
    }

    static let service = SMAppService.daemon(plistName: "local.kontur.network.plist")
    private static let transport = NetworkLeaseTransport()
    private static let daemonBrokenFingerprintKey = "network.daemonBrokenFingerprint"
    static let preferDirectKey = "network.preferDirect"

    static let installationURL = URL(fileURLWithPath: "/Applications/Kontur.app")
    static var isInstalled: Bool { isCanonical(bundle: Bundle.main.bundleURL) }
    static var hasPackagedService: Bool {
        FileManager.default.isExecutableFile(atPath: Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/KonturNetworkDaemon").path)
    }

    private(set) static var legacyRetirementError: String?

    static func retireLegacyService() async {
        guard isInstalled, !hasPackagedService else { return }
        do {
            try await service.unregister()
            legacyRetirementError = nil
        } catch let error as NSError {
            // The Swift constant for the modern domain was added after macOS 13.
            let serviceError = error.domain == "SMAppServiceErrorDomain" || error.domain == "kSMErrorDomainFramework"
            if serviceError && error.code == Int(kSMErrorJobNotFound) {
                legacyRetirementError = nil
            } else {
                legacyRetirementError = L10n.text("Could not remove the previous network service: ",
                                                  "Не удалось удалить прежнюю сетевую службу: ") + error.localizedDescription
            }
        }
    }

    private(set) static var activeMode: RouteMode = .none
    private static var daemonBrokenInMemory = false
    static var daemonBrokenForBuild: Bool {
        if daemonBrokenInMemory { return true }
        guard let currentFP = currentDaemonFingerprint() else { return false }
        return UserDefaults.standard.string(forKey: daemonBrokenFingerprintKey) == currentFP
    }
    static var usingDirectMode: Bool {
        !hasPackagedService || daemonBrokenForBuild || activeMode == .direct || UserDefaults.standard.bool(forKey: preferDirectKey)
    }

    private static func markDaemonBroken() {
        daemonBrokenInMemory = true
        if let currentFP = currentDaemonFingerprint() {
            UserDefaults.standard.set(currentFP, forKey: daemonBrokenFingerprintKey)
        }
    }

    static func resetDaemonFallback() {
        daemonBrokenInMemory = false
        UserDefaults.standard.removeObject(forKey: daemonBrokenFingerprintKey)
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

    static func enable(port: Int, allowInteraction: Bool = false, disconnected: @escaping @Sendable () -> Void) async throws {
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

        if !allowInteraction && service.status == .enabled && !SystemSOCKS.hasBackup {
            UserDefaults.standard.removeObject(forKey: preferDirectKey)
        }
        let preferDirect = UserDefaults.standard.bool(forKey: preferDirectKey)
        let usedDaemon = try await enableWithFallback(
            tryDaemon: {
                guard !preferDirect, !daemonBrokenForBuild, service.status == .enabled else {
                    throw Failure(L10n.text("The Kontur network service did not respond", "Сетевая служба Kontur не ответила"))
                }
                let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/KonturNetworkClient")
                do {
                    try await transport.enable(port: port, executable: executable, disconnected: disconnected)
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

    static func restore(allowInteraction: Bool = false) async throws {
        let mode = activeMode
        if mode == .daemon {
            try await transport.restore()
            activeMode = .none
        } else if mode == .direct || SystemSOCKS.hasBackup {
            try await Task.detached(priority: .userInitiated) {
                try SystemSOCKS.restore(allowInteraction: allowInteraction)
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

    private static func currentDaemonFingerprint() -> String? {
        let daemonURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/KonturNetworkDaemon")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: daemonURL.path),
              let size = attrs[.size] as? NSNumber else { return nil }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(build):\(size.intValue):\(Int(mtime))"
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

    nonisolated static func expect(_ expected: String, from output: FileHandle,
                       timeout: Duration = .seconds(3)) throws {
        let deadline = ContinuousClock.now + timeout
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 512)
        while response.count < 4096 && ContinuousClock.now < deadline {
            var descriptor = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let result = poll(&descriptor, 1, 50)
            if result < 0 {
                if errno == EINTR { continue }
                break
            }
            guard result > 0 else { continue }
            // The helper keeps stdout open after READY while it waits for a restore request.
            let capacity = min(buffer.count, 4096 - response.count)
            let count = buffer.withUnsafeMutableBytes {
                Darwin.read(descriptor.fd, $0.baseAddress, capacity)
            }
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count > 0 else { break }
            response.append(contentsOf: buffer.prefix(count))
            if response.contains(10) { break }
        }
        let line = String(decoding: response.prefix { $0 != 10 }, as: UTF8.self)
        guard response.contains(10) else {
            throw Failure(L10n.text("The Kontur network service did not respond", "Сетевая служба Kontur не ответила"))
        }
        guard line == expected else { throw Failure(localizedHelperError(line)) }
    }

    nonisolated private static func localizedHelperError(_ helperMessage: String) -> String {
        // These responses also come from helpers installed by earlier versions of Kontur.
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


// The pipe is owned by one worker, and no wait on it runs on the AppKit thread.
actor NetworkLeaseTransport {
    private var lease: (job: Process, input: FileHandle, output: FileHandle, port: Int)?

    func enable(port: Int, executable: URL, disconnected: @escaping @Sendable () -> Void = {}) throws {
        if let lease, lease.job.isRunning {
            guard lease.port == port else {
                throw NetworkAccess.Failure(L10n.text("The network service is using a different port",
                                                      "Сетевая служба использует другой порт"))
            }
            return
        }
        clearLease(terminate: false)
        let job = Process()
        let input = Pipe()
        let output = Pipe()
        job.executableURL = executable
        job.arguments = [String(port)]
        job.environment = ["PATH": "/usr/bin:/bin"]
        job.standardInput = input
        job.standardOutput = output
        job.standardError = FileHandle.nullDevice
        job.terminationHandler = { _ in disconnected() }
        do {
            try job.run()
        } catch {
            try? input.fileHandleForReading.close()
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            try? output.fileHandleForWriting.close()
            throw error
        }
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        lease = (job, input.fileHandleForWriting, output.fileHandleForReading, port)
        do {
            try NetworkAccess.expect("READY", from: output.fileHandleForReading)
        } catch {
            clearLease(terminate: true)
            throw error
        }
    }

    func restore() throws {
        guard let current = lease else { return }
        do {
            try current.input.write(contentsOf: Data([10]))
        } catch {
            clearLease(terminate: true)
            throw NetworkAccess.Failure(L10n.text("Lost connection to the network service", "Связь с сетевой службой потеряна"))
        }
        do {
            try NetworkAccess.expect("RESTORED", from: current.output)
            clearLease(terminate: false)
        } catch {
            // Disconnect so the daemon can recover even if its reply was lost.
            clearLease(terminate: true)
            throw error
        }
    }

    private func clearLease(terminate: Bool) {
        guard let current = lease else { return }
        lease = nil
        if terminate && current.job.isRunning { current.job.terminate() }
        try? current.input.close()
        try? current.output.close()
    }
}
