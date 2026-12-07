import AppKit
import Darwin
import ServiceManagement
import SwiftUI

@MainActor
final class Engine: ObservableObject, Identifiable {
    enum State: Equatable {
        case off, starting, running, stopping, failed(String)
        var label: String {
            switch self {
            case .off: L10n.text("Off", "Выключен")
            case .starting: L10n.text("Starting…", "Запускается…")
            case .running: L10n.text("Running", "Работает")
            case .stopping: L10n.text("Stopping…", "Останавливается…")
            case .failed(let message): message
            }
        }
    }

    enum Kind: String, CaseIterable {
        case zapret, telegram
        var name: String { self == .zapret ? "Zapret" : "TG WS Proxy" }
        var icon: String { self == .zapret ? "network" : "paperplane" }
        var protocolName: String { self == .zapret ? "SOCKS5" : "MTProto" }
        var defaultPort: Int { self == .zapret ? 10880 : 11443 }
    }

    let version: String
    let kind: Kind
    nonisolated var id: String { kind.rawValue }
    @Published private(set) var state: State = .off
    @Published private(set) var requested = false
    @Published private(set) var waitingForApproval = false
    @Published private(set) var needsInstallation = false
    @Published private(set) var needsNetworkAuthorization = false
    @Published private(set) var vpnActive = false
    @Published private var currentProfile: ProxyProfile?
    var route: String { currentProfile?.name ?? "" }
    var shortRoute: String { currentProfile?.shortName ?? "" }
    @Published private(set) var selecting = false
    @Published private(set) var systemRouteReady = false
    @Published private(set) var checkResult: ProxyCheck.Result?
    @Published private(set) var checkDetail = ""
    @Published private(set) var journal: [String] = []
    @Published var port: String {
        didSet { UserDefaults.standard.set(port, forKey: id + ".port") }
    }
    @Published var autostart: Bool {
        didSet { UserDefaults.standard.set(autostart, forKey: id + ".auto") }
    }
    private var healthDelay: Task<Void, Never>?
    private var approvalTask: Task<Void, Never>?
    private var supervisor: Task<Void, Never>?
    private var process: Process?
    private var control: Pipe?
    private var secret: String?
    private var stopReason: String?
    private var routeSession: UUID?
    private var restoringNetwork = false
    private var forceNextProfile = false
    private var allowRestoreInteraction = false
    private var isSleeping = false
    private var wakeGraceUntil: ContinuousClock.Instant?
    private var vpnObserver: SystemSOCKS.ProxyRouteObserver?
    private var holdingRoute = false
    private(set) var lastRoutedPort: Int?
    let resources: URL
    let launcher: URL
    private static let lastProfileKey = "zapret.lastWorkingProfile"

    init(_ kind: Kind, resources: URL, launcher: URL) {
        self.kind = kind
        self.resources = resources
        self.launcher = launcher
        port = UserDefaults.standard.string(forKey: kind.rawValue + ".port") ?? String(kind.defaultPort)
        autostart = UserDefaults.standard.bool(forKey: kind.rawValue + ".auto")
        version = (try? String(contentsOf: resources.appendingPathComponent(kind.rawValue + ".version"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? L10n.text("Component missing", "Нет компонента")
        if kind == .telegram,
           UserDefaults.standard.object(forKey: "telegram.setupOfferedPort") == nil,
           (try? TelegramSecret.existing()) != nil {
            UserDefaults.standard.set(port, forKey: "telegram.setupOfferedPort")
        }
        if kind == .zapret {
            vpnActive = SystemSOCKS.isVPNPrimary()
            vpnObserver = SystemSOCKS.ProxyRouteObserver { [weak self] in
                let active = SystemSOCKS.isVPNPrimary()
                Task { @MainActor in self?.updateVPNState(active) }
            }
        }
    }

    private func updateVPNState(_ active: Bool) {
        guard kind == .zapret else { return }
        if vpnActive != active {
            vpnActive = active
        }
        if active {
            if requested || busy {
                stop()
            } else if case .failed = state {
                state = .off
            }
        } else {
            if case .failed(let message) = state, message.localizedCaseInsensitiveContains("vpn") {
                state = .off
            }
        }
    }

    var busy: Bool { process != nil || supervisor != nil || approvalTask != nil || restoringNetwork }
    var runningPID: pid_t? { process?.isRunning == true ? process?.processIdentifier : nil }
    var needsAttention: Bool { issueSignature != nil }
    var issueSignature: String? {
        if waitingForApproval { return "\(id):approval" }
        if needsInstallation { return "\(id):install" }
        if case .failed(let message) = state { return "\(id):failed:\(message)" }
        if state == .running && !selecting, let checkResult, !checkResult.passed {
            return "\(id):degraded:\(checkResult.unavailable.joined(separator: ","))"
        }
        return nil
    }
    var proxyLink: URL? {
        guard kind == .telegram, state == .running, let secret else { return nil }
        return URL(string: "tg://proxy?server=127.0.0.1&port=\(port)&secret=dd\(secret)")
    }

    func markTelegramSetupOffered() {
        if kind == .telegram { UserDefaults.standard.set(port, forKey: "telegram.setupOfferedPort") }
    }

    func clearTelegramSetupOffered() {
        if kind == .telegram { UserDefaults.standard.removeObject(forKey: "telegram.setupOfferedPort") }
    }

    func resetSavedZapretProfile() {
        if kind == .zapret { UserDefaults.standard.removeObject(forKey: Self.lastProfileKey) }
    }

    func clearFailureState() {
        if case .failed = state, !busy {
            state = .off
        }
    }

    func appendRepairNote(_ message: String) {
        record(L10n.text("Auto-repair: ", "Автопочинка: ") + message)
    }

    func switchProfile() {
        guard kind == .zapret, requested, state == .running, !selecting else { return }
        forceNextProfile = true
        healthDelay?.cancel()
    }

    func recheckNow() {
        guard requested, state == .running, !selecting else { return }
        healthDelay?.cancel()
    }

    func handleSystemSleep() {
        isSleeping = true
    }

    func handleSystemWake() {
        isSleeping = false
        wakeGraceUntil = ContinuousClock.now + .seconds(15)
        if requested && state == .running {
            healthDelay?.cancel()
        }
    }

    func clearJournal() {
        journal.removeAll()
    }

    func cancelApprovalAndUseDirectMode() {
        UserDefaults.standard.set(true, forKey: NetworkAccess.preferDirectKey)
        approvalTask?.cancel()
        approvalTask = nil
        waitingForApproval = false
    }

    func startWithTouchID() {
        cancelApprovalAndUseDirectMode()
        start(allowNetworkInteraction: true)
    }

    func stopAndWait(timeout: Duration = .seconds(6)) async {
        stop()
        let deadline = ContinuousClock.now + timeout
        while busy && !Task.isCancelled && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func startFromMenu(approveService: Bool = false, openNetworkSettings: @escaping @MainActor () -> Void) {
        guard !busy else { return }
        if kind == .telegram {
            start(openTelegram: true)
            return
        }
        if SystemSOCKS.isVPNPrimary() {
            vpnActive = true
            set(.off)
            return
        }
        guard NetworkAccess.isInstalled else {
            needsInstallation = true
            set(.off)
            openNetworkSettings()
            return
        }
        if !NetworkAccess.hasPackagedService {
            start(allowNetworkInteraction: true)
            return
        }
        if NetworkAccess.isHelperInstalledForCurrentBuild && !approveService {
            NetworkAccess.resetDaemonFallback()
            start()
            return
        }
        NetworkAccess.resetDaemonFallback()
        start(allowNetworkInteraction: true)
    }

    func start(openTelegram: Bool = false, allowNetworkInteraction: Bool = false) {
        guard supervisor == nil, process == nil, !restoringNetwork else { return }
        needsNetworkAuthorization = false
        if kind == .zapret {
            guard NetworkAccess.isInstalled else {
                set(.failed(L10n.text("Move Kontur to Applications and open it from there", "Перемести Kontur в папку «Программы» и открой оттуда")))
                return
            }
            if SystemSOCKS.isVPNPrimary() {
                vpnActive = true
                set(.off)
                return
            }
            vpnActive = false
        }
        guard var number = UInt16(port), number >= 1024 else {
            set(.failed(L10n.text("Enter a port from 1024 to 65535", "Укажите порт от 1024 до 65535")))
            return
        }
        if !Self.isPortAvailable(number) {
            if kind == .zapret && !holdingRoute, let fallback = resolveAvailableZapretPort(avoiding: number) {
                record(L10n.text("Port \(number) is busy — switched to \(fallback)",
                                 "Порт \(number) занят — переключено на \(fallback)"))
                port = String(fallback)
                number = fallback
            } else {
                set(.failed(L10n.text("Port \(number) is in use or unavailable", "Порт \(number) занят или недоступен")))
                return
            }
        }
        requested = true
        supervisor = Task { [weak self] in
            await self?.supervise(openTelegram: openTelegram, allowNetworkInteraction: allowNetworkInteraction)
        }
    }

    private func supervise(openTelegram: Bool, allowNetworkInteraction: Bool) async {
        var offerTelegram = openTelegram
        var mayAuthorize = allowNetworkInteraction
        var keepListenerForRestore = false
        var routeHeld = false
        allowRestoreInteraction = false
        defer {
            if !keepListenerForRestore {
                if case .failed(let reason) = state {
                    stopProcess(reason: reason)
                } else {
                    stopProcess()
                }
            }
            holdingRoute = false
            allowRestoreInteraction = false
            wakeGraceUntil = nil
            requested = false
            selecting = false
            checkResult = nil
            currentProfile = nil
            checkDetail = ""
            supervisor = nil
        }

        var nextProfile = kind == .zapret
            ? max(0, min(UserDefaults.standard.integer(forKey: Self.lastProfileKey), ProxyProfile.zapret.count - 1))
            : 0
        while !Task.isCancelled {
            if kind == .zapret && SystemSOCKS.isVPNPrimary() {
                var restored = true
                if routeHeld {
                    restored = await restoreSystemRoute(allowInteraction: allowRestoreInteraction)
                    routeHeld = false
                    holdingRoute = false
                    if !restored {
                        let portNum = Int(port) ?? 0
                        keepListenerForRestore = SystemSOCKS.isActive(port: portNum)
                            || SystemSOCKS.isConfiguredInPreferences(port: portNum)
                            || SystemSOCKS.hasBackup
                    }
                }
                vpnActive = true
                if restored { set(.off) }
                return
            }
            checkResult = nil
            let connected: Bool
            if kind == .zapret {
                connected = await selectZapret(startingAt: nextProfile)
            } else {
                connected = await launch(ProxyProfile.telegram)
            }
            if Task.isCancelled {
                if kind == .zapret && routeHeld {
                    let restored = await restoreSystemRoute(allowInteraction: allowRestoreInteraction)
                    routeHeld = false
                    holdingRoute = false
                    if !restored {
                        let portNum = Int(port) ?? 0
                        keepListenerForRestore = SystemSOCKS.isActive(port: portNum)
                            || SystemSOCKS.isConfiguredInPreferences(port: portNum)
                            || SystemSOCKS.hasBackup
                    }
                }
                return
            }
            if !connected {
                if kind == .zapret && routeHeld {
                    let restored = await restoreSystemRoute(allowInteraction: allowRestoreInteraction)
                    routeHeld = false
                    holdingRoute = false
                    if !restored {
                        let portNum = Int(port) ?? 0
                        keepListenerForRestore = SystemSOCKS.isActive(port: portNum)
                            || SystemSOCKS.isConfiguredInPreferences(port: portNum)
                            || SystemSOCKS.hasBackup
                        return
                    }
                }
                let reason = state.label
                await releasePort()
                guard !Task.isCancelled else { return }
                set(.failed(reason + L10n.text(" · retrying in 30s", " · повтор через 30 с")))
                try? await Task.sleep(for: .seconds(30))
                continue
            }

            if kind == .zapret {
                do {
                    guard let number = Int(port) else {
                        if routeHeld {
                            _ = await restoreSystemRoute(allowInteraction: allowRestoreInteraction)
                            routeHeld = false
                            holdingRoute = false
                        }
                        return
                    }
                    let session = UUID()
                    lastRoutedPort = number
                    routeSession = session
                    let allowInteraction = mayAuthorize
                    mayAuthorize = false
                    let adoptedRoute: Bool = {
                        guard NetworkAccess.usingDirectMode,
                              case .valid(_, let savedPort) = SystemSOCKS.backupStatus,
                              savedPort == number else { return false }
                        return SystemSOCKS.isConfiguredInPreferences(port: number)
                    }()
                    if adoptedRoute {
                        NetworkAccess.adoptDirectRoute()
                    } else {
                        try await NetworkAccess.enable(port: number, allowInteraction: allowInteraction) { [weak self] in
                            Task { @MainActor in
                                guard let self, self.routeSession == session else { return }
                                self.routeSession = nil
                                self.systemRouteReady = false
                                self.healthDelay?.cancel()
                            }
                        }
                    }
                    routeHeld = false
                    holdingRoute = false
                    for _ in 0..<32 {
                        if Task.isCancelled || routeSession != session || SystemSOCKS.isActive(port: number) { break }
                        try? await Task.sleep(for: .milliseconds(125))
                    }
                    if !Task.isCancelled {
                        guard routeSession == session,
                              SystemSOCKS.isActive(port: number) || (adoptedRoute && SystemSOCKS.isConfiguredInPreferences(port: number)) else {
                            throw NetworkAccess.Failure(L10n.text("macOS is not using SOCKS5 for this network", "macOS не использует системный SOCKS5 этой сети"))
                        }
                        systemRouteReady = true
                        if let profile = currentProfile,
                           let index = ProxyProfile.zapret.firstIndex(where: { $0.arguments == profile.arguments }) {
                            UserDefaults.standard.set(index, forKey: Self.lastProfileKey)
                        }
                        if adoptedRoute {
                            record(L10n.text("System SOCKS5 route resumed", "Системный маршрут SOCKS5 восстановлен"))
                        } else {
                            record(NetworkAccess.activeMode == .daemon
                                   ? L10n.text("System SOCKS5 active via Network Service", "Системный SOCKS5 включён через сетевую службу")
                                   : L10n.text("System SOCKS5 active via Direct Mode (Touch ID)", "Системный SOCKS5 включён в прямом режиме (Touch ID)"))
                        }
                    }
                } catch {
                    needsNetworkAuthorization = error is SystemSOCKS.AuthorizationRequired
                    let message = error.localizedDescription
                    if await restoreSystemRoute(activationUncertain: true, allowInteraction: allowRestoreInteraction) {
                        await releasePort()
                        if !Task.isCancelled { set(.failed(message)) }
                    } else {
                        let portNum = Int(port) ?? 0
                        keepListenerForRestore = SystemSOCKS.isActive(port: portNum)
                            || SystemSOCKS.isConfiguredInPreferences(port: portNum)
                            || SystemSOCKS.hasBackup
                    }
                    return
                }
            } else if offerTelegram, let link = proxyLink {
                offerTelegram = false
                let offeredPort = port
                if UserDefaults.standard.string(forKey: "telegram.setupOfferedPort") != offeredPort {
                    Task { [weak self] in
                        guard self?.proxyLink == link else { return }
                        if await TelegramApplication.open(link) {
                            if self?.proxyLink == link {
                                UserDefaults.standard.set(offeredPort, forKey: "telegram.setupOfferedPort")
                            }
                        } else {
                            self?.record(L10n.text("Telegram did not open the MTProto link. Try again from Settings.", "Telegram не открыл ссылку MTProto. Повтори подключение из меню."))
                        }
                    }
                }
            }

            var misses = 0
            var checkImmediately = kind == .telegram
            var keepRouteForRestart = false
            while !Task.isCancelled && process?.isRunning == true {
                if kind == .zapret && routeSession == nil { break }
                if isSleeping {
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                }
                if let deadline = wakeGraceUntil {
                    let expectedPort = Int(port)
                    let isZapret = kind == .zapret
                    while !Task.isCancelled && !isSleeping && ContinuousClock.now < deadline {
                        let networkReady = await Task.detached(priority: .utility) {
                            let hasNetwork = !SystemSOCKS.primaryNetworkServiceIDs().isEmpty
                            if !hasNetwork { return false }
                            if isZapret, let expectedPort, SystemSOCKS.isConfiguredInPreferences(port: expectedPort) {
                                return SystemSOCKS.isActive(port: expectedPort)
                            }
                            return true
                        }.value
                        if networkReady { break }
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                    wakeGraceUntil = nil
                    misses = 0
                    checkImmediately = true
                    guard !Task.isCancelled, process?.isRunning == true else { break }
                }
                if !checkImmediately {
                    let seconds = misses == 1 ? 5 : CheckInterval.saved.rawValue
                    let expectedPort = Int(port)
                    let isZapret = kind == .zapret
                    let delay = Task<Void, Never> { [weak self] in
                        if isZapret, let expectedPort {
                            let observer = SystemSOCKS.ProxyRouteObserver { [weak self] in
                                if !SystemSOCKS.primaryNetworkServiceIDs().isEmpty
                                    && !SystemSOCKS.isActive(port: expectedPort)
                                    && !SystemSOCKS.isConfiguredInPreferences(port: expectedPort) {
                                    Task { @MainActor in
                                        guard let self, !self.isSleeping else { return }
                                        if let grace = self.wakeGraceUntil, ContinuousClock.now < grace { return }
                                        self.healthDelay?.cancel()
                                    }
                                }
                            }
                            defer { observer.invalidate() }
                            let routePresent = await Task.detached(priority: .utility) {
                                SystemSOCKS.primaryNetworkServiceIDs().isEmpty
                                    || SystemSOCKS.isActive(port: expectedPort)
                                    || SystemSOCKS.isConfiguredInPreferences(port: expectedPort)
                            }.value
                            if routePresent && !Task.isCancelled {
                                _ = try? await Task.sleep(for: .seconds(seconds))
                            }
                        } else {
                            _ = try? await Task.sleep(for: .seconds(seconds))
                        }
                    }
                    healthDelay = delay
                    await delay.value
                    healthDelay = nil
                }
                checkImmediately = false
                guard !Task.isCancelled, process?.isRunning == true else { break }
                if isSleeping || wakeGraceUntil != nil { continue }
                if kind == .zapret && forceNextProfile {
                    forceNextProfile = false
                    if let profile = currentProfile,
                       let index = ProxyProfile.zapret.firstIndex(where: { $0.arguments == profile.arguments }) {
                        nextProfile = (index + 1) % ProxyProfile.zapret.count
                    }
                    keepRouteForRestart = Int(port).map { SystemSOCKS.isConfiguredInPreferences(port: $0) } ?? false
                    record(L10n.text("Switching to the next profile…", "Переключение на следующий профиль…"))
                    break
                }
                let hasNetwork = await Task.detached(priority: .utility) {
                    !SystemSOCKS.primaryNetworkServiceIDs().isEmpty
                }.value
                guard !Task.isCancelled, process?.isRunning == true else { break }
                if !hasNetwork {
                    // Keep the local listener alive while macOS has no active network interface.
                    continue
                }
                if kind == .zapret, let number = Int(port),
                   routeSession == nil || (!SystemSOCKS.isActive(port: number) && !SystemSOCKS.isConfiguredInPreferences(port: number)) {
                    record(L10n.text("System SOCKS5 route changed — reconnecting…", "Системный маршрут SOCKS5 изменился — переподключение…"))
                    break
                }
                let result = await check()
                guard !Task.isCancelled, process?.isRunning == true,
                      kind != .zapret || routeSession != nil else { break }
                if isSleeping || wakeGraceUntil != nil { continue }
                updateCheck(result)
                if (result?.answered ?? 0) > 0 {
                    misses = 0
                } else {
                    misses = min(misses + 1, 2)
                    if kind == .zapret && misses == 2 {
                        if let profile = currentProfile,
                           let index = ProxyProfile.zapret.firstIndex(where: { $0.arguments == profile.arguments }) {
                            nextProfile = (index + 1) % ProxyProfile.zapret.count
                        }
                        keepRouteForRestart = Int(port).map { SystemSOCKS.isConfiguredInPreferences(port: $0) } ?? false
                        break
                    }
                }
            }
            if kind == .zapret {
                let reuseRoute = !Task.isCancelled && keepRouteForRestart
                    && (Int(port).map { SystemSOCKS.isConfiguredInPreferences(port: $0) } ?? false)
                if reuseRoute {
                    routeHeld = true
                    holdingRoute = true
                } else {
                    routeHeld = false
                    holdingRoute = false
                    if !(await restoreSystemRoute(allowInteraction: allowRestoreInteraction)) {
                        let portNum = Int(port) ?? 0
                        keepListenerForRestore = SystemSOCKS.isActive(port: portNum)
                            || SystemSOCKS.isConfiguredInPreferences(port: portNum)
                            || SystemSOCKS.hasBackup
                        return
                    }
                }
            }
            await releasePort()
            if !Task.isCancelled { try? await Task.sleep(for: .seconds(keepRouteForRestart ? 0 : 2)) }
        }
        if kind == .zapret && routeHeld {
            let restored = await restoreSystemRoute(allowInteraction: allowRestoreInteraction)
            routeHeld = false
            holdingRoute = false
            if !restored {
                let portNum = Int(port) ?? 0
                keepListenerForRestore = SystemSOCKS.isActive(port: portNum)
                    || SystemSOCKS.isConfiguredInPreferences(port: portNum)
                    || SystemSOCKS.hasBackup
            }
        }
    }

    private func launch(_ profile: ProxyProfile) async -> Bool {
        currentProfile = profile
        startProcess(profile)
        return await waitForListener()
    }

    private func selectZapret(startingAt firstIndex: Int) async -> Bool {
        selecting = true
        defer { selecting = false }

        var best: (profile: ProxyProfile, answered: Int)?
        for index in ProxyProfile.zapret.indices {
            guard !Task.isCancelled else { return false }
            let profile = ProxyProfile.zapret[(firstIndex + index) % ProxyProfile.zapret.count]
            checkDetail = L10n.text("Check \(index + 1) of \(ProxyProfile.zapret.count)", "Проверка \(index + 1) из \(ProxyProfile.zapret.count)")
            if await launch(profile) {
                let result = await check()
                guard !Task.isCancelled else { return false }
                updateCheck(result)
                if process?.isRunning == true {
                    if result?.passed == true { return true }
                    if let result, result.answered > (best?.answered ?? 0) {
                        best = (profile, result.answered)
                    }
                }
            }
            await releasePort()
        }

        guard !Task.isCancelled else { return false }
        guard let best else {
            set(.failed(L10n.text("No profile passed a connectivity check", "Ни один профиль не прошёл проверку связи")))
            return false
        }
        guard await launch(best.profile), let fresh = await check(),
              !Task.isCancelled, process?.isRunning == true else { return false }
        updateCheck(fresh)
        guard fresh.answered > 0 else {
            set(.failed(L10n.text("The selected profile failed its verification", "Выбранный профиль не прошёл повторную проверку")))
            return false
        }
        return true
    }

    private func updateCheck(_ result: ProxyCheck.Result?) {
        guard let result else { return }
        let previous = checkDetail
        checkDetail = result.detail
        checkResult = result
        if previous != checkDetail || selecting { record("\(route): \(result.detail)") }
    }

    private func check() async -> ProxyCheck.Result? {
        guard !Task.isCancelled, process?.isRunning == true else { return nil }
        switch kind {
        case .zapret:
            return await ProxyCheck.zapret(port: port, launcher: launcher, resources: resources)
        case .telegram:
            guard let secret else { return nil }
            return await ProxyCheck.telegram(port: port, key: secret, launcher: launcher, resources: resources)
        }
    }

    private func waitForListener() async -> Bool {
        guard let job = process, let number = UInt16(port) else { return false }
        let socks = kind == .zapret
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            guard !Task.isCancelled, process === job, state == .starting else { return false }
            let ready = await Task.detached(priority: .utility) { Self.listening(number, socks: socks) }.value
            guard !Task.isCancelled, process === job, state == .starting else { return false }
            if ready && job.isRunning {
                set(.running)
                return true
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        if !Task.isCancelled, process === job {
            stopProcess(reason: L10n.text("The component did not open a local port", "Компонент не открыл локальный порт"))
        }
        return false
    }

    private func releasePort() async {
        stopProcess()
        // Wait for tpws/TG teardown even after the supervisor task was cancelled.
        for _ in 0..<100 where process != nil {
            await Task { try? await Task.sleep(for: .milliseconds(30)) }.value
        }
    }

    @discardableResult
    func restoreNetworkForRepair(waitForSupervisor: Bool = false, allowInteraction: Bool = false) async -> Bool {
        guard kind == .zapret, !restoringNetwork, !Task.isCancelled else { return false }
        restoringNetwork = true
        defer { restoringNetwork = false }
        if waitForSupervisor && supervisor != nil {
            stop()
            let deadline = ContinuousClock.now + .seconds(16)
            while supervisor != nil && !Task.isCancelled && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        guard !Task.isCancelled else { return false }
        guard supervisor == nil else {
            if waitForSupervisor {
                set(.failed(L10n.text("Zapret is still shutting down. Try Repair again shortly.",
                                      "Zapret ещё завершает предыдущий запуск. Через несколько секунд повтори починку.")))
            }
            return false
        }
        guard await restoreSystemRoute(allowInteraction: allowInteraction) else { return false }
        needsNetworkAuthorization = false
        await releasePort()
        guard process == nil else {
            set(.failed(L10n.text("Zapret has not released its local port.", "Zapret ещё не освободил локальный порт.")))
            return false
        }
        set(.off)
        return true
    }

    func recordStartupRecoveryFailure(_ error: Error) {
        needsNetworkAuthorization = error is SystemSOCKS.AuthorizationRequired
        set(.failed(error.localizedDescription))
    }

    private func restoreSystemRoute(activationUncertain: Bool = false, allowInteraction: Bool = false) async -> Bool {
        systemRouteReady = false
        routeSession = nil
        let routePort: Int?
        if case .valid(_, let savedPort) = SystemSOCKS.backupStatus {
            routePort = savedPort
        } else {
            routePort = lastRoutedPort ?? Int(port)
        }
        var problem: String?
        do { try await NetworkAccess.restore(allowInteraction: allowInteraction) }
        catch {
            if error is SystemSOCKS.AuthorizationRequired { needsNetworkAuthorization = true }
            problem = error.localizedDescription
        }

        guard let number = routePort else {
            if let problem { set(.failed(problem)) }
            return problem == nil
        }
        if (activationUncertain || problem != nil), process?.isRunning == true,
           !SystemSOCKS.isActive(port: number) {
            // An interrupted helper operation can still propagate to the dynamic store.
            await Task { try? await Task.sleep(for: .milliseconds(500)) }.value
        }
        let released = await NetworkAccess.waitForRouteRelease(
            active: { SystemSOCKS.isActive(port: number) },
            listenerRunning: { allowInteraction || self.process?.isRunning == true },
            onPending: {
                self.record(L10n.text("Waiting for macOS to restore the network route…",
                                      "Ждём восстановления сетевого маршрута macOS…"))
            },
            graceChecks: 6,
            maxWaits: 24)
        if !released {
            set(.failed(L10n.text("The system proxy route has not been restored",
                                  "Настройки системного прокси ещё не восстановлены")))
        } else if let problem {
            set(.failed(problem))
        }
        return released && problem == nil
    }

    func stop(allowNetworkInteraction: Bool = false) {
        if allowNetworkInteraction { allowRestoreInteraction = true }
        approvalTask?.cancel()
        waitingForApproval = false
        supervisor?.cancel()
        healthDelay?.cancel()
        requested = false
        let portNum = Int(port) ?? 0
        let routePresent = SystemSOCKS.isActive(port: portNum)
            || SystemSOCKS.isConfiguredInPreferences(port: portNum)
            || SystemSOCKS.hasBackup
        if process == nil {
            set(.off)
        } else if kind == .zapret && supervisor != nil {
            set(.stopping)
        } else if kind != .zapret || !routePresent {
            stopProcess()
        }
    }

    private func startProcess(_ profile: ProxyProfile) {
        guard process == nil else { return }
        guard var number = UInt16(port), number >= 1024 else {
            set(.failed(L10n.text("Enter a port from 1024 to 65535", "Укажите порт от 1024 до 65535")))
            return
        }
        if !Self.isPortAvailable(number) {
            if kind == .zapret && !holdingRoute, let fallback = resolveAvailableZapretPort(avoiding: number) {
                record(L10n.text("Port \(number) is busy — switched to \(fallback)",
                                 "Порт \(number) занят — переключено на \(fallback)"))
                port = String(fallback)
                number = fallback
            } else {
                set(.failed(L10n.text("Port \(number) is in use or unavailable", "Порт \(number) занят или недоступен")))
                return
            }
        }

        let dependency = resources.appendingPathComponent(kind == .zapret ? "tpws" : "TG/Resources/bootstrap.py")
        guard FileManager.default.isExecutableFile(atPath: launcher.path),
              FileManager.default.isReadableFile(atPath: dependency.path),
              kind != .zapret || FileManager.default.isExecutableFile(atPath: dependency.path) else {
            set(.failed(L10n.text("The bundled component is missing or unavailable", "Встроенный компонент отсутствует или недоступен")))
            return
        }

        let job = Process()
        job.executableURL = launcher
        job.standardOutput = FileHandle.nullDevice
        job.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        job.standardInput = pipe
        let environment = ["PATH": "/usr/bin:/bin", "MENUBAR_SUPERVISED": "1"]
        switch kind {
        case .zapret:
            job.arguments = ["--exec", dependency.path, "--socks", "--bind-addr=127.0.0.1",
                             "--port=\(number)"] + profile.arguments
        case .telegram:
            guard let key = try? TelegramSecret.loadOrCreate() else {
                set(.failed(L10n.text("Could not read or save the Telegram key", "Не удалось прочитать или сохранить ключ Telegram")))
                return
            }
            if key.created { UserDefaults.standard.removeObject(forKey: "telegram.setupOfferedPort") }
            secret = key.value
            job.arguments = [resources.appendingPathComponent("TG").path, "--host", "127.0.0.1",
                             "--port", String(number)] + profile.arguments
        }
        job.environment = environment
        job.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { @MainActor in self?.finished(finished, status: status) }
        }
        set(.starting)
        do {
            try job.run()
            process = job
            control = pipe
            try? pipe.fileHandleForReading.close()
        } catch {
            try? pipe.fileHandleForWriting.close()
            secret = nil
            set(.failed(L10n.text("Could not start the component (\((error as NSError).code))", "Не удалось запустить компонент (\((error as NSError).code))")))
            return
        }
    }

    private func stopProcess(reason: String? = nil) {
        guard let job = process, let control else { return }
        self.control = nil
        stopReason = reason
        set(.stopping)
        try? control.fileHandleForWriting.close()
        if job.isRunning { job.terminate() }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if self?.process === job, job.isRunning { kill(job.processIdentifier, SIGKILL) }
        }
    }

    private func finished(_ job: Process, status: Int32) {
        guard process === job else { return }
        try? control?.fileHandleForWriting.close()
        control = nil
        process = nil
        systemRouteReady = false
        healthDelay?.cancel()
        secret = nil
        if let stopReason { set(.failed(stopReason)) }
        else if state == .stopping { set(.off) }
        else { set(.failed(L10n.text("The component exited (code \(status))", "Компонент завершился (код \(status))"))) }
        stopReason = nil
    }

    private func set(_ state: State) {
        self.state = state
        record(state.label)
    }

    private func record(_ message: String) {
        journal.append("\(Date().formatted(date: .omitted, time: .standard)) · \(message)")
        if journal.count > 150 { journal.removeFirst() }
    }

    nonisolated private static func address(_ port: UInt16) -> sockaddr_in {
        sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
                    sin_port: port.bigEndian, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")),
                    sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    }

    private func resolveAvailableZapretPort(avoiding current: UInt16) -> UInt16? {
        let telegramPort = UInt16(UserDefaults.standard.string(forKey: Kind.telegram.rawValue + ".port") ?? "")
            ?? UInt16(Kind.telegram.defaultPort)
        return Self.findAvailablePort(for: .zapret, avoiding: [current, telegramPort])
    }

    nonisolated static func findAvailablePort(for kind: Kind, avoiding blocked: Set<UInt16>) -> UInt16? {
        let range: ClosedRange<UInt16> = kind == .zapret ? 10880...10950 : 11443...11520
        for candidate in range {
            if !blocked.contains(candidate) && isPortAvailable(candidate) { return candidate }
        }
        return nil
    }

    nonisolated static func isPortAvailable(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = address(port)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    nonisolated private static func listening(_ port: UInt16, socks: Bool) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var noSIGPIPE: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSIGPIPE, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var address = address(port)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result != 0 {
            guard errno == EINPROGRESS else { return false }
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var failure: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            guard poll(&descriptor, 1, 20) == 1,
                  getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &size) == 0,
                  failure == 0 else { return false }
        }
        guard socks else { return true }
        let greeting: [UInt8] = [5, 1, 0]
        guard greeting.withUnsafeBytes({ send(fd, $0.baseAddress, $0.count, 0) }) == 3 else { return false }
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var response = [UInt8](repeating: 0, count: 2)
        return poll(&descriptor, 1, 30) == 1
            && response.withUnsafeMutableBytes { recv(fd, $0.baseAddress, 2, 0) } == 2
            && response == [5, 0]
    }
}
