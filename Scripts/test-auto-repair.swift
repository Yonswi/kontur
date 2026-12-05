import Darwin
import Foundation

@main
struct AutoRepairTests {
    static func main() async throws {
        verifyHealthyScenario()
        verifyInstallationAndComponents()
        verifyNetworkAndVPNScenarios()
        await verifyVPNRepairPipeline()
        verifyBackupAndConflictingProxy()
        verifyPortConflicts()
        verifyTelegramKeyAndServiceApproval()
        verifyRuntimeDegradedAndPriority()
        verifyParsers()
        try verifyTelegramSecretReset()
        try await verifyLiveSocketInspection()
        verifyPortFinderRanges()
        print("Auto-repair diagnostics, parsers, key recovery and live port inspection passed")
    }

    private static func verifyHealthyScenario() {
        var snap = RepairSnapshot()
        snap.zapret = EngineSnapshot(kind: .zapret, state: .running, requested: true, systemRouteReady: true,
                                     checkPassed: true, checkAnswered: 3, checkExpected: 3, runningPID: 1001)
        snap.telegram = EngineSnapshot(kind: .telegram, state: .running, requested: true,
                                       checkPassed: true, checkAnswered: 1, checkExpected: 1, runningPID: 1002)
        snap.zapretRouteActive = true
        let report = RepairAnalyzer.analyze(snap)
        precondition(report.isHealthy && report.issues.isEmpty)
        precondition(report.checks.allSatisfy { $0.status == .ok })
    }

    private static func verifyInstallationAndComponents() {
        var notInstalled = RepairSnapshot()
        notInstalled.isInstalled = false
        let r1 = RepairAnalyzer.analyze(notInstalled)
        precondition(r1.issues.contains { $0.id == "not-installed" && $0.actions == [.openInstaller] })

        var nonExec = RepairSnapshot()
        nonExec.nonExecutableComponents = ["/Applications/Kontur.app/Contents/Resources/tpws"]
        let r2 = RepairAnalyzer.analyze(nonExec)
        precondition(r2.issues.contains {
            if case .fixComponentPermissions(let paths) = $0.actions.first {
                return paths == nonExec.nonExecutableComponents
            }
            return false
        })

        var missing = RepairSnapshot()
        missing.missingComponents = ["/Applications/Kontur.app/Contents/Resources/tpws"]
        let r3 = RepairAnalyzer.analyze(missing)
        precondition(r3.issues.contains { $0.id == "missing-components" && $0.actions.isEmpty })
    }

    private static func verifyNetworkAndVPNScenarios() {
        // Offline suppresses false runtime failure
        var offline = RepairSnapshot()
        offline.directInternetReachable = false
        offline.zapret = EngineSnapshot(kind: .zapret, state: .failed("Ни один профиль не прошёл проверку связи"), requested: true)
        offline.telegram = EngineSnapshot(kind: .telegram, state: .failed("No DC2 response"), requested: true)
        let rOffline = RepairAnalyzer.analyze(offline)
        precondition(rOffline.issues.contains { $0.id == "no-internet" && $0.actions.isEmpty })
        precondition(!rOffline.issues.contains { $0.id == "zapret-runtime-failed" })
        precondition(!rOffline.issues.contains { $0.id == "telegram-runtime-failed" })

        // Native VPN
        var nativeVPN = RepairSnapshot()
        nativeVPN.vpnInterface = "utun4"
        nativeVPN.nativeVPNService = "Office IPSec"
        nativeVPN.zapret = EngineSnapshot(kind: .zapret, state: .failed("Активен VPN"), requested: false)
        let rNative = RepairAnalyzer.analyze(nativeVPN)
        precondition(rNative.issues.contains {
            $0.id == "active-vpn" && $0.actions == [.disconnectNativeVPN(serviceName: "Office IPSec"), .restartEngine(engine: .zapret)]
        })

        // Third-party VPN
        var appVPN = RepairSnapshot()
        appVPN.vpnInterface = "utun225"
        appVPN.vpnAppName = "Happ"
        appVPN.zapret = EngineSnapshot(kind: .zapret, state: .failed("Активен VPN"), requested: false)
        let rApp = RepairAnalyzer.analyze(appVPN)
        precondition(rApp.issues.contains {
            $0.id == "active-vpn" && $0.actions == [.waitForVPNDisconnect(appName: "Happ", interface: "utun225"), .restartEngine(engine: .zapret)]
        })
    }

    @MainActor
    private static func verifyVPNRepairPipeline() async {
        var before = RepairSnapshot()
        before.vpnInterface = "utun225"
        before.vpnAppName = "Happ"
        before.zapret = EngineSnapshot(kind: .zapret, state: .failed("VPN"), requested: false)
        var after = before
        after.vpnInterface = nil
        after.vpnAppName = nil
        after.backupStatus = .valid(service: "physical-network", port: 10880)
        after.zapret = EngineSnapshot(kind: .zapret, state: .failed("SOCKS route not released"),
                                      requested: false, runningPID: 9001)
        after.zapretRouteActive = true
        var daemonRoute = after
        daemonRoute.backupStatus = .none
        precondition(RepairAnalyzer.analyze(daemonRoute).issues.contains {
            $0.id == "stale-backup" && $0.actions.contains(.restoreStaleBackup)
        })
        let healthy = RepairAnalyzer.analyze(RepairSnapshot())
        let wait: RepairActionKind = .waitForVPNDisconnect(appName: "Happ", interface: "utun225")

        for run in 1...2 {
            let coordinator = RepairCoordinator(engines: [], openInstaller: {}, openActivity: {})
            var reports = [RepairAnalyzer.analyze(before), RepairAnalyzer.analyze(after), healthy]
            var actions: [RepairActionKind] = []
            coordinator.inspectForTest = { reports.removeFirst() }
            coordinator.performForTest = { action in
                actions.append(action)
                return .succeeded("OK")
            }
            await coordinator.runRepair()
            precondition(actions == [wait, .restoreStaleBackup, .restartEngine(engine: .zapret)])
            precondition(reports.isEmpty)
            guard case .fixed = coordinator.outcome else { preconditionFailure("VPN repair run \(run) did not finish") }
            print("VPN repair run \(run): waits for route release, rescans, restores SOCKS and verifies restart")
        }

        let blocked = RepairCoordinator(engines: [], openInstaller: {}, openActivity: {})
        blocked.inspectForTest = { RepairAnalyzer.analyze(before) }
        blocked.performForTest = { action in
            precondition(action == wait, "Tried to change network settings while VPN was still active")
            return .failed("Tunnel still owns the route")
        }
        await blocked.runRepair()
        precondition(blocked.outcome == .stillBlocked("Tunnel still owns the route"))

        let denied = RepairCoordinator(engines: [], openInstaller: {}, openActivity: {})
        denied.inspectForTest = { RepairAnalyzer.analyze(after) }
        denied.performForTest = { action in
            precondition(action == .restoreStaleBackup, "Restarted Zapret after route restoration failed")
            return .failed("Network access denied")
        }
        await denied.runRepair()
        precondition(denied.outcome == .stillBlocked("Network access denied"))

        var conflict = after
        conflict.conflictingProxy = SystemSOCKS.ConflictingProxyInfo(serviceID: "physical-network", activeKinds: ["PAC"])
        let cautious = RepairCoordinator(engines: [], openInstaller: {}, openActivity: {})
        var conflictingReports = [RepairAnalyzer.analyze(before), RepairAnalyzer.analyze(conflict)]
        cautious.inspectForTest = { conflictingReports.removeFirst() }
        cautious.performForTest = { action in
            precondition(action == wait, "Cleared a newly discovered foreign proxy without confirmation")
            return .succeeded("VPN is off")
        }
        await cautious.runRepair()
        guard case .stillBlocked = cautious.outcome else { preconditionFailure("Foreign proxy was not surfaced") }

        var notInstalled = before
        notInstalled.isInstalled = false
        let installer = RepairCoordinator(engines: [], openInstaller: {}, openActivity: {})
        installer.inspectForTest = { RepairAnalyzer.analyze(notInstalled) }
        installer.performForTest = { _ in preconditionFailure("Tried to change VPN before opening the installer") }
        await installer.runRepair()
        guard case .partial = installer.outcome else { preconditionFailure("Installer handoff was skipped") }
    }

    private static func verifyBackupAndConflictingProxy() {
        var corrupted = RepairSnapshot()
        corrupted.backupStatus = .corrupted
        corrupted.zapret = EngineSnapshot(kind: .zapret, state: .failed("Сохранённые настройки сети повреждены"))
        let rCorrupt = RepairAnalyzer.analyze(corrupted)
        precondition(rCorrupt.issues.contains {
            $0.id == "corrupted-backup" && $0.actions == [.resetCorruptedBackup, .restartEngine(engine: .zapret)]
        })

        var stale = RepairSnapshot()
        stale.backupStatus = .valid(service: "Wi-Fi", port: 10880)
        stale.zapret = EngineSnapshot(kind: .zapret, state: .off)
        let rStale = RepairAnalyzer.analyze(stale)
        precondition(rStale.issues.contains { $0.id == "stale-backup" && $0.actions == [.restoreStaleBackup] })

        var proxy = RepairSnapshot()
        proxy.conflictingProxy = SystemSOCKS.ConflictingProxyInfo(serviceID: "Wi-Fi", activeKinds: ["HTTP 127.0.0.1:10809"])
        proxy.zapret = EngineSnapshot(kind: .zapret, state: .failed("В активной сети уже настроен системный прокси"))
        let rProxy = RepairAnalyzer.analyze(proxy)
        precondition(rProxy.issues.contains {
            $0.id == "conflicting-proxy" && $0.actions == [.clearConflictingProxy(summary: "HTTP 127.0.0.1:10809"), .restartEngine(engine: .zapret)]
        })
    }

    private static func verifyPortConflicts() {
        // Kontur orphan holding port
        var konturBusy = RepairSnapshot()
        let orphanHolder = PortHolder(pid: 8888, name: "tpws", command: "/Applications/Kontur.app/Contents/Resources/tpws --port=10880",
                                      ownedByCurrentUser: true, isKonturProcess: true)
        konturBusy.portOccupied[.zapret] = PortConflictSnapshot(port: 10880, holder: orphanHolder, suggestedPort: 10881)
        konturBusy.zapret = EngineSnapshot(kind: .zapret, state: .failed("Порт 10880 занят"))
        let rKontur = RepairAnalyzer.analyze(konturBusy)
        precondition(rKontur.issues.contains {
            $0.id == "port-kontur-zapret" && $0.actions == [.killOrphanedKonturProcesses(pids: [8888], names: ["tpws"]), .restartEngine(engine: .zapret)]
        })

        // Third-party user-owned app holding port -> safe switch default + explicit kill alternative
        var thirdPartyUser = RepairSnapshot()
        let userHolder = PortHolder(pid: 9999, name: "TgWsProxy", command: "/Applications/TgWsProxy.app/Contents/MacOS/TgWsProxy",
                                    ownedByCurrentUser: true, isKonturProcess: false)
        thirdPartyUser.portOccupied[.telegram] = PortConflictSnapshot(port: 1443, holder: userHolder, suggestedPort: 11443)
        thirdPartyUser.telegram = EngineSnapshot(kind: .telegram, state: .failed("Порт 1443 занят или недоступен"), port: "1443")
        let rUser = RepairAnalyzer.analyze(thirdPartyUser)
        let tgIssue = rUser.issues.first { $0.id == "port-busy-telegram" }
        precondition(tgIssue != nil)
        precondition(tgIssue?.actions == [.switchEnginePort(engine: .telegram, from: "1443", to: 11443), .restartEngine(engine: .telegram)])
        precondition(tgIssue?.alternative?.actions == [.terminatePortHolder(engine: .telegram, port: 1443, holder: userHolder), .restartEngine(engine: .telegram)])

        // Root / unknown holder holding port -> port switch only, NO kill alternative
        var rootBusy = RepairSnapshot()
        rootBusy.portOccupied[.zapret] = PortConflictSnapshot(port: 10808, holder: nil, suggestedPort: 10880)
        rootBusy.zapret = EngineSnapshot(kind: .zapret, state: .failed("Порт 10808 занят"), port: "10808")
        let rRoot = RepairAnalyzer.analyze(rootBusy)
        let rootIssue = rRoot.issues.first { $0.id == "port-busy-zapret" }
        precondition(rootIssue?.actions == [.switchEnginePort(engine: .zapret, from: "10808", to: 10880), .restartEngine(engine: .zapret)])
        precondition(rootIssue?.alternative == nil)
    }

    private static func verifyTelegramKeyAndServiceApproval() {
        var badKey = RepairSnapshot()
        badKey.telegramKeyError = "Corrupted secret"
        badKey.telegram = EngineSnapshot(kind: .telegram, state: .failed("Не удалось прочитать или сохранить ключ Telegram"))
        let rKey = RepairAnalyzer.analyze(badKey)
        precondition(rKey.issues.contains { $0.id == "telegram-key" && $0.actions == [.recreateTelegramKey, .restartEngine(engine: .telegram)] })

        var approvalStuck = RepairSnapshot()
        approvalStuck.daemonStatusBlocked = true
        approvalStuck.usingDirectMode = false
        approvalStuck.zapret = EngineSnapshot(kind: .zapret, state: .off, waitingForApproval: true)
        let rApproval = RepairAnalyzer.analyze(approvalStuck)
        precondition(rApproval.issues.contains { $0.id == "network-service-blocked" && $0.actions == [.enableDirectNetworkMode, .restartEngine(engine: .zapret)] })
    }

    private static func verifyRuntimeDegradedAndPriority() {
        var degraded = RepairSnapshot()
        degraded.zapret = EngineSnapshot(kind: .zapret, state: .running, requested: true, systemRouteReady: true,
                                         checkPassed: false, checkAnswered: 1, checkExpected: 3, unavailableTargets: ["Discord"], runningPID: 300)
        degraded.zapretRouteActive = true
        let rDeg = RepairAnalyzer.analyze(degraded)
        precondition(rDeg.issues.contains { $0.id == "zapret-degraded" && $0.actions == [.flushDNSAndResetProfile, .restartEngine(engine: .zapret)] })

        // Root cause suppresses runtime fallback AND sorts first
        var multi = RepairSnapshot()
        multi.conflictingProxy = SystemSOCKS.ConflictingProxyInfo(serviceID: "Wi-Fi", activeKinds: ["HTTP 127.0.0.1:9000"])
        multi.zapret = EngineSnapshot(kind: .zapret, state: .failed("В активной сети уже настроен системный прокси"))
        multi.telegram = EngineSnapshot(kind: .telegram, state: .running, requested: true, checkPassed: false, runningPID: 400)
        let rMulti = RepairAnalyzer.analyze(multi)
        precondition(rMulti.issues.first?.id == "conflicting-proxy")
        precondition(rMulti.issues.contains { $0.id == "telegram-degraded" })
    }

    private static func verifyParsers() {
        let lsofText = "p42150\ncpython3.12\nu501\nf3\nn127.0.0.1:10880\n"
        let parsedLsof = RepairSystemInspector.parseLsofOutput(lsofText, currentUID: 501)
        precondition(parsedLsof?.pid == 42150 && parsedLsof?.name == "python3.12" && parsedLsof?.uid == 501)

        let psText = """
          100     1   501
          200   100   501
          201   200   501
          300   100   501
          400     1   501
          500     1     0
          600     1   501
          700   800   501
        """
        let orphans = RepairSystemInspector.parsePSOutput(
            psText, managedPIDs: [200], currentPID: 100, currentUID: 501,
            executableForPID: { pid in
                pid == 600 ? "/bin/zsh" : "/Applications/Kontur.app/Contents/Resources/tpws"
            }
        )
        precondition(orphans.count == 1 && orphans[0].pid == 400 && orphans[0].name == "tpws")

        let scutilText = """
        Available network connection services in the current set (*=enabled):
        * (Disconnected)   11111111-1111-1111-1111-111111111111 IPSec              "Home VPN"                       [IPSec]
        * (Connected)      22222222-2222-2222-2222-222222222222 IPSec              "Work IKEv2"                     [IPSec]
        """
        let otherConnected = #"* (Connected) 33333333-3333-3333-3333-333333333333 IPSec "Other VPN""#
        let list = otherConnected + "\n" + scutilText
        precondition(RepairSystemInspector.parseScutilNCList(list, serviceID: "22222222-2222-2222-2222-222222222222") == "Work IKEv2")
        precondition(RepairSystemInspector.parseScutilNCList(list, serviceID: "11111111-1111-1111-1111-111111111111") == nil)
        precondition(RepairSystemInspector.parseScutilNCList(list, serviceID: "44444444-4444-4444-4444-444444444444") == nil)
    }

    private static func verifyTelegramSecretReset() throws {
        let files = FileManager.default
        let tempDir = files.temporaryDirectory.appendingPathComponent("kontur-repair-key-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: tempDir) }

        let keyURL = tempDir.appendingPathComponent("telegram.key")
        try Data("not-a-valid-key".utf8).write(to: keyURL)

        var threw = false
        do { _ = try TelegramSecret.existing(in: tempDir) }
        catch { threw = true }
        precondition(threw)

        let recreated = try TelegramSecret.resetAndRecreate(in: tempDir)
        let loaded = try TelegramSecret.existing(in: tempDir)
        precondition(recreated.count == 32 && loaded == recreated)

        // Symlink trap must be unlinked without touching target file
        let decoy = tempDir.appendingPathComponent("decoy.txt")
        try Data("keep-me".utf8).write(to: decoy)
        try files.removeItem(at: keyURL)
        try files.createSymbolicLink(at: keyURL, withDestinationURL: decoy)

        let safeKey = try TelegramSecret.resetAndRecreate(in: tempDir)
        let decoyContent = try String(contentsOf: decoy, encoding: .utf8)
        precondition(safeKey.count == 32 && decoyContent == "keep-me")
    }

    private static func verifyLiveSocketInspection() async throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        precondition(fd >= 0)
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in(
            sin_len: UInt8(MemoryLayout<sockaddr_in>.size),
            sin_family: sa_family_t(AF_INET),
            sin_port: 0,
            sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")),
            sin_zero: (0, 0, 0, 0, 0, 0, 0, 0)
        )
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        precondition(bound && listen(fd, 1) == 0)

        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        var actual = sockaddr_in()
        let gotName = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len) == 0
            }
        }
        precondition(gotName)
        let port = UInt16(bigEndian: actual.sin_port)

        precondition(!Engine.isPortAvailable(port))
        let holder = await RepairSystemInspector.inspectPortHolder(port)
        precondition(holder?.pid == getpid() && holder?.ownedByCurrentUser == true && holder?.isKonturProcess == false)

        close(fd)
        precondition(Engine.isPortAvailable(port))
    }

    private static func verifyPortFinderRanges() {
        if let zapretFree = Engine.findAvailablePort(for: .zapret, avoiding: []) {
            precondition((10880...10950).contains(zapretFree))
        }
        if let tgFree = Engine.findAvailablePort(for: .telegram, avoiding: []) {
            precondition((11443...11520).contains(tgFree))
        }
    }
}
