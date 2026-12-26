import AppKit
import Combine
import Darwin
import Foundation

enum RepairSeverity: Int, Comparable, Sendable {
    case info = 0
    case warning = 1
    case error = 2

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct PortHolder: Equatable, Sendable {
    let pid: pid_t
    let name: String
    let command: String
    let ownedByCurrentUser: Bool
    let isKonturProcess: Bool

    var displayName: String {
        name.isEmpty ? "PID \(pid)" : "\(name) (PID \(pid))"
    }
}

struct OrphanProcess: Equatable, Sendable {
    let pid: pid_t
    let ppid: pid_t
    let uid: uid_t
    let name: String
    let command: String
}

enum RepairActionKind: Equatable, Sendable {
    case openInstaller
    case installNetworkHelper
    case fixComponentPermissions(paths: [String])
    case disconnectNativeVPN(serviceName: String)
    case waitForVPNDisconnect(appName: String?, interface: String)
    case resetCorruptedBackup
    case restoreStaleBackup
    case clearConflictingProxy(summary: String)
    case killOrphanedKonturProcesses(pids: [pid_t], names: [String])
    case switchEnginePort(engine: Engine.Kind, from: String, to: UInt16)
    case terminatePortHolder(engine: Engine.Kind, port: UInt16, holder: PortHolder)
    case recreateTelegramKey
    case flushDNSAndResetProfile
    case flushDNS
    case restartEngine(engine: Engine.Kind)
}

struct AlternativeRepair: Equatable, Sendable {
    let label: String
    let detail: String
    let actions: [RepairActionKind]
}

struct RepairIssue: Equatable, Identifiable, Sendable {
    let id: String
    let target: Engine.Kind?
    let severity: RepairSeverity
    let title: String
    let detail: String
    let proposedFix: String
    let actions: [RepairActionKind]
    let alternative: AlternativeRepair?
    let priority: Int
}

struct DiagnosticCheck: Equatable, Identifiable, Sendable {
    enum Status: Equatable, Sendable {
        case ok, warning, error
    }

    let id: String
    let title: String
    let status: Status
    let detail: String
}

struct RepairReport: Equatable, Sendable {
    let timestamp: Date
    let checks: [DiagnosticCheck]
    let issues: [RepairIssue]

    var isHealthy: Bool { issues.isEmpty }
    var hasAutoFixableIssues: Bool { issues.contains { !$0.actions.isEmpty } }

    var summaryHeadline: String {
        if let top = issues.first { return top.title }
        return L10n.text("All checks passed", "Все проверки пройдены")
    }

    var summaryProposal: String {
        if let auto = issues.first(where: { !$0.actions.isEmpty }) {
            return L10n.text("Try to fix? ", "Попробовать починить? ") + auto.proposedFix
        }
        if let top = issues.first { return top.proposedFix }
        return L10n.text("No issues detected", "Проблем не найдено")
    }
}

struct QuickRepairProposal: Equatable, Sendable {
    let signature: String
    let headline: String
    let proposal: String
    let target: Engine.Kind?
    let isError: Bool
}

struct RepairStepLog: Equatable, Identifiable, Sendable {
    enum Status: Equatable, Sendable {
        case running, succeeded, failed, skipped
    }

    let id: UUID
    let title: String
    var status: Status
    var detail: String
}

enum RepairOutcome: Equatable, Sendable {
    case fixed(String)
    case partial(String)
    case stillBlocked(String)
    case nothingToFix
}

struct EngineSnapshot: Equatable, Sendable {
    enum StateKind: Equatable, Sendable {
        case off, starting, running, stopping, failed(String)
    }

    let kind: Engine.Kind
    let state: StateKind
    let requested: Bool
    let selecting: Bool
    let systemRouteReady: Bool
    let waitingForApproval: Bool
    let needsInstallation: Bool
    let port: String
    let checkPassed: Bool?
    let checkAnswered: Int?
    let checkExpected: Int?
    let unavailableTargets: [String]
    let runningPID: pid_t?

    var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    var failedMessage: String? {
        if case .failed(let message) = state { return message }
        return nil
    }

    @MainActor
    init(engine: Engine) {
        kind = engine.kind
        switch engine.state {
        case .off: state = .off
        case .starting: state = .starting
        case .running: state = .running
        case .stopping: state = .stopping
        case .failed(let msg): state = .failed(msg)
        }
        requested = engine.requested
        selecting = engine.selecting
        systemRouteReady = engine.systemRouteReady
        waitingForApproval = engine.waitingForApproval
        needsInstallation = engine.needsInstallation
        port = engine.port
        checkPassed = engine.checkResult?.passed
        checkAnswered = engine.checkResult?.answered
        checkExpected = engine.checkResult?.expected
        unavailableTargets = engine.checkResult?.unavailable ?? []
        runningPID = engine.runningPID
    }

    init(
        kind: Engine.Kind,
        state: StateKind,
        requested: Bool = false,
        selecting: Bool = false,
        systemRouteReady: Bool = false,
        waitingForApproval: Bool = false,
        needsInstallation: Bool = false,
        port: String? = nil,
        checkPassed: Bool? = nil,
        checkAnswered: Int? = nil,
        checkExpected: Int? = nil,
        unavailableTargets: [String] = [],
        runningPID: pid_t? = nil
    ) {
        self.kind = kind
        self.state = state
        self.requested = requested
        self.selecting = selecting
        self.systemRouteReady = systemRouteReady
        self.waitingForApproval = waitingForApproval
        self.needsInstallation = needsInstallation
        self.port = port ?? String(kind.defaultPort)
        self.checkPassed = checkPassed
        self.checkAnswered = checkAnswered
        self.checkExpected = checkExpected
        self.unavailableTargets = unavailableTargets
        self.runningPID = runningPID
    }
}

struct PortConflictSnapshot: Equatable, Sendable {
    let port: UInt16
    let holder: PortHolder?
    let suggestedPort: UInt16?
}

struct RepairSnapshot: Equatable, Sendable {
    var timestamp: Date = Date()
    var isInstalled: Bool = true
    var missingComponents: [String] = []
    var nonExecutableComponents: [String] = []
    var hasPrimaryNetworkService: Bool = true
    var directInternetReachable: Bool? = true
    var vpnInterface: String? = nil
    var nativeVPNService: String? = nil
    var vpnAppName: String? = nil
    var backupStatus: SystemSOCKS.BackupStatus = .none
    var conflictingProxy: SystemSOCKS.ConflictingProxyInfo? = nil
    var orphanedProcesses: [OrphanProcess] = []
    var portOccupied: [Engine.Kind: PortConflictSnapshot] = [:]
    var telegramKeyError: String? = nil
    var daemonStatusBlocked: Bool = false
    var usingDirectMode: Bool = true
    var zapretRouteActive: Bool = false
    var suggestedZapretPort: UInt16? = 10880
    var suggestedTelegramPort: UInt16? = 11443
    var zapret: EngineSnapshot = EngineSnapshot(kind: .zapret, state: .off)
    var telegram: EngineSnapshot = EngineSnapshot(kind: .telegram, state: .off)
}

enum RepairAnalyzer {
    static func analyze(_ snapshot: RepairSnapshot) -> RepairReport {
        var issues: [RepairIssue] = []
        var checks: [DiagnosticCheck] = []

        // 1. Installation & bundled components
        if !snapshot.isInstalled || snapshot.zapret.needsInstallation {
            issues.append(RepairIssue(
                id: "not-installed",
                target: .zapret,
                severity: .error,
                title: L10n.text("Kontur is not installed in Applications", "Kontur не установлен в «Программы»"),
                detail: L10n.text("macOS requires Kontur.app in /Applications to manage Zapret network routes.", "macOS требует запуска Kontur.app из папки «Программы» для управления сетью Zapret."),
                proposedFix: L10n.text("Open installer to move Kontur to Applications", "Открыть установщик и перенести Kontur в «Программы»"),
                actions: [.openInstaller],
                alternative: nil,
                priority: 1
            ))
        }

        if !snapshot.missingComponents.isEmpty {
            let names = snapshot.missingComponents.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
            checks.append(DiagnosticCheck(
                id: "bundle",
                title: L10n.text("Bundled components", "Встроенные компоненты"),
                status: .error,
                detail: L10n.text("Missing: \(names)", "Отсутствуют: \(names)")
            ))
            issues.append(RepairIssue(
                id: "missing-components",
                target: nil,
                severity: .error,
                title: L10n.text("Bundled components missing", "Отсутствуют компоненты приложения"),
                detail: L10n.text("Missing files: \(names). Reinstall Kontur.app.", "Не найдены файлы: \(names). Переустанови Kontur.app."),
                proposedFix: L10n.text("Reinstall Kontur.app from a fresh build", "Переустановите Kontur.app из свежей сборки"),
                actions: [],
                alternative: nil,
                priority: 1
            ))
        } else if !snapshot.nonExecutableComponents.isEmpty {
            let names = snapshot.nonExecutableComponents.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
            checks.append(DiagnosticCheck(
                id: "bundle",
                title: L10n.text("Bundled components", "Встроенные компоненты"),
                status: .warning,
                detail: L10n.text("Not executable: \(names)", "Нет прав на запуск: \(names)")
            ))
            issues.append(RepairIssue(
                id: "component-permissions",
                target: nil,
                severity: .error,
                title: L10n.text("Missing execute permissions", "Нет прав на запуск компонентов"),
                detail: L10n.text("Files lack executable permission: \(names)", "Файлы не имеют прав на выполнение: \(names)"),
                proposedFix: L10n.text("Restore executable permissions on components", "Восстановить права на запуск компонентов"),
                actions: [.fixComponentPermissions(paths: snapshot.nonExecutableComponents), .restartEngine(engine: .zapret)],
                alternative: nil,
                priority: 2
            ))
        } else {
            checks.append(DiagnosticCheck(
                id: "bundle",
                title: L10n.text("Bundled components", "Встроенные компоненты"),
                status: .ok,
                detail: snapshot.isInstalled
                    ? L10n.text("App in Applications, EngineRunner, tpws and TG runtime ready", "Приложение в «Программах», EngineRunner, tpws и TG-модуль на месте")
                    : L10n.text("Components intact (move app to Applications)", "Компоненты на месте (нужен перенос в «Программы»)")
            ))
        }

        // 2. Network & Internet reachability
        let offline = !snapshot.hasPrimaryNetworkService || snapshot.directInternetReachable == false
        if !snapshot.hasPrimaryNetworkService {
            checks.append(DiagnosticCheck(
                id: "network",
                title: L10n.text("Internet & network", "Сеть и интернет"),
                status: .error,
                detail: L10n.text("No active Wi-Fi or Ethernet connection", "Нет активного подключения Wi-Fi или Ethernet")
            ))
            issues.append(RepairIssue(
                id: "no-network",
                target: nil,
                severity: .error,
                title: L10n.text("No active network connection", "Нет активного сетевого подключения"),
                detail: L10n.text("Connect to Wi-Fi or Ethernet first.", "Сначала подключите Mac к Wi-Fi или кабельной сети."),
                proposedFix: L10n.text("Check Wi-Fi or Ethernet connection", "Проверьте подключение к Wi-Fi или кабелю"),
                actions: [],
                alternative: nil,
                priority: 2
            ))
        } else if snapshot.directInternetReachable == false {
            checks.append(DiagnosticCheck(
                id: "network",
                title: L10n.text("Internet & network", "Сеть и интернет"),
                status: .error,
                detail: L10n.text("Direct internet check failed (offline)", "Нет прямого доступа к интернету")
            ))
            issues.append(RepairIssue(
                id: "no-internet",
                target: nil,
                severity: .error,
                title: L10n.text("No internet access", "Нет доступа в интернет"),
                detail: L10n.text("Direct reachability check bypassing system proxies failed.", "Прямая проверка интернета в обход системных прокси не прошла."),
                proposedFix: L10n.text("Restore Wi-Fi or router internet access", "Восстановите подключение к интернету на роутере или Wi-Fi"),
                actions: [],
                alternative: nil,
                priority: 2
            ))
        } else {
            checks.append(DiagnosticCheck(
                id: "network",
                title: L10n.text("Internet & network", "Сеть и интернет"),
                status: .ok,
                detail: snapshot.directInternetReachable == true
                    ? L10n.text("Active network interface and direct internet OK", "Активная сеть и прямой выход в интернет работают")
                    : L10n.text("Active network interface connected", "Активная сеть подключена")
            ))
        }

        // 3. Active VPN conflict
        let zapretWantsStartOrFailed = snapshot.zapret.requested || snapshot.zapret.isFailed
        if let vpnIface = snapshot.vpnInterface {
            let vpnLabel = snapshot.nativeVPNService ?? snapshot.vpnAppName ?? vpnIface
            checks.append(DiagnosticCheck(
                id: "vpn",
                title: L10n.text("VPN conflict", "Конфликт с VPN"),
                status: zapretWantsStartOrFailed ? .error : .warning,
                detail: L10n.text("Active VPN tunnel (\(vpnLabel) · \(vpnIface))", "Активен VPN-туннель (\(vpnLabel) · \(vpnIface))")
            ))
            if zapretWantsStartOrFailed {
                var actions: [RepairActionKind]
                let proposed: String
                if let nativeService = snapshot.nativeVPNService {
                    actions = [.disconnectNativeVPN(serviceName: nativeService)]
                    proposed = L10n.text("Disconnect VPN «\(nativeService)»", "Отключить VPN «\(nativeService)»")
                } else {
                    actions = [.waitForVPNDisconnect(appName: snapshot.vpnAppName, interface: vpnIface)]
                    if let appName = snapshot.vpnAppName {
                        proposed = L10n.text("Open \(appName) so you can turn off VPN, then start Zapret", "Открыть \(appName) для отключения VPN и запустить Zapret")
                    } else {
                        proposed = L10n.text("Open VPN settings, wait for tunnel disconnect, then start Zapret", "Открыть настройки VPN, дождаться отключения и запустить Zapret")
                    }
                }
                actions.append(.restartEngine(engine: .zapret))
                issues.append(RepairIssue(
                    id: "active-vpn",
                    target: .zapret,
                    severity: .error,
                    title: L10n.text("VPN blocks Zapret", "Активный VPN мешает работе Zapret"),
                    detail: L10n.text("Tunnel \(vpnIface) overrides the primary route; DPI bypass cannot run over VPN.", "Туннель \(vpnIface) перехватывает весь трафик — Zapret не работает поверх VPN."),
                    proposedFix: proposed,
                    actions: actions,
                    alternative: nil,
                    priority: 3
                ))
            }
        } else {
            checks.append(DiagnosticCheck(
                id: "vpn",
                title: L10n.text("VPN conflict", "Конфликт с VPN"),
                status: .ok,
                detail: L10n.text("No overriding VPN tunnel detected", "Сторонний VPN-туннель не перехватывает сеть")
            ))
        }

        // 4. Network backup / stale proxy route
        let zapretRouteNotRequested = !snapshot.zapret.requested &&
            (snapshot.zapret.runningPID == nil || snapshot.zapret.isFailed)
        let retainedZapretListener = zapretRouteNotRequested && snapshot.zapret.isFailed &&
            snapshot.zapret.runningPID != nil && snapshot.zapretRouteActive
        switch snapshot.backupStatus {
        case .corrupted:
            checks.append(DiagnosticCheck(
                id: "backup",
                title: L10n.text("Network route state", "Состояние маршрута macOS"),
                status: .error,
                detail: L10n.text("Saved proxy backup is corrupted", "Сохранённая резервная копия настроек прокси повреждена")
            ))
            var actions: [RepairActionKind] = [.resetCorruptedBackup]
            if zapretWantsStartOrFailed { actions.append(.restartEngine(engine: .zapret)) }
            issues.append(RepairIssue(
                id: "corrupted-backup",
                target: .zapret,
                severity: .error,
                title: L10n.text("Corrupted proxy backup", "Повреждена резервная копия прокси"),
                detail: L10n.text("Invalid saved macOS proxy state blocks starting Zapret.", "Некорректная сохранённая запись мешает запуску и восстановлению SOCKS5."),
                proposedFix: L10n.text("Reset stale SOCKS5 settings and backup entry", "Сбросить зависший SOCKS5 и очистить повреждённую запись"),
                actions: actions,
                alternative: nil,
                priority: 4
            ))
        case .valid where zapretRouteNotRequested, .none where retainedZapretListener:
            let backupPort: Int
            if case .valid(_, let port) = snapshot.backupStatus {
                backupPort = port
            } else {
                backupPort = Int(snapshot.zapret.port) ?? Engine.Kind.zapret.defaultPort
            }
            checks.append(DiagnosticCheck(
                id: "backup",
                title: L10n.text("Network route state", "Состояние маршрута macOS"),
                status: .warning,
                detail: L10n.text("Unrestored Kontur SOCKS5 backup on port \(backupPort)", "Остался невосстановленный маршрут SOCKS5 на порту \(backupPort)")
            ))
            var actions: [RepairActionKind] = [.restoreStaleBackup]
            if snapshot.zapret.isFailed { actions.append(.restartEngine(engine: .zapret)) }
            issues.append(RepairIssue(
                id: "stale-backup",
                target: .zapret,
                severity: .error,
                title: L10n.text("macOS proxy route was left enabled", "Завис системный прокси macOS"),
                detail: L10n.text("Previous Zapret session left an unrestored backup (port \(backupPort)).", "Предыдущая сессия Zapret не восстановила настройки сети (порт \(backupPort))."),
                proposedFix: L10n.text("Restore macOS network settings automatically", "Восстановить сетевые настройки macOS"),
                actions: actions,
                alternative: nil,
                priority: 4
            ))
        default:
            checks.append(DiagnosticCheck(
                id: "backup",
                title: L10n.text("Network route state", "Состояние маршрута macOS"),
                status: .ok,
                detail: L10n.text("No stale proxy backups", "Зависших резервных копий прокси нет")
            ))
        }

        // 5. Conflicting system proxy
        if let conflict = snapshot.conflictingProxy, snapshot.vpnInterface == nil {
            checks.append(DiagnosticCheck(
                id: "system-proxy",
                title: L10n.text("System proxies", "Системные прокси macOS"),
                status: .error,
                detail: L10n.text("Active proxy: \(conflict.summary)", "Включён сторонний прокси: \(conflict.summary)")
            ))
            var actions: [RepairActionKind] = [.clearConflictingProxy(summary: conflict.summary)]
            if zapretWantsStartOrFailed { actions.append(.restartEngine(engine: .zapret)) }
            issues.append(RepairIssue(
                id: "conflicting-proxy",
                target: .zapret,
                severity: .error,
                title: L10n.text("Conflicting system proxy enabled", "В системе уже включён другой прокси"),
                detail: L10n.text("macOS has \(conflict.summary) enabled on the primary interface.", "В активной сети уже настроен сторонний прокси: \(conflict.summary)."),
                proposedFix: L10n.text("Disable conflicting system proxy settings", "Отключить мешающий системный прокси macOS"),
                actions: actions,
                alternative: nil,
                priority: 5
            ))
        } else {
            checks.append(DiagnosticCheck(
                id: "system-proxy",
                title: L10n.text("System proxies", "Системные прокси macOS"),
                status: .ok,
                detail: (snapshot.zapret.state == .running && snapshot.zapretRouteActive)
                    ? L10n.text("Kontur SOCKS5 active cleanly", "Системный SOCKS5 Kontur активен без конфликтов")
                    : L10n.text("No conflicting system proxies", "Мешающих системных прокси нет")
            ))
        }

        // 6. Orphaned Kontur processes
        var portsClearedByOrphanKill = Set<Engine.Kind>()
        if !snapshot.orphanedProcesses.isEmpty {
            let pids = snapshot.orphanedProcesses.map(\.pid)
            let names = Array(Set(snapshot.orphanedProcesses.map(\.name))).sorted()
            checks.append(DiagnosticCheck(
                id: "orphans",
                title: L10n.text("Background Kontur processes", "Фоновые процессы Kontur"),
                status: .warning,
                detail: L10n.text("Found \(pids.count) orphaned process(es): \(names.joined(separator: ", "))",
                                  "Найдено зависших процессов: \(pids.count) (\(names.joined(separator: ", ")))")
            ))
            var actions: [RepairActionKind] = [.killOrphanedKonturProcesses(pids: pids, names: names)]
            for kind in Engine.Kind.allCases {
                if let conflict = snapshot.portOccupied[kind], conflict.holder?.isKonturProcess == true {
                    portsClearedByOrphanKill.insert(kind)
                    if (kind == .zapret && zapretWantsStartOrFailed) || (kind == .telegram && (snapshot.telegram.requested || snapshot.telegram.isFailed)) {
                        actions.append(.restartEngine(engine: kind))
                    }
                }
            }
            issues.append(RepairIssue(
                id: "orphans",
                target: nil,
                severity: .warning,
                title: L10n.text("Stale Kontur processes left running", "Зависли старые процессы Kontur"),
                detail: L10n.text("Old child processes (\(names.joined(separator: ", "))) were left from an earlier run.", "От прошлого запуска остались процессы: \(names.joined(separator: ", "))."),
                proposedFix: L10n.text("Stop orphaned Kontur processes safely", "Корректно завершить зависшие процессы Kontur"),
                actions: actions,
                alternative: nil,
                priority: 6
            ))
        } else {
            checks.append(DiagnosticCheck(
                id: "orphans",
                title: L10n.text("Background Kontur processes", "Фоновые процессы Kontur"),
                status: .ok,
                detail: L10n.text("No orphaned Kontur processes", "Зависших процессов Kontur нет")
            ))
        }

        // 7. Ports for both engines (syntax, cross-collision, availability)
        var portCheckStatus: DiagnosticCheck.Status = .ok
        var portCheckDetails: [String] = []
        let zapretPort = UInt16(snapshot.zapret.port.trimmingCharacters(in: .whitespacesAndNewlines))
        let telegramPort = UInt16(snapshot.telegram.port.trimmingCharacters(in: .whitespacesAndNewlines))

        func portIssue(_ kind: Engine.Kind, id: String, title: String, detail: String) -> RepairIssue {
            let engine = kind == .zapret ? snapshot.zapret : snapshot.telegram
            let free = kind == .zapret ? snapshot.suggestedZapretPort : snapshot.suggestedTelegramPort
            let restart = kind == .zapret ? zapretWantsStartOrFailed : engine.requested || engine.isFailed
            var actions: [RepairActionKind] = []
            let proposal: String
            if let free {
                actions.append(.switchEnginePort(engine: kind, from: engine.port, to: free))
                if restart { actions.append(.restartEngine(engine: kind)) }
                proposal = L10n.text("Set \(kind.name) port to \(free)", "Назначить порт \(free) для \(kind.name)")
            } else {
                proposal = L10n.text("Choose a different free port for \(kind.name) in Settings",
                                     "Выбери другой свободный порт для \(kind.name) в настройках")
            }
            return RepairIssue(id: id, target: kind, severity: .error, title: title, detail: detail,
                               proposedFix: proposal, actions: actions, alternative: nil, priority: 7)
        }

        for (engine, port) in [(snapshot.zapret, zapretPort), (snapshot.telegram, telegramPort)] where (port ?? 0) < 1024 {
            portCheckStatus = .error
            let kind = engine.kind
            portCheckDetails.append(L10n.text("\(kind.name) port invalid", "Неверный порт \(kind.name)"))
            issues.append(portIssue(kind, id: "invalid-port-\(kind.rawValue)",
                                    title: L10n.text("Invalid \(kind.name) port", "Некорректный порт \(kind.name)"),
                                    detail: L10n.text("Port «\(engine.port)» must be between 1024 and 65535.",
                                                      "Порт «\(engine.port)» должен быть от 1024 до 65535.")))
        }

        if let zapretPort, zapretPort >= 1024, zapretPort == telegramPort {
            portCheckStatus = .error
            portCheckDetails.append(L10n.text("Port \(zapretPort) shared by both proxies", "Оба прокси делят порт \(zapretPort)"))
            issues.append(portIssue(.zapret, id: "duplicate-port",
                                    title: L10n.text("Both proxies use the same port", "У обоих прокси одинаковый порт"),
                                    detail: L10n.text("Both components are set to port \(zapretPort).",
                                                      "Оба компонента настроены на порт \(zapretPort).")))
        }

        for kind in Engine.Kind.allCases {
            guard let conflict = snapshot.portOccupied[kind] else { continue }
            portCheckStatus = .error
            let holder = conflict.holder
            let engineSnap = kind == .zapret ? snapshot.zapret : snapshot.telegram
            let wantsRestart = engineSnap.requested || engineSnap.isFailed

            if let holder, holder.isKonturProcess {
                portCheckDetails.append("\(kind.name): \(conflict.port) (\(holder.displayName))")
                if !portsClearedByOrphanKill.contains(kind) {
                    var actions: [RepairActionKind] = [.killOrphanedKonturProcesses(pids: [holder.pid], names: [holder.name])]
                    if wantsRestart { actions.append(.restartEngine(engine: kind)) }
                    issues.append(RepairIssue(
                        id: "port-kontur-\(kind.rawValue)",
                        target: kind,
                        severity: .error,
                        title: L10n.text("Port \(conflict.port) held by stale Kontur process", "Порт \(conflict.port) занят старым процессом Kontur"),
                        detail: L10n.text("\(holder.displayName) blocks \(kind.name).", "\(holder.displayName) мешает запуску \(kind.name)."),
                        proposedFix: L10n.text("Stop the stale process to free port \(conflict.port)", "Завершить зависший процесс и освободить порт \(conflict.port)"),
                        actions: actions,
                        alternative: nil,
                        priority: 7
                    ))
                }
            } else {
                let holderText = holder?.displayName ?? L10n.text("another app or system service", "другой программой или службой")
                portCheckDetails.append("\(kind.name): \(conflict.port) (\(holderText))")
                var actions: [RepairActionKind] = []
                let proposed: String
                if let free = conflict.suggestedPort {
                    actions.append(.switchEnginePort(engine: kind, from: String(conflict.port), to: free))
                    if wantsRestart { actions.append(.restartEngine(engine: kind)) }
                    proposed = L10n.text("Switch \(kind.name) to free port \(free)", "Переключить \(kind.name) на свободный порт \(free)")
                } else {
                    proposed = L10n.text("Free port \(conflict.port) or pick another port in Settings", "Освободите порт \(conflict.port) или выберите другой в настройках")
                }

                var alt: AlternativeRepair?
                if let holder, holder.ownedByCurrentUser, !holder.isKonturProcess {
                    var killActions: [RepairActionKind] = [.terminatePortHolder(engine: kind, port: conflict.port, holder: holder)]
                    if wantsRestart { killActions.append(.restartEngine(engine: kind)) }
                    alt = AlternativeRepair(
                        label: L10n.text("Close \(holder.displayName) & keep \(conflict.port)",
                                         "Закрыть \(holder.displayName) и освободить порт \(conflict.port)"),
                        detail: L10n.text("Sends quit signal (SIGTERM) to \(holder.displayName)",
                                          "Отправит сигнал завершения (SIGTERM) процессу \(holder.displayName)"),
                        actions: killActions
                    )
                    if actions.isEmpty {
                        // Fallback if no port in range happened to be free
                        actions = killActions
                        alt = nil
                    }
                }

                issues.append(RepairIssue(
                    id: "port-busy-\(kind.rawValue)",
                    target: kind,
                    severity: .error,
                    title: L10n.text("\(kind.name) port \(conflict.port) is busy", "Порт \(conflict.port) (\(kind.name)) занят"),
                    detail: L10n.text("Port \(conflict.port) is occupied by \(holderText).", "Порт \(conflict.port) занят процессом: \(holderText)."),
                    proposedFix: proposed,
                    actions: actions,
                    alternative: alt,
                    priority: 7
                ))
            }
        }

        if portCheckStatus == .ok {
            portCheckDetails = [
                "Zapret :\(snapshot.zapret.port)",
                "TG :\(snapshot.telegram.port)",
            ]
        }
        checks.append(DiagnosticCheck(
            id: "ports",
            title: L10n.text("Local ports", "Локальные порты"),
            status: portCheckStatus,
            detail: portCheckDetails.joined(separator: " · ")
        ))

        // 8. Telegram secret key
        if let keyError = snapshot.telegramKeyError {
            checks.append(DiagnosticCheck(
                id: "tg-key",
                title: L10n.text("Telegram key", "Ключ Telegram"),
                status: .error,
                detail: keyError
            ))
            var actions: [RepairActionKind] = [.recreateTelegramKey]
            if snapshot.telegram.requested || snapshot.telegram.isFailed {
                actions.append(.restartEngine(engine: .telegram))
            }
            issues.append(RepairIssue(
                id: "telegram-key",
                target: .telegram,
                severity: .error,
                title: L10n.text("Telegram secret key is corrupted", "Ключ Telegram повреждён"),
                detail: keyError,
                proposedFix: L10n.text("Generate a fresh Telegram MTProto key", "Пересоздать ключ Telegram MTProto"),
                actions: actions,
                alternative: nil,
                priority: 8
            ))
        } else {
            checks.append(DiagnosticCheck(
                id: "tg-key",
                title: L10n.text("Telegram key", "Ключ Telegram"),
                status: .ok,
                detail: L10n.text("Secret file valid (0600)", "Файл ключа корректен")
            ))
        }

        // 9. Network service / approval blocker
        let daemonFailedByError = snapshot.zapret.failedMessage.map {
            let lowered = $0.lowercased()
            return lowered.contains("сетевая служба")
                || lowered.contains("сетевую службу")
                || lowered.contains("сетевой доступ")
                || lowered.contains("network service")
                || lowered.contains("network access")
                || lowered.contains("авторизац")
                || lowered.contains("authorization")
        } ?? false
        let approvalBlocked = snapshot.isInstalled && (
            snapshot.zapret.waitingForApproval
            || (snapshot.daemonStatusBlocked && !snapshot.usingDirectMode && (
                daemonFailedByError
                || (snapshot.zapret.requested && !snapshot.zapret.systemRouteReady && snapshot.zapret.state != .running)
            ))
        )
        if approvalBlocked {
            checks.append(DiagnosticCheck(
                id: "service",
                title: L10n.text("macOS proxy control", "Управление прокси macOS"),
                status: .warning,
                detail: L10n.text("The network service is unavailable",
                                  "Сетевая служба недоступна")
            ))
            issues.append(RepairIssue(
                id: "network-service-blocked",
                target: .zapret,
                severity: .error,
                title: L10n.text("Check the network service", "Проверь сетевую службу"),
                detail: L10n.text("Kontur cannot confirm the background service is available.", "Kontur не удалось подтвердить, что фоновая служба доступна."),
                proposedFix: L10n.text("Approve the network service and start Zapret", "Разрешить сетевую службу и запустить Zapret"),
                actions: [.installNetworkHelper, .restartEngine(engine: .zapret)],
                alternative: nil,
                priority: 9
            ))
        } else {
            checks.append(DiagnosticCheck(
                id: "service",
                title: L10n.text("macOS proxy control", "Управление прокси macOS"),
                status: .ok,
                detail: snapshot.usingDirectMode
                    ? L10n.text("Direct Mode (Touch ID / Admin)", "Прямой режим (Touch ID)")
                    : snapshot.daemonStatusBlocked
                        ? L10n.text("Network service unavailable", "Сетевая служба недоступна")
                        : L10n.text("Background Network Service ready", "Фоновая сетевая служба готова")
            ))
        }

        // 10. Runtime / connectivity checks (only if no root-cause issue above already owns the same engine!)
        let zapretRootCauseCovered = issues.contains { $0.target == .zapret || $0.id == "no-network" || $0.id == "no-internet" || $0.id == "missing-components" || $0.id == "component-permissions" }
        let telegramRootCauseCovered = issues.contains { $0.target == .telegram || $0.id == "no-network" || $0.id == "no-internet" || $0.id == "missing-components" || $0.id == "component-permissions" }

        if !offline && !zapretRootCauseCovered {
            if snapshot.zapret.state == .running && snapshot.zapret.systemRouteReady && !snapshot.zapretRouteActive {
                var actions: [RepairActionKind] = []
                if snapshot.backupStatus != .none { actions.append(.restoreStaleBackup) }
                actions.append(.restartEngine(engine: .zapret))
                issues.append(RepairIssue(
                    id: "zapret-route-dropped",
                    target: .zapret,
                    severity: .error,
                    title: L10n.text("System SOCKS5 route disappeared", "Системный маршрут SOCKS5 слетел"),
                    detail: L10n.text("Zapret is running on :\(snapshot.zapret.port), but macOS is no longer routing SOCKS5 to it.", "Zapret запущен на :\(snapshot.zapret.port), но macOS больше не направляет в него SOCKS5."),
                    proposedFix: L10n.text("Reapply system SOCKS5 route and restart Zapret", "Пересоздать маршрут SOCKS5 и перезапустить Zapret"),
                    actions: actions,
                    alternative: nil,
                    priority: 10
                ))
            } else if let failed = snapshot.zapret.failedMessage {
                issues.append(RepairIssue(
                    id: "zapret-runtime-failed",
                    target: .zapret,
                    severity: .error,
                    title: L10n.text("Zapret stopped with an error", "Zapret остановился с ошибкой"),
                    detail: failed,
                    proposedFix: L10n.text("Flush DNS cache, reset saved profile and re-select working strategy", "Очистить кэш DNS, сбросить профиль и заново подобрать рабочий"),
                    actions: [.flushDNSAndResetProfile, .restartEngine(engine: .zapret)],
                    alternative: nil,
                    priority: 10
                ))
            } else if snapshot.zapret.state == .running && !snapshot.zapret.selecting && snapshot.zapret.checkPassed == false {
                let targets = snapshot.zapret.unavailableTargets.isEmpty
                    ? L10n.text("some destinations", "часть ресурсов")
                    : snapshot.zapret.unavailableTargets.joined(separator: ", ")
                issues.append(RepairIssue(
                    id: "zapret-degraded",
                    target: .zapret,
                    severity: .warning,
                    title: L10n.text("Partial Zapret connectivity", "Частичный сбой проверки Zapret"),
                    detail: L10n.text("No response from: \(targets).", "Нет ответа от: \(targets)."),
                    proposedFix: L10n.text("Flush DNS cache and test all DPI bypass profiles", "Очистить кэш DNS и заново подобрать рабочий профиль"),
                    actions: [.flushDNSAndResetProfile, .restartEngine(engine: .zapret)],
                    alternative: nil,
                    priority: 10
                ))
            }
        }

        if !offline && !telegramRootCauseCovered {
            if let failed = snapshot.telegram.failedMessage {
                issues.append(RepairIssue(
                    id: "telegram-runtime-failed",
                    target: .telegram,
                    severity: .error,
                    title: L10n.text("TG WS Proxy stopped with an error", "TG WS Proxy остановился с ошибкой"),
                    detail: failed,
                    proposedFix: L10n.text("Flush DNS cache and restart TG WS Proxy", "Очистить кэш DNS и перезапустить TG WS Proxy"),
                    actions: [.flushDNS, .restartEngine(engine: .telegram)],
                    alternative: nil,
                    priority: 10
                ))
            } else if snapshot.telegram.state == .running && snapshot.telegram.checkPassed == false {
                issues.append(RepairIssue(
                    id: "telegram-degraded",
                    target: .telegram,
                    severity: .warning,
                    title: L10n.text("Telegram DC2 did not respond", "Сервер Telegram DC2 не ответил"),
                    detail: L10n.text("TG WS Proxy is running, but the probe to DC2 failed.", "TG WS Proxy запущен, но тестовый запрос к DC2 не прошёл."),
                    proposedFix: L10n.text("Flush DNS cache and restart TG WS Proxy", "Очистить кэш DNS и перезапустить TG WS Proxy"),
                    actions: [.flushDNS, .restartEngine(engine: .telegram)],
                    alternative: nil,
                    priority: 10
                ))
            }
        }

        issues.sort {
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            return $0.severity > $1.severity
        }

        return RepairReport(timestamp: snapshot.timestamp, checks: checks, issues: issues)
    }
}

enum RepairSystemInspector {
    private static let vpnAppCandidates: [(bundlePrefix: String, displayName: String)] = [
        ("happ", "Happ"),
        ("wireguard", "WireGuard"),
        ("amneziavpn", "AmneziaVPN"),
        ("outline", "Outline"),
        ("adguard.mac.vpn", "AdGuard VPN"),
        ("protonvpn", "Proton VPN"),
        ("mullvad", "Mullvad VPN"),
        ("tailscale", "Tailscale"),
        ("tunnelblick", "Tunnelblick"),
        ("openvpn", "OpenVPN"),
        ("hiddify", "Hiddify"),
        ("nekoray", "Nekoray"),
        ("clash", "Clash"),
        ("v2ray", "v2rayN"),
        ("sing-box", "Sing-box"),
        ("sfa.mac", "Sing-box"),
    ]

    nonisolated static func networkServiceLoaded() async -> Bool {
        let result = await runProcess("/bin/launchctl", arguments: ["print", "system/" + NetworkAccess.daemonLabel],
                                      timeout: .seconds(2))
        return result?.status == 0
    }

    nonisolated static func runProcess(
        _ executable: String,
        arguments: [String],
        timeout: Duration = .seconds(5)
    ) async -> (status: Int32, stdout: String)? {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let worker = Task.detached(priority: .utility) { () -> (Int32, String)? in
            guard !Task.isCancelled else { return nil }
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice

            let (events, continuation) = AsyncStream<Int32>.makeStream()
            process.terminationHandler = { finished in
                continuation.yield(finished.terminationStatus)
                continuation.finish()
            }
            do {
                try process.run()
                try? output.fileHandleForWriting.close()
            } catch {
                try? output.fileHandleForWriting.close()
                try? output.fileHandleForReading.close()
                continuation.finish()
                return nil
            }

            let reader = output.fileHandleForReading
            let readTask = Task.detached(priority: .utility) {
                reader.readDataToEndOfFile()
            }

            let status: Int32? = await withTaskGroup(of: Int32?.self) { group in
                group.addTask {
                    var iterator = events.makeAsyncIterator()
                    return await iterator.next()
                }
                group.addTask {
                    try? await Task.sleep(for: timeout)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }

            if status == nil || Task.isCancelled {
                if process.isRunning {
                    process.terminate()
                    try? await Task.sleep(for: .milliseconds(150))
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
                _ = await readTask.value
                try? reader.close()
                return nil
            }

            let data = await readTask.value
            try? reader.close()
            return (status!, String(decoding: data, as: UTF8.self))
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    nonisolated static func parseLsofOutput(_ text: String, currentUID: uid_t) -> (pid: pid_t, name: String, uid: uid_t)? {
        var pid: pid_t?
        var name = ""
        var uid: uid_t = currentUID
        for rawLine in text.split(whereSeparator: \.isNewline) {
            guard let prefix = rawLine.first else { continue }
            let value = String(rawLine.dropFirst())
            switch prefix {
            case "p":
                if let existing = pid {
                    return (existing, name, uid)
                }
                pid = pid_t(value)
            case "c":
                if pid != nil { name = value }
            case "u":
                if pid != nil, let parsed = uid_t(value) { uid = parsed }
            default:
                continue
            }
        }
        if let pid { return (pid, name, uid) }
        return nil
    }

    nonisolated static func inspectPortHolder(_ port: UInt16, currentUID: uid_t = getuid()) async -> PortHolder? {
        guard let lsof = await runProcess("/usr/sbin/lsof", arguments: ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-F", "pcun"], timeout: .seconds(3)),
              lsof.status == 0,
              let parsed = parseLsofOutput(lsof.stdout, currentUID: currentUID) else {
            return nil
        }
        let executable = processExecutable(parsed.pid)
        return PortHolder(
            pid: parsed.pid,
            name: parsed.name,
            command: executable ?? parsed.name,
            ownedByCurrentUser: parsed.uid == currentUID,
            isKonturProcess: parsed.uid == currentUID && orphanInfo(parsed.pid) != nil &&
                executable.map(isKonturExecutable) == true
        )
    }

    nonisolated static func parsePSOutput(
        _ text: String,
        managedPIDs: Set<pid_t>,
        currentPID: pid_t,
        currentUID: uid_t,
        executableForPID: (pid_t) -> String? = processExecutable
    ) -> [OrphanProcess] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, let pid = pid_t(fields[0]), let ppid = pid_t(fields[1]),
                  let uid = uid_t(fields[2]), uid == currentUID, pid > 1, ppid == 1,
                  pid != currentPID, !managedPIDs.contains(pid),
                  let executable = executableForPID(pid), isKonturExecutable(executable) else { return nil }
            let name = URL(fileURLWithPath: executable).lastPathComponent
            return OrphanProcess(pid: pid, ppid: ppid, uid: uid, name: name, command: executable)
        }
    }

    nonisolated static func processExecutable(_ pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
    }

    nonisolated static func orphanInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_ppid == 1, info.pbi_uid == getuid() else { return nil }
        return info
    }

    nonisolated private static func isKonturExecutable(_ path: String) -> Bool {
        let executables = [
            "/Kontur.app/Contents/MacOS/EngineRunner",
            "/Kontur.app/Contents/Resources/tpws",
            "/Kontur.app/Contents/Resources/TG/Python/bin/python3.12",
        ]
        return path.hasPrefix("/") && executables.contains(where: { path.hasSuffix($0) })
    }

    nonisolated static func detectOrphanedProcesses(
        managedPIDs: Set<pid_t>,
        currentPID: pid_t = getpid(),
        currentUID: uid_t = getuid()
    ) async -> [OrphanProcess] {
        guard let ps = await runProcess("/bin/ps", arguments: ["-axo", "pid=,ppid=,uid="], timeout: .seconds(3)),
              ps.status == 0 else { return [] }
        return parsePSOutput(ps.stdout, managedPIDs: managedPIDs, currentPID: currentPID, currentUID: currentUID)
    }

    nonisolated static func parseScutilNCList(_ text: String, serviceID: String) -> String? {
        guard UUID(uuidString: serviceID) != nil else { return nil }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            guard let status = rawLine.range(of: "(Connected)") else { continue }
            let entry = rawLine[status.upperBound...]
            guard entry.split(whereSeparator: \.isWhitespace).first?.lowercased() == serviceID.lowercased(),
                  let firstQuote = entry.firstIndex(of: "\""),
                  let lastQuote = entry[entry.index(after: firstQuote)...].firstIndex(of: "\"") else { continue }
            let name = String(entry[entry.index(after: firstQuote)..<lastQuote])
            if !name.isEmpty { return name }
        }
        return nil
    }

    nonisolated static func detectNativeVPNService(serviceID: String?) async -> String? {
        guard let serviceID, UUID(uuidString: serviceID) != nil,
              let result = await runProcess("/usr/sbin/scutil", arguments: ["--nc", "list"], timeout: .seconds(3)),
              result.status == 0 else { return nil }
        return parseScutilNCList(result.stdout, serviceID: serviceID)
    }

    nonisolated static func checkDirectInternetReachable() async -> Bool {
        let targets = [
            "https://captive.apple.com/hotspot-detect.html",
            "https://ya.ru/generate_204",
        ]
        for url in targets {
            guard !Task.isCancelled else { return true }
            if let res = await runProcess("/usr/bin/curl", arguments: [
                "-q", "--silent", "--output", "/dev/null", "--write-out", "%{http_code}",
                "--noproxy", "*", "--connect-timeout", "3", "--max-time", "4", url
            ], timeout: .seconds(5)), res.status == 0 {
                let code = Int(res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                if (200..<400).contains(code) { return true }
            }
        }
        return false
    }

    @MainActor
    static func detectRunningVPNApp(named expectedName: String? = nil) -> (name: String, app: NSRunningApplication)? {
        let running = NSWorkspace.shared.runningApplications
        for candidate in vpnAppCandidates {
            if let app = running.first(where: { app in
                guard expectedName == nil || app.localizedName == expectedName else { return false }
                let bid = (app.bundleIdentifier ?? "").lowercased()
                let name = (app.localizedName ?? "").lowercased()
                return bid.contains(candidate.bundlePrefix) || name.contains(candidate.displayName.lowercased())
            }) {
                return (app.localizedName ?? candidate.displayName, app)
            }
        }
        return nil
    }

    nonisolated static func inspectComponents(resources: URL, launcher: URL) -> (missing: [String], nonExecutable: [String]) {
        let files = FileManager.default
        let executableTargets = [
            launcher.path,
            resources.appendingPathComponent("tpws").path,
            resources.appendingPathComponent("TG/Python/bin/python3.12").path,
        ]
        let readableTargets = [
            resources.appendingPathComponent("TG/Resources/bootstrap.py").path,
        ]
        var missing: [String] = []
        var nonExec: [String] = []

        for path in executableTargets {
            if !files.fileExists(atPath: path) {
                missing.append(path)
            } else if !files.isExecutableFile(atPath: path) {
                nonExec.append(path)
            }
        }
        for path in readableTargets where !files.fileExists(atPath: path) || !files.isReadableFile(atPath: path) {
            missing.append(path)
        }
        return (missing, nonExec)
    }
}

@MainActor
final class RepairCoordinator: ObservableObject {
    @Published private(set) var scanning = false
    @Published private(set) var repairing = false
    @Published private(set) var report: RepairReport?
    @Published private(set) var steps: [RepairStepLog] = []
    @Published private(set) var outcome: RepairOutcome?
    @Published private(set) var quickProposal: QuickRepairProposal?
    @Published private(set) var hasActiveProblem = false
    @Published private(set) var dismissedJustNow = false

    let engines: [Engine]
    private let openInstaller: @MainActor () -> Void
    private let openActivity: @MainActor () -> Void

    private var cancellables: Set<AnyCancellable> = []
    private var quickCheckTask: Task<Void, Never>?
    private var quickCheckPending = false
    private var repairTask: Task<Void, Never>?
    private var dismissedSignature: String?
    private var lastEvaluatedSignature: String?
    private var activeScanCount = 0
    private var scanToken: UInt64 = 0

#if AUTO_REPAIR_TEST
    var inspectForTest: (() -> RepairReport)?
    var performForTest: ((RepairActionKind) -> ActionResult)?
#endif

    init(
        engines: [Engine],
        openInstaller: @escaping @MainActor () -> Void,
        openActivity: @escaping @MainActor () -> Void
    ) {
        self.engines = engines
        self.openInstaller = openInstaller
        self.openActivity = openActivity

        for engine in engines {
            engine.objectWillChange
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    self?.scheduleQuickEvaluation()
                }
                .store(in: &cancellables)
        }
        scheduleQuickEvaluation()
    }

    func openAndScan(autoStart: Bool) async {
        guard !repairing, !scanning else { return }
        outcome = nil
        steps = []
        if autoStart {
            await runRepair()
        } else {
            await scan(includeInternetCheck: true)
        }
    }

    func dismissQuickProposal() {
        guard let sig = quickProposal?.signature else { return }
        dismissedSignature = sig
        dismissedJustNow = true
        quickProposal = nil
    }

    func resetDismissedConfirmation() {
        dismissedJustNow = false
    }

    func runQuickAction(actions: [RepairActionKind]) async {
        await runRepair(customActions: actions)
    }

    func cancelRepair() {
        repairTask?.cancel()
    }

    @discardableResult
    func scan(includeInternetCheck: Bool = true) async -> RepairReport {
        activeScanCount += 1
        scanToken &+= 1
        let myToken = scanToken
        scanning = true
        defer {
            activeScanCount -= 1
            scanning = activeScanCount > 0
            if quickCheckPending { scheduleQuickEvaluation() }
        }

        // A foreground scan owns the visible report. Drain any background
        // inspection before launching another set of system utilities.
        quickCheckTask?.cancel()
        await quickCheckTask?.value
        let signature = quickSignature
        let analyzed = await inspect(includeInternetCheck: includeInternetCheck)
        if !Task.isCancelled && myToken == scanToken {
            report = analyzed
            hasActiveProblem = !analyzed.isHealthy
            if let signature, signature == quickSignature {
                publishProposal(analyzed, signature: signature)
            }
        }
        return analyzed
    }

    private func inspect(includeInternetCheck: Bool) async -> RepairReport {
#if AUTO_REPAIR_TEST
        if let inspectForTest { return inspectForTest() }
#endif
        let zapret = engines.first { $0.kind == .zapret } ?? Engine(.zapret, resources: Bundle.main.resourceURL!, launcher: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/EngineRunner"))
        let telegram = engines.first { $0.kind == .telegram } ?? Engine(.telegram, resources: Bundle.main.resourceURL!, launcher: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/EngineRunner"))

        let zapretSnap = EngineSnapshot(engine: zapret)
        let telegramSnap = EngineSnapshot(engine: telegram)
        let components = RepairSystemInspector.inspectComponents(resources: zapret.resources, launcher: zapret.launcher)
        let isInstalled = NetworkAccess.isInstalled
        let primaryIDs = SystemSOCKS.primaryNetworkServiceIDs()
        let vpnRoute = SystemSOCKS.primaryVPNRoute()
        let vpnIface = vpnRoute?.interface
        let vpnAppName = vpnIface != nil ? RepairSystemInspector.detectRunningVPNApp()?.name : nil
        let backupStatus = SystemSOCKS.backupStatus
        let ignorePort: Int?
        if case .valid(_, let backupPort) = backupStatus {
            ignorePort = backupPort
        } else {
            ignorePort = (zapret.requested || zapret.runningPID != nil || zapret.systemRouteReady) ? Int(zapret.port) : nil
        }
        let conflictingProxy = SystemSOCKS.detectConflictingProxies(ignoringLoopbackPort: ignorePort)
        let zapretRouteActive = Int(zapret.port).map { SystemSOCKS.isActive(port: $0) } ?? false
        let managedPIDs = Set(engines.compactMap(\.runningPID))

        var telegramKeyError: String?
        do { _ = try TelegramSecret.existing() }
        catch { telegramKeyError = error.localizedDescription }

        let loaded = await RepairSystemInspector.networkServiceLoaded()
        let daemonStatusBlocked = NetworkAccess.hasPackagedService
            && (!loaded || NetworkAccess.daemonBrokenForBuild || !NetworkAccess.isHelperInstalledForCurrentBuild)
        let usingDirectMode = NetworkAccess.prefersDirectMode || NetworkAccess.activeMode == .direct

        async let nativeVPNTask: String? = RepairSystemInspector.detectNativeVPNService(serviceID: vpnRoute?.serviceID)
        async let internetTask: Bool? = includeInternetCheck && !primaryIDs.isEmpty
            ? RepairSystemInspector.checkDirectInternetReachable()
            : nil
        async let orphansTask = RepairSystemInspector.detectOrphanedProcesses(managedPIDs: managedPIDs)

        var occupied: [Engine.Kind: PortConflictSnapshot] = [:]
        let zapretPortNum = UInt16(zapretSnap.port.trimmingCharacters(in: .whitespacesAndNewlines))
        let tgPortNum = UInt16(telegramSnap.port.trimmingCharacters(in: .whitespacesAndNewlines))
        var blocked = Set([zapretPortNum, tgPortNum].compactMap { $0 })

        for (engine, snap) in [(zapret, zapretSnap), (telegram, telegramSnap)] {
            guard !engine.busy, snap.runningPID == nil,
                  let portNum = UInt16(snap.port.trimmingCharacters(in: .whitespacesAndNewlines)),
                  portNum >= 1024 else { continue }
            let available = await Task.detached(priority: .utility) { Engine.isPortAvailable(portNum) }.value
            if !available {
                let holder = await RepairSystemInspector.inspectPortHolder(portNum)
                if !engine.busy && engine.runningPID == nil && engine.port == snap.port {
                    let kind = engine.kind
                    let blockedSnapshot = blocked
                    let suggested = await Task.detached(priority: .utility) {
                        Engine.findAvailablePort(for: kind, avoiding: blockedSnapshot)
                    }.value
                    if let suggested { blocked.insert(suggested) }
                    occupied[kind] = PortConflictSnapshot(port: portNum, holder: holder, suggestedPort: suggested)
                }
            }
        }

        // A normal scan never needs to bind additional sockets. Occupied
        // ports already have their own suggestion in the conflict above.
        let blockedForDefaults = blocked
        let needsZapret = (zapretPortNum ?? 0) < 1024 || zapretPortNum == tgPortNum
        let needsTelegram = (tgPortNum ?? 0) < 1024
        let freeZapret = needsZapret ? await Task.detached(priority: .utility) {
            Engine.findAvailablePort(for: .zapret, avoiding: blockedForDefaults)
        }.value : nil
        let freeTelegram = needsTelegram ? await Task.detached(priority: .utility) {
            Engine.findAvailablePort(for: .telegram, avoiding: blockedForDefaults)
        }.value : nil

        let snapshot = RepairSnapshot(
            timestamp: Date(),
            isInstalled: isInstalled,
            missingComponents: components.missing,
            nonExecutableComponents: components.nonExecutable,
            hasPrimaryNetworkService: !primaryIDs.isEmpty,
            directInternetReachable: await internetTask,
            vpnInterface: vpnIface,
            nativeVPNService: await nativeVPNTask,
            vpnAppName: vpnAppName,
            backupStatus: backupStatus,
            conflictingProxy: conflictingProxy,
            orphanedProcesses: await orphansTask,
            portOccupied: occupied,
            telegramKeyError: telegramKeyError,
            daemonStatusBlocked: daemonStatusBlocked,
            usingDirectMode: usingDirectMode,
            zapretRouteActive: zapretRouteActive,
            suggestedZapretPort: freeZapret,
            suggestedTelegramPort: freeTelegram,
            zapret: zapretSnap,
            telegram: telegramSnap
        )

        return RepairAnalyzer.analyze(snapshot)
    }

    func runRepair(customActions: [RepairActionKind]? = nil) async {
        guard !repairing, !scanning else { return }
        quickCheckTask?.cancel()
        repairing = true
        outcome = nil
        steps = []
        dismissedJustNow = false

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.executeRepairPipeline(customActions: customActions)
        }
        repairTask = task
        await task.value
        repairTask = nil
        repairing = false
        scheduleQuickEvaluation()
    }

    func showActivityLog() {
        openActivity()
    }

    private func scheduleQuickEvaluation() {
        if !quickCheckPending && quickCheckTask == nil {
            let signature = quickSignature
            let shouldClear = signature == nil && (hasActiveProblem || dismissedSignature != nil || quickProposal != nil)
            guard signature != lastEvaluatedSignature || shouldClear else { return }
        }
        quickCheckPending = true
        guard !scanning, !repairing, quickCheckTask == nil else { return }
        quickCheckTask = Task { [weak self] in
            defer { self?.quickCheckTask = nil }
            while self?.quickCheckPending == true && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250), tolerance: .milliseconds(50))
                guard let self, !Task.isCancelled, !scanning, !repairing else { return }
                quickCheckPending = false
                await evaluateQuickProposal()
            }
        }
    }

    private var quickSignature: String? {
        let signatures = engines.compactMap(\.issueSignature)
        if !signatures.isEmpty { return signatures.joined(separator: "|") }
        guard let zapret = engines.first(where: { $0.kind == .zapret }),
              !zapret.requested, SystemSOCKS.hasBackup else { return nil }
        return "backup:stale"
    }

    private func evaluateQuickProposal() async {
        guard let currentSig = quickSignature else {
            dismissedSignature = nil
            lastEvaluatedSignature = nil
            if dismissedJustNow { dismissedJustNow = false }
            if quickProposal != nil { quickProposal = nil }
            if hasActiveProblem { hasActiveProblem = false }
            return
        }
        guard currentSig != lastEvaluatedSignature else { return }
        if currentSig == dismissedSignature {
            if quickProposal != nil { quickProposal = nil }
            return
        }
        let quickReport = await inspect(includeInternetCheck: false)
        guard !Task.isCancelled, !scanning, !repairing, currentSig == quickSignature else { return }
        let problem = !quickReport.isHealthy
        if hasActiveProblem != problem { hasActiveProblem = problem }
        publishProposal(quickReport, signature: currentSig)
    }

    private func publishProposal(_ quickReport: RepairReport, signature currentSig: String) {
        lastEvaluatedSignature = currentSig
        guard !quickReport.isHealthy, currentSig != dismissedSignature else {
            if quickProposal != nil { quickProposal = nil }
            return
        }
        quickProposal = QuickRepairProposal(
            signature: currentSig,
            headline: quickReport.summaryHeadline,
            proposal: quickReport.summaryProposal,
            target: quickReport.issues.first?.target,
            isError: quickReport.issues.first?.severity == .error
        )
    }

    private func executeRepairPipeline(customActions: [RepairActionKind]?) async {
        var initialReport = await scan(includeInternetCheck: true)
        guard !Task.isCancelled else {
            outcome = .stillBlocked(L10n.text("Auto-repair canceled", "Автопочинка остановлена"))
            return
        }

        var resumeZapret = false
        if customActions == nil,
           !initialReport.issues.contains(where: { $0.actions.contains(.openInstaller) }),
           let vpn = initialReport.issues.first(where: { $0.id == "active-vpn" }),
           let action = vpn.actions.first {
            resumeZapret = vpn.actions.contains(.restartEngine(engine: .zapret))
            var unusedTelegramOffer = false
            let id = beginStep(titleForAction(action))
            switch await perform(action: action, needsTelegramOffer: &unusedTelegramOffer) {
            case .succeeded(let detail):
                finishStep(id, status: .succeeded, detail: detail)
            case .failed(let detail), .skipped(let detail):
                finishStep(id, status: .failed, detail: detail)
                outcome = .stillBlocked(detail)
                return
            }
            initialReport = await scan(includeInternetCheck: true)
            if let blocker = initialReport.issues.first(where: {
                $0.id == "active-vpn" || $0.id == "conflicting-proxy"
            }) {
                outcome = .stillBlocked(blocker.detail)
                return
            }
        }

        var rawActions = customActions ?? initialReport.issues.flatMap(\.actions)
        if resumeZapret && !initialReport.issues.contains(where: { $0.id == "no-network" || $0.id == "no-internet" }) {
            rawActions.append(.restartEngine(engine: .zapret))
        }
        let orderedActions = normalizeActions(rawActions)
        if orderedActions.isEmpty {
            if initialReport.isHealthy {
                outcome = .nothingToFix
            } else {
                outcome = .stillBlocked(initialReport.summaryProposal)
            }
            return
        }

        var hadFailure = false
        var needsTelegramOffer = false
        var hadInteractiveHandoff = false

        repairActions: for action in orderedActions {
            if Task.isCancelled {
                hadFailure = true
                break
            }
            if case .openInstaller = action {
                let id = beginStep(titleForAction(action))
                openInstaller()
                finishStep(id, status: .succeeded, detail: L10n.text("Finish Kontur setup to continue", "Заверши настройку Kontur, чтобы продолжить"))
                hadInteractiveHandoff = true
                break
            }

            let stepTitle = titleForAction(action)
            let id = beginStep(stepTitle)
            let result = await perform(action: action, needsTelegramOffer: &needsTelegramOffer)
            switch result {
            case .succeeded(let detail):
                finishStep(id, status: .succeeded, detail: detail)
            case .failed(let detail):
                finishStep(id, status: .failed, detail: detail)
                hadFailure = true
                if detail == L10n.text("Authorization was canceled", "Авторизация отменена") ||
                    action == .restoreStaleBackup || action == .resetCorruptedBackup {
                    break repairActions
                }
            case .skipped(let detail):
                finishStep(id, status: .skipped, detail: detail)
            }
        }

        if hadInteractiveHandoff {
            outcome = .partial(L10n.text("Finish Kontur setup to continue", "Заверши настройку Kontur, чтобы продолжить"))
            return
        }

        let postReport = await scan(includeInternetCheck: true)
        let hadDegradedPartial = !hadFailure && !postReport.isHealthy && initialReport.issues.first?.id != postReport.issues.first?.id && postReport.issues.allSatisfy { $0.severity == .warning }
        if Task.isCancelled {
            outcome = .stillBlocked(L10n.text("Auto-repair canceled", "Автопочинка остановлена"))
        } else if postReport.isHealthy && !hadFailure {
            dismissedSignature = nil
            dismissedJustNow = false
            quickProposal = nil
            outcome = .fixed(L10n.text("Everything is fixed and verified", "Всё исправлено и проверено"))
        } else if hadDegradedPartial || postReport.issues.count < initialReport.issues.count || (!hadFailure && postReport.isHealthy) {
            outcome = .partial(postReport.isHealthy
                ? L10n.text("Partially fixed", "Частично исправлено")
                : (postReport.issues.first?.detail ?? postReport.summaryHeadline))
        } else {
            outcome = .stillBlocked(steps.first(where: { $0.status == .failed })?.detail ??
                postReport.issues.first?.detail ?? L10n.text("Issue remains", "Проблема осталась"))
        }
    }

    private func normalizeActions(_ actions: [RepairActionKind]) -> [RepairActionKind] {
        var preRestart: [RepairActionKind] = []
        var restartZapret = false
        var restartTelegram = false
        var seenResetBackup = false
        var seenRestoreBackup = false
        var seenClearProxy = false
        var orphanPIDs: [pid_t] = []
        var orphanNames: [String] = []
        var seenFlushReset = false
        var seenFlushDNS = false
        var seenTGKey = false
        var seenInstallHelper = false
        var seenPortSwitch = Set<Engine.Kind>()

        for action in actions {
            switch action {
            case .openInstaller:
                return [.openInstaller]
            case .installNetworkHelper:
                guard !seenInstallHelper else { continue }
                seenInstallHelper = true
                preRestart.append(action)
            case .restartEngine(let engine):
                if engine == .zapret { restartZapret = true }
                else { restartTelegram = true }
            case .resetCorruptedBackup:
                guard !seenResetBackup else { continue }
                seenResetBackup = true
                seenRestoreBackup = true
                preRestart.append(action)
            case .restoreStaleBackup:
                guard !seenRestoreBackup else { continue }
                seenRestoreBackup = true
                preRestart.append(action)
            case .clearConflictingProxy:
                guard !seenClearProxy else { continue }
                seenClearProxy = true
                preRestart.append(action)
            case .killOrphanedKonturProcesses(let pids, let names):
                for pid in pids where !orphanPIDs.contains(pid) { orphanPIDs.append(pid) }
                for name in names where !orphanNames.contains(name) { orphanNames.append(name) }
            case .switchEnginePort(let engine, _, _):
                guard seenPortSwitch.insert(engine).inserted else { continue }
                preRestart.append(action)
            case .flushDNSAndResetProfile:
                guard !seenFlushReset else { continue }
                seenFlushReset = true
                seenFlushDNS = true
                preRestart.append(action)
            case .flushDNS:
                guard !seenFlushDNS else { continue }
                seenFlushDNS = true
                preRestart.append(action)
            case .recreateTelegramKey:
                guard !seenTGKey else { continue }
                seenTGKey = true
                preRestart.append(action)
            default:
                preRestart.append(action)
            }
        }

        if !orphanPIDs.isEmpty {
            preRestart.insert(.killOrphanedKonturProcesses(pids: orphanPIDs, names: orphanNames), at: 0)
        }
        if restartZapret { preRestart.append(.restartEngine(engine: .zapret)) }
        if restartTelegram { preRestart.append(.restartEngine(engine: .telegram)) }
        return preRestart
    }

    enum ActionResult {
        case succeeded(String)
        case failed(String)
        case skipped(String)
    }

    private func perform(action: RepairActionKind, needsTelegramOffer: inout Bool) async -> ActionResult {
#if AUTO_REPAIR_TEST
        if let performForTest { return performForTest(action) }
#endif
        let zapret = engines.first { $0.kind == .zapret }
        let telegram = engines.first { $0.kind == .telegram }

        switch action {
        case .openInstaller:
            openInstaller()
            return .succeeded(L10n.text("Installer opened", "Открыт установщик"))

        case .installNetworkHelper:
            guard NetworkAccess.isInstalled else {
                openInstaller()
                return .failed(L10n.text("Move Kontur to Applications first", "Сначала перенеси Kontur в «Программы»"))
            }
            guard NetworkAccess.hasPackagedService, !NetworkAccess.prefersDirectMode else {
                return .skipped(L10n.text("Direct mode active", "Используется прямой режим"))
            }
            if await NetworkAccess.isHelperReadyForCurrentBuild() {
                NetworkAccess.resetDaemonFallback()
                return .succeeded(L10n.text("Network service is ready", "Сетевая служба готова"))
            }
            do {
                try await NetworkAccess.installPrivilegedHelper()
                zapret?.appendRepairNote(L10n.text("Installed Kontur network service", "Сетевая служба Kontur установлена"))
                return .succeeded(L10n.text("Network service installed", "Сетевая служба установлена"))
            } catch is CancellationError {
                return .failed(L10n.text("Canceled", "Отменено"))
            } catch let error as SystemSOCKS.Failure {
                return .failed(error.localizedDescription)
            } catch {
                zapret?.appendRepairNote(error.localizedDescription)
                NetworkAccess.markDaemonUnavailable()
                return .succeeded(L10n.text("Falling back to Direct Mode (Touch ID)", "Переход в прямой режим (Touch ID)"))
            }

        case .fixComponentPermissions(let paths):
            var failedPaths: [String] = []
            for path in paths {
                do {
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
                } catch {
                    failedPaths.append(URL(fileURLWithPath: path).lastPathComponent)
                }
            }
            if failedPaths.isEmpty {
                zapret?.appendRepairNote(L10n.text("Restored execute permissions", "Восстановлены права на запуск компонентов"))
                return .succeeded(L10n.text("Execute permissions restored", "Права на выполнение восстановлены"))
            }
            return .failed(L10n.text("Could not change permissions for: \(failedPaths.joined(separator: ", "))",
                                     "Нет прав изменить доступ к: \(failedPaths.joined(separator: ", "))"))

        case .disconnectNativeVPN(let serviceName):
            guard let route = SystemSOCKS.primaryVPNRoute() else {
                return .succeeded(L10n.text("VPN tunnel disconnected", "VPN-туннель отключён"))
            }
            guard let serviceID = route.serviceID,
                  await RepairSystemInspector.detectNativeVPNService(serviceID: serviceID) == serviceName,
                  SystemSOCKS.primaryVPNRoute()?.serviceID == serviceID else {
                return .failed(L10n.text("The VPN route changed. Scan again.", "Маршрут VPN изменился. Запусти проверку снова."))
            }
            _ = await RepairSystemInspector.runProcess("/usr/sbin/scutil", arguments: ["--nc", "stop", serviceID], timeout: .seconds(5))
            return await waitForVPNRelease(name: serviceName)

        case .waitForVPNDisconnect(let appName, let interface):
            if let route = SystemSOCKS.primaryVPNRoute(), route.interface == interface {
                let detected = appName.flatMap { RepairSystemInspector.detectRunningVPNApp(named: $0) }
                if detected?.app.activate(options: []) != true,
                   let settings = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
                    NSWorkspace.shared.open(settings)
                }
            }
            return await waitForVPNRelease(name: appName)

        case .resetCorruptedBackup:
            await zapret?.stopAndWait(allowNetworkInteraction: true)
            let ownedPorts = Set([zapret.flatMap { Int($0.port) }, zapret?.lastRoutedPort].compactMap { $0 })
            let routedServices = zapret?.activeRoutedServices ?? []
            do {
                try await Task.detached(priority: .userInitiated) {
                    SystemSOCKS.resetAuthorization()
                    try SystemSOCKS.forceResetStaleBackup(ports: ownedPorts, services: routedServices, allowInteraction: true)
                }.value
                zapret?.appendRepairNote(L10n.text("Cleared corrupted proxy backup", "Очищена повреждённая резервная копия прокси"))
                return .succeeded(L10n.text("Backup cleaned and route reset", "Запись очищена, маршрут сброшен"))
            } catch {
                return .failed(error.localizedDescription)
            }

        case .restoreStaleBackup:
            guard let zapret else { return .skipped("") }
            guard await zapret.restoreNetworkForRepair(waitForSupervisor: true, allowInteraction: true) else {
                return .failed(Task.isCancelled ? L10n.text("Canceled", "Отменено") : zapret.state.label)
            }
            zapret.appendRepairNote(L10n.text("Restored macOS network route", "Восстановлен сетевой маршрут macOS"))
            return .succeeded(L10n.text("Network settings restored", "Сетевые настройки восстановлены"))

        case .clearConflictingProxy(let summary):
            await zapret?.stopAndWait()
            do {
                try await Task.detached(priority: .userInitiated) {
                    SystemSOCKS.resetAuthorization()
                    try SystemSOCKS.clearConflictingProxies(allowInteraction: true)
                }.value
                zapret?.appendRepairNote(L10n.text("Cleared conflicting proxy (\(summary))", "Отключён мешающий прокси (\(summary))"))
                return .succeeded(L10n.text("System proxies cleared", "Системные прокси отключены"))
            } catch {
                return .failed(error.localizedDescription)
            }

        case .killOrphanedKonturProcesses(let pids, _):
            let managedPIDs = Set(engines.compactMap(\.runningPID))
            let freshOrphans = await RepairSystemInspector.detectOrphanedProcesses(managedPIDs: managedPIDs)
            let selected = Set(pids)
            let verified = freshOrphans.compactMap { process -> (process: OrphanProcess, identity: proc_bsdinfo)? in
                guard selected.contains(process.pid), let identity = RepairSystemInspector.orphanInfo(process.pid) else { return nil }
                return (process, identity)
            }
            guard !verified.isEmpty else {
                return .skipped(L10n.text("No stale processes remaining", "Зависших процессов уже нет"))
            }
            guard !Task.isCancelled else { return .failed(L10n.text("Canceled", "Отменено")) }

            func stillOwnsPID(_ entry: (process: OrphanProcess, identity: proc_bsdinfo)) -> Bool {
                let pid = entry.process.pid
                guard let info = RepairSystemInspector.orphanInfo(pid),
                      info.pbi_start_tvsec == entry.identity.pbi_start_tvsec,
                      info.pbi_start_tvusec == entry.identity.pbi_start_tvusec,
                      !engines.contains(where: { $0.runningPID == pid }) else { return false }
                return RepairSystemInspector.processExecutable(pid) == entry.process.command
            }

            for entry in verified where stillOwnsPID(entry) { kill(entry.process.pid, SIGTERM) }
            let deadline = ContinuousClock.now + .seconds(2)
            while verified.contains(where: stillOwnsPID) && ContinuousClock.now < deadline {
                if Task.isCancelled { return .failed(L10n.text("Canceled", "Отменено")) }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled else { return .failed(L10n.text("Canceled", "Отменено")) }
            for entry in verified where stillOwnsPID(entry) {
                if kill(entry.process.pid, SIGKILL) != 0 && errno != ESRCH {
                    let name = entry.process.name
                    return .failed(L10n.text("Could not stop \(name)", "Не удалось завершить \(name)"))
                }
            }
            let names = verified.map(\.process.name).joined(separator: ", ")
            let message = L10n.text("Cleaned up stale Kontur processes: \(names)", "Очищены зависшие процессы Kontur: \(names)")
            zapret?.appendRepairNote(message)
            return .succeeded(message)

        case .switchEnginePort(let kind, let oldPort, let newPort):
            let engine = kind == .zapret ? zapret : telegram
            guard let engine else { return .skipped("") }
            await engine.stopAndWait()
            let blocked = Set(engines.compactMap { other -> UInt16? in
                guard other.kind != kind else { return nil }
                return UInt16(other.port)
            })
            let actualPort: UInt16? = await Task.detached(priority: .utility) {
                if !blocked.contains(newPort) && Engine.isPortAvailable(newPort) {
                    return newPort
                }
                return Engine.findAvailablePort(for: kind, avoiding: blocked)
            }.value
            guard let actualPort else {
                return .failed(L10n.text("No free ports left in range", "Не осталось свободных портов"))
            }
            engine.port = String(actualPort)
            if kind == .telegram {
                engine.clearTelegramSetupOffered()
                needsTelegramOffer = true
            }
            engine.appendRepairNote(L10n.text("Switched port \(oldPort) → \(actualPort)", "Порт переключён: \(oldPort) → \(actualPort)"))
            return .succeeded(L10n.text("Port updated to \(actualPort)", "Порт изменён на \(actualPort)"))

        case .terminatePortHolder(let kind, let port, let holder):
            guard holder.ownedByCurrentUser && holder.pid > 1 && holder.pid != getpid() else {
                return .failed(L10n.text("Process belongs to another user or cannot be terminated safely",
                                         "Процесс запущен от другого пользователя или защищён"))
            }
            let engine = kind == .zapret ? zapret : telegram
            guard let current = await RepairSystemInspector.inspectPortHolder(port),
                  current.pid == holder.pid, current.ownedByCurrentUser,
                  RepairSystemInspector.processExecutable(holder.pid) == holder.command else {
                return .failed(L10n.text("The process holding this port changed. Scan again.",
                                         "Процесс на этом порту изменился. Запусти проверку снова."))
            }
            guard !Task.isCancelled else { return .failed(L10n.text("Canceled", "Отменено")) }
            kill(holder.pid, SIGTERM)
            let deadline = ContinuousClock.now + .seconds(3)
            var freed = false
            while ContinuousClock.now < deadline {
                if Task.isCancelled { return .failed(L10n.text("Canceled", "Отменено")) }
                if Engine.isPortAvailable(port) {
                    freed = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
            if freed {
                engine?.appendRepairNote(L10n.text("Closed \(holder.displayName) to free port \(port)",
                                                   "Завершён \(holder.displayName), порт \(port) свободен"))
                return .succeeded(L10n.text("Port \(port) is now free", "Порт \(port) освобождён"))
            }
            return .failed(L10n.text("\(holder.displayName) did not release port \(port)",
                                     "\(holder.displayName) не освободил порт \(port)"))

        case .recreateTelegramKey:
            await telegram?.stopAndWait()
            do {
                _ = try TelegramSecret.resetAndRecreate()
                telegram?.clearTelegramSetupOffered()
                needsTelegramOffer = true
                telegram?.appendRepairNote(L10n.text("Regenerated Telegram secret key", "Ключ Telegram пересоздан"))
                return .succeeded(L10n.text("Fresh key saved (0600)", "Создан новый ключ"))
            } catch {
                return .failed(error.localizedDescription)
            }

        case .flushDNSAndResetProfile:
            zapret?.resetSavedZapretProfile()
            _ = await RepairSystemInspector.runProcess("/usr/bin/dscacheutil", arguments: ["-flushcache"], timeout: .seconds(3))
            zapret?.appendRepairNote(L10n.text("Flushed DNS cache and reset saved profile", "Очищен кэш DNS и сброшен профиль"))
            return .succeeded(L10n.text("DNS cache flushed, saved profile reset", "Кэш DNS очищен, профиль сброшен"))

        case .flushDNS:
            _ = await RepairSystemInspector.runProcess("/usr/bin/dscacheutil", arguments: ["-flushcache"], timeout: .seconds(3))
            telegram?.appendRepairNote(L10n.text("Flushed DNS cache", "Очищен кэш DNS"))
            return .succeeded(L10n.text("DNS cache flushed", "Кэш DNS очищен"))

        case .restartEngine(let kind):
            guard let engine = (kind == .zapret ? zapret : telegram) else { return .skipped("") }
            return await restartAndVerify(engine: engine, openTelegram: kind == .telegram && needsTelegramOffer)
        }
    }

    private func waitForVPNRelease(name: String?) async -> ActionResult {
        let deadline = ContinuousClock.now + .seconds(30)
        while !Task.isCancelled {
            if SystemSOCKS.primaryVPNRoute() == nil && !SystemSOCKS.primaryNetworkServiceIDs().isEmpty {
                return .succeeded(L10n.text("VPN route released", "Маршрут VPN освобождён"))
            }
            if ContinuousClock.now >= deadline { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if Task.isCancelled { return .failed(L10n.text("Canceled", "Отменено")) }
        guard let interface = SystemSOCKS.primaryVPNInterface() else {
            return .failed(L10n.text("VPN is off, but macOS has not restored the primary network route. Check Wi-Fi or Ethernet and try again.",
                                     "VPN выключен, но macOS ещё не вернула основной маршрут. Проверь Wi-Fi или Ethernet и повтори починку."))
        }
        let app = name ?? "VPN"
        return .failed(L10n.text(
            "macOS still routes traffic through \(interface). Disconnect in \(app), then press Fix again.",
            "macOS всё ещё направляет трафик через \(interface). Отключи туннель в \(app) и снова нажми «Починить»."))
    }

    private func restartAndVerify(engine: Engine, openTelegram: Bool) async -> ActionResult {
        if engine.kind == .zapret && SystemSOCKS.isVPNPrimary() {
            return .failed(L10n.text("VPN is still active", "VPN всё ещё активен"))
        }
        await engine.stopAndWait(timeout: .seconds(6), allowNetworkInteraction: engine.kind == .zapret)
        guard !Task.isCancelled else { return .failed(L10n.text("Canceled", "Отменено")) }
        guard !engine.busy else {
            return .failed(engine.state.label)
        }
        engine.clearFailureState()
        engine.appendRepairNote(L10n.text("Restarting and verifying…", "Перезапуск и проверка…"))
        engine.start(openTelegram: openTelegram, allowNetworkInteraction: engine.kind == .zapret)

        let waitDuration: Duration = engine.kind == .zapret ? .seconds(50) : .seconds(15)
        let deadline = ContinuousClock.now + waitDuration
        while ContinuousClock.now < deadline {
            if Task.isCancelled {
                return .failed(L10n.text("Canceled", "Отменено"))
            }
            if case .failed(let message) = engine.state {
                return .failed(message)
            }
            if engine.state == .off && !engine.busy {
                return .failed(engine.vpnActive
                    ? L10n.text("VPN is active — Zapret cannot start", "Активен VPN — Zapret не может запуститься")
                    : L10n.text("Stopped before verification finished", "Остановлено до завершения проверки"))
            }
            if engine.kind == .zapret {
                if engine.state == .running && engine.systemRouteReady && !engine.selecting,
                   let check = engine.checkResult {
                    if check.passed {
                        return .succeeded(L10n.text("Zapret running on :\(engine.port) · all targets ok",
                                                    "Zapret работает на :\(engine.port) · все цели доступны"))
                    } else if check.answered > 0 {
                        return .succeeded(L10n.text("Zapret running on :\(engine.port) (\(check.answered)/\(check.expected) ok)",
                                                    "Zapret работает на :\(engine.port) (доступно \(check.answered)/\(check.expected))"))
                    }
                }
            } else {
                if engine.state == .running, let check = engine.checkResult {
                    if check.passed {
                        return .succeeded(L10n.text("TG WS Proxy running on :\(engine.port) · DC2 ok",
                                                    "TG WS Proxy работает на :\(engine.port) · DC2 ок"))
                    } else {
                        return .failed(check.detail)
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return .failed(L10n.text("Timed out waiting for verification", "Истекло время ожидания проверки"))
    }

    private func titleForAction(_ action: RepairActionKind) -> String {
        switch action {
        case .openInstaller: L10n.text("Set Up Kontur", "Настройка Kontur")
        case .installNetworkHelper: L10n.text("Set up Kontur network service", "Настройка сетевой службы Kontur")
        case .fixComponentPermissions: L10n.text("Restore component permissions", "Восстановление прав компонентов")
        case .disconnectNativeVPN(let service): L10n.text("Disconnect VPN «\(service)»", "Отключение VPN «\(service)»")
        case .waitForVPNDisconnect(let appName, _):
            appName.map { L10n.text("Waiting for \($0) VPN disconnect…", "Ожидание отключения \($0) VPN…") }
                ?? L10n.text("Waiting for VPN disconnect…", "Ожидание отключения VPN…")
        case .resetCorruptedBackup: L10n.text("Reset corrupted proxy backup", "Сброс повреждённой резервной копии")
        case .restoreStaleBackup: L10n.text("Restore macOS network route", "Восстановление маршрута macOS")
        case .clearConflictingProxy: L10n.text("Disable conflicting system proxy", "Отключение стороннего прокси")
        case .killOrphanedKonturProcesses: L10n.text("Clean up stale Kontur processes", "Очистка зависших процессов")
        case .switchEnginePort(let kind, _, let to): L10n.text("Switch \(kind.name) port to \(to)", "Переключение \(kind.name) на порт \(to)")
        case .terminatePortHolder(_, let port, let holder): L10n.text("Close \(holder.displayName) on port \(port)", "Закрытие \(holder.displayName) (порт \(port))")
        case .recreateTelegramKey: L10n.text("Regenerate Telegram key", "Пересоздание ключа Telegram")
        case .flushDNSAndResetProfile: L10n.text("Flush DNS & reset Zapret profile", "Очистка DNS и сброс профиля")
        case .flushDNS: L10n.text("Flush macOS DNS cache", "Очистка кэша DNS")
        case .restartEngine(let kind): L10n.text("Start & verify \(kind.name)", "Запуск и проверка \(kind.name)")
        }
    }

    private func beginStep(_ title: String) -> UUID {
        let id = UUID()
        steps.append(RepairStepLog(id: id, title: title, status: .running, detail: ""))
        return id
    }

    private func finishStep(_ id: UUID, status: RepairStepLog.Status, detail: String) {
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[index].status = status
        steps[index].detail = detail
    }
}
