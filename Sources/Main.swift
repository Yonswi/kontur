import AppKit
import Combine
import Darwin
import QuartzCore
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsRouter: ObservableObject {
    @Published var selectedTab: Int

    init(tab: Int) { selectedTab = tab }
}

@MainActor
final class MenuController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private lazy var status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let hosting = NSHostingController(rootView: AnyView(EmptyView()))
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var spaceObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var anchorTimer: Timer?
    private var returnToRepair = false
    private var instanceLock: Int32 = -1
    private lazy var engines = Engine.Kind.allCases.map {
        Engine($0, resources: Bundle.main.resourceURL!,
               launcher: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/EngineRunner"))
    }
    private lazy var repair = RepairCoordinator(
        engines: engines,
        openInstaller: { [weak self] in
            guard let self else { return }
            popover.performClose(nil)
            if NetworkAccess.isInstalled {
                engines.first { $0.kind == .zapret }?.startFromMenu(approveService: true, openNetworkSettings: showNetworkGuide)
            } else {
                showNetworkGuide()
            }
        },
        openActivity: { [weak self] in
            self?.showSettings(tab: 1)
        }
    )
    private var networkGuide: NSPanel?
    private var quitting = false
    private var launchInstalled: [String]?
    private var pendingUpdate: (directory: URL, resume: [String])?
    private lazy var updates = UpdateController { [weak self] directory in
        guard let self, !quitting, pendingUpdate == nil else { throw UpdateError.installationFailed }
        let active = engines.filter(\.requested)
        let resume = active.map { $0.kind == .zapret ? Self.resumeZapret : Self.resumeTelegram }
        quitting = true
        do {
            try await stopEnginesForExit()
        } catch {
            quitting = false
            for engine in active where !engine.busy && !engine.requested { engine.start() }
            throw error
        }
        pendingUpdate = (directory, resume)
        NSApp.terminate(nil)
    }
    private static let resumeZapret = "--setup-zapret"
    private static let resumeTelegram = "--resume-telegram"

    func applicationDidFinishLaunching(_ notification: Notification) {
        let lockPath = FileManager.default.temporaryDirectory.appendingPathComponent("local.kontur.menubar.lock").path
        instanceLock = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard instanceLock >= 0, flock(instanceLock, LOCK_EX | LOCK_NB) == 0 else {
            if instanceLock >= 0 { close(instanceLock) }
            instanceLock = -1
            NSApp.terminate(nil)
            return
        }
        NSApp.applicationIconImage = KonturLogo.appIcon(size: 256)
        status.button?.image = KonturLogo.menuBarIcon()
        status.button?.toolTip = "Kontur"
        status.button?.target = self
        status.button?.action = #selector(togglePopover)
        status.button?.setAccessibilityLabel("Kontur")
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = false
        if #available(macOS 14.0, *) { popover.hasFullSizeContent = true }
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        _ = repair

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        sleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.engines.forEach { $0.handleSystemSleep() }
            }
        }
        wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.engines.forEach { $0.handleSystemWake() }
            }
        }

        let arguments = ProcessInfo.processInfo.arguments
        let resumingUpdate = arguments.contains("--resume-update")
        let resumingSetup = NetworkAccess.isInstalled && arguments.contains(Self.resumeZapret)
        Task { @MainActor in
            await NetworkAccess.retireLegacyService()
            var canStartZapret = true
            let zapretEngine = engines.first { $0.kind == .zapret }
            do {
                try await NetworkAccess.restore()
            } catch {
                if error is SystemSOCKS.AuthorizationRequired,
                   case .valid(_, let savedPort) = SystemSOCKS.backupStatus,
                   SystemSOCKS.isConfiguredInPreferences(port: savedPort),
                   let zapretEngine {
                    if (!resumingUpdate && zapretEngine.autostart) || resumingSetup {
                        // Adopt the already-configured SOCKS5 route so internet works immediately without Touch ID.
                        zapretEngine.port = String(savedPort)
                    } else {
                        do {
                            try await NetworkAccess.restore(allowInteraction: true)
                        } catch {
                            canStartZapret = false
                            zapretEngine.recordStartupRecoveryFailure(error)
                        }
                    }
                } else {
                    canStartZapret = false
                    zapretEngine?.recordStartupRecoveryFailure(error)
                }
            }
            guard !quitting else { return }
            for engine in engines {
                if engine.kind == .zapret && !canStartZapret { continue }
                if engine.kind == .zapret && resumingSetup && !resumingUpdate {
                    engine.startFromMenu(openNetworkSettings: showNetworkGuide)
                    continue
                }
                if (!resumingUpdate && engine.autostart) || (engine.kind == .zapret && resumingSetup) ||
                    (engine.kind == .telegram && arguments.contains(Self.resumeTelegram)) {
                    engine.start()
                }
            }
            finishUpdate(arguments)
            updates.startSchedule()
        }
    }

    @objc private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            repair.resetDismissedConfirmation()
            if let notes = UserDefaults.standard.string(forKey: UpdateController.savedNotesKey) {
                showReleaseNotes(notes)
            } else if returnToRepair || repair.repairing {
                returnToRepair = false
                showRepair(autoStart: false, refresh: false)
            } else {
                showDashboard()
            }
        }
    }

    private func finishUpdate(_ arguments: [String]) {
        guard let index = arguments.firstIndex(of: "--finish-update"),
              arguments.indices.contains(index + 1), NetworkAccess.isInstalled else { return }
        let directory = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        guard UpdateProcess.isStagingDirectory(directory),
              let notes = try? String(contentsOf: directory.appendingPathComponent("notes"), encoding: .utf8) else { return }
        UserDefaults.standard.set(notes, forKey: UpdateController.savedNotesKey)
        do { try Data().write(to: directory.appendingPathComponent("ready"), options: .atomic) }
        catch { UserDefaults.standard.removeObject(forKey: UpdateController.savedNotesKey) }
    }

    private func showReleaseNotes(_ notes: String) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        showPopover(AnyView(VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("What’s New in Kontur", "Что нового в Kontur") + " " + version)
                .font(.headline)
            ScrollView {
                Text((try? AttributedString(markdown: notes, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                     ?? AttributedString(notes))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(L10n.text("Done", "Готово")) { [weak self] in
                UserDefaults.standard.removeObject(forKey: UpdateController.savedNotesKey)
                self?.showDashboard()
            }
        }.padding(16).frame(width: 420, height: 330)))
        if popover.isShown { UserDefaults.standard.removeObject(forKey: UpdateController.savedNotesKey) }
    }

    private func showDashboard() {
        showPopover(AnyView(MenuDashboard(
            engines: engines,
            repair: repair,
            openNetworkSettings: { [weak self] in
                guard let self else { return }
                if NetworkAccess.isInstalled {
                    showSettings(tab: 0)
                } else {
                    popover.performClose(nil)
                    showNetworkGuide()
                }
            },
            openRepair: { [weak self] autoStart in
                self?.showRepair(autoStart: autoStart)
            },
            openSettings: { [weak self] in self?.showSettings(tab: 0) },
            openActivity: { [weak self] in self?.showSettings(tab: 1) },
            openTelegram: { [weak self] in
                self?.popover.performClose(nil)
                self?.openTelegram()
            },
            restoreNetwork: { [weak self] in self?.restoreNetwork() },
            quitApp: { [weak self] in self?.quit() }
        )))
    }

    private func showPopover(_ content: AnyView) {
        guard let button = status.button else { return }
        hosting.rootView = AnyView(content.background { PopoverMenuBackdrop().ignoresSafeArea() })
        hosting.view.layoutSubtreeIfNeeded()
        popover.contentSize = hosting.view.fittingSize
        if !popover.isShown {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            if popover.isShown { trackPopoverDismissal() }
        }
    }

    private var statusButtonFrame: NSRect? {
        guard let button = status.button, let window = button.window, window.isVisible else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func trackPopoverDismissal() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            guard let self, let popoverWindow = hosting.view.window else { return event }
            var window = event.window
            while let current = window {
                if current === popoverWindow { return event }
                window = current.parent
            }
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            // The status button's own action closes the popover on a second click.
            if statusButtonFrame?.contains(point) != true { popover.performClose(nil) }
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated { self?.popover.performClose(nil) }
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.popover.performClose(nil) }
        }

        guard let anchor = statusButtonFrame else {
            popover.performClose(nil)
            return
        }
        // The system can move status items independently of the popover window.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.statusButtonFrame != anchor else { return }
                self.popover.performClose(nil)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        anchorTimer = timer
    }

    func popoverDidClose(_ notification: Notification) {
        if repair.repairing { returnToRepair = true }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        anchorTimer?.invalidate()
        localClickMonitor = nil
        globalClickMonitor = nil
        spaceObserver = nil
        anchorTimer = nil
        hosting.rootView = AnyView(EmptyView())
    }

    private func activeScreen() -> NSScreen? {
        let cursor = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(cursor, $0.frame, false) })
            ?? status.button?.window?.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func presentOnActiveSpace(_ window: NSWindow) {
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        if window.isVisible && !window.isOnActiveSpace {
            window.orderOut(nil)
        }
        if !window.isVisible {
            if let area = activeScreen()?.visibleFrame {
                window.setFrameOrigin(NSPoint(
                    x: max(area.minX, area.midX - window.frame.width / 2),
                    y: max(area.minY, area.midY - window.frame.height / 2)
                ))
            } else {
                window.center()
            }
        }
        // Order on the active Space before activating so Mission Control stays on this Desktop.
        window.orderFrontRegardless()
        window.makeKey()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func showRepair(autoStart: Bool, fromSettings: Bool = false, refresh: Bool = true) {
        let availableHeight = status.button?.window?.screen?.visibleFrame.height ?? 550
        showPopover(AnyView(RepairPopoverView(
            coordinator: repair,
            back: { [weak self] in
                if fromSettings {
                    self?.showSettings(tab: 0)
                } else {
                    self?.showDashboard()
                }
            }
        )
        .frame(width: 420, height: min(475, max(260, availableHeight - 36)))))
        if refresh {
            Task { @MainActor [weak self] in
                await self?.repair.openAndScan(autoStart: autoStart)
            }
        }
    }

    private func showNetworkGuide() {
        let installed = NetworkAccess.isInstalled
        if let networkGuide {
            networkGuide.level = installed ? .floating : .normal
            presentOnActiveSpace(networkGuide)
            return
        }
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 430, height: 278),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.title = L10n.text("Zapret Setup", "Настройка Zapret")
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.level = installed ? .floating : .normal
        let zapret = engines.first { $0.kind == .zapret }!
        window.contentViewController = NSHostingController(rootView: NetworkGuide(
            installed: installed, engine: zapret,
            install: { [weak self] in self?.installAndContinue() },
            done: { [weak window] in window?.close() }))
        networkGuide = window
        presentOnActiveSpace(window)
    }

    private func installAndContinue() {
        var arguments = [Self.resumeZapret]
        if engines.contains(where: { $0.kind == .telegram && $0.requested }) {
            arguments.append(Self.resumeTelegram)
        }
        launchInstalled = arguments
        NSApp.terminate(nil)
    }

    private func restoreNetwork() {
        guard let zapret = engines.first(where: { $0.kind == .zapret }) else { return }
        Task { _ = await zapret.restoreNetworkForRepair(allowInteraction: true) }
    }

    @objc private func openTelegram() {
        guard let engine = engines.first(where: { $0.kind == .telegram }), let link = engine.proxyLink else { return }
        Task { @MainActor in
            if await TelegramApplication.open(link) {
                if engine.proxyLink == link { engine.markTelegramSetupOffered() }
                return
            }
            let alert = NSAlert()
            alert.messageText = L10n.text("Could not open the verified Telegram app", "Не удалось открыть проверенное приложение Telegram")
            alert.informativeText = L10n.text(
                "Copy the MTProto link and open it in your trusted Telegram client.",
                "Скопируй ссылку MTProto и открой её в своём доверенном клиенте Telegram.")
            alert.addButton(withTitle: L10n.text("Copy Link", "Скопировать ссылку"))
            alert.addButton(withTitle: L10n.text("Close", "Закрыть"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn { copy(link.absoluteString, sensitive: true) }
        }
    }

    @objc private func copyTelegramLink() {
        if let link = engines.first(where: { $0.kind == .telegram })?.proxyLink { copy(link.absoluteString, sensitive: true) }
    }

    @objc private func copySOCKSAddress() {
        if let zapret = engines.first(where: { $0.kind == .zapret }) {
            copy("socks5://127.0.0.1:\(zapret.port)")
        }
    }

    private func copy(_ value: String, sensitive: Bool = false) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(value, forType: .string)
        if sensitive {
            board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if instanceLock >= 0 { close(instanceLock) }
        if let pendingUpdate {
            let helper = Process()
            helper.executableURL = pendingUpdate.directory.appendingPathComponent("KonturUpdater")
            helper.arguments = [String(getpid()), pendingUpdate.directory.path, "--resume-update"] + pendingUpdate.resume
            do { try helper.run() }
            catch {
                try? FileManager.default.removeItem(at: pendingUpdate.directory)
                NSAlert(error: error).runModal()
            }
            return
        }
        guard let launchInstalled else { return }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", NetworkAccess.installationURL.path, "--args"] + launchInstalled
        do {
            try open.run()
            open.waitUntilExit()
            guard open.terminationStatus == 0 else {
                throw AppInstallation.Failure(L10n.text("macOS could not open the installed copy.", "macOS не смогла открыть установленную копию."))
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = L10n.text("Open Kontur from Applications and turn on Zapret", "Открой Kontur из «Программ» и включи Zapret")
            alert.runModal()
        }
    }

    private func showSettings(tab: Int) {
        let availableHeight = status.button?.window?.screen?.visibleFrame.height ?? 550
        showPopover(AnyView(SettingsView(
            engines: engines, updates: updates, initialTab: tab, back: { [weak self] in self?.showDashboard() },
            openTelegram: openTelegram, copyTelegramLink: copyTelegramLink, copySOCKSAddress: copySOCKSAddress,
            openRepair: { [weak self] in self?.showRepair(autoStart: false, fromSettings: true) }
        )
        .frame(width: 420, height: min(475, max(260, availableHeight - 36)))))
    }

    private func stopEnginesForExit(allowInteraction: Bool = false) async throws {
        if let zapret = engines.first(where: { $0.kind == .zapret }),
           zapret.busy, !zapret.requested {
            let routeRemains = SystemSOCKS.hasBackup
                || (Int(zapret.port).map { SystemSOCKS.isActive(port: $0) || SystemSOCKS.isConfiguredInPreferences(port: $0) } ?? false)
            if routeRemains {
                guard await zapret.restoreNetworkForRepair(waitForSupervisor: true, allowInteraction: allowInteraction) else {
                    throw AppInstallation.Failure(L10n.text("The system proxy route has not been restored.",
                                                            "Настройки системного прокси ещё не восстановлены."))
                }
            }
        }
        if SystemSOCKS.hasBackup && !engines.contains(where: { $0.kind == .zapret && $0.busy }) {
            let zapret = engines.first { $0.kind == .zapret }
            let ownedPorts = Set([zapret.flatMap { Int($0.port) }, zapret?.lastRoutedPort].compactMap { $0 })
            try await NetworkAccess.restore(ports: ownedPorts, allowInteraction: allowInteraction)
        }
        for engine in engines { engine.stop(allowNetworkInteraction: allowInteraction) }
        let deadline = ContinuousClock.now + .seconds(15)
        while engines.contains(where: \.busy) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard !engines.contains(where: \.busy), !SystemSOCKS.hasBackup else {
            throw AppInstallation.Failure(L10n.text("A network component is still stopping. Wait and try again.",
                                                    "Сетевой компонент ещё останавливается. Подожди и повтори."))
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard instanceLock >= 0 else { return .terminateNow }
        // The updater shuts down engines first. AppKit can then exit synchronously,
        // without blocking the main actor while it waits for an asynchronous reply.
        if pendingUpdate != nil { return .terminateNow }
        guard !quitting else { return .terminateCancel }
        guard SystemSOCKS.hasBackup || engines.contains(where: \.busy) else { return .terminateNow }
        quitting = true
        Task { @MainActor in
            do {
                try await stopEnginesForExit(allowInteraction: true)
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                quitting = false
                launchInstalled = nil
                sender.reply(toApplicationShouldTerminate: false)
                NSApp.activate(ignoringOtherApps: true)
                NSAlert(error: error).runModal()
            }
        }
        return .terminateLater
    }
}

struct MenuDashboard: View {
    let engines: [Engine]
    @ObservedObject var repair: RepairCoordinator
    let openNetworkSettings: @MainActor () -> Void
    let openRepair: @MainActor (Bool) -> Void
    let openSettings: @MainActor () -> Void
    let openActivity: @MainActor () -> Void
    let openTelegram: @MainActor () -> Void
    let restoreNetwork: @MainActor () -> Void
    let quitApp: @MainActor () -> Void

    private var zapret: Engine? { engines.first { $0.kind == .zapret } }
    private var telegram: Engine? { engines.first { $0.kind == .telegram } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                if let zapret, let telegram {
                    PulseHeader(zapret: zapret, telegram: telegram)
                    PulseZapretCard(engine: zapret, openNetworkSettings: openNetworkSettings, openRepair: openRepair)
                    PulseTelegramCard(engine: telegram, openNetworkSettings: openNetworkSettings,
                                      openTelegram: openTelegram, openRepair: openRepair)
                }
                if let proposal = repair.quickProposal {
                    PulseRepairBanner(
                        proposal: proposal,
                        repairing: repair.repairing,
                        fix: { openRepair(true) },
                        dismiss: { repair.dismissQuickProposal() }
                    )
                } else if repair.dismissedJustNow {
                    PulseRepairDismissedNote()
                }
                if let zapret {
                    PulseRestoreSection(zapret: zapret, action: restoreNetwork)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 10)

            PulseDock(
                hasProblem: repair.hasActiveProblem,
                openSettings: openSettings,
                openRepair: { openRepair(false) },
                openActivity: openActivity,
                quitApp: quitApp
            )
        }
        .frame(width: 348)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PulseHeader: View {
    @ObservedObject var zapret: Engine
    @ObservedObject var telegram: Engine

    private var anyActive: Bool {
        (zapret.state == .running && zapret.systemRouteReady && !zapret.selecting && zapret.checkResult?.passed == true)
            || (telegram.state == .running && telegram.checkResult?.passed == true)
    }

    private var anyBusy: Bool {
        zapret.selecting || zapret.state == .starting || telegram.state == .starting
            || zapret.waitingForApproval || (zapret.state == .running && !zapret.systemRouteReady)
    }

    var body: some View {
        HStack(spacing: 8) {
            KonturIconView(size: 21)
            Text("Kontur")
                .font(.system(size: 13.5, weight: .semibold))
            Spacer()
            PulseSignalBarsView(active: anyActive, busy: anyBusy)
                .frame(width: 14, height: 12)
        }
        .padding(.horizontal, 2)
    }
}

@MainActor
private final class CycleSpinState: ObservableObject {
    @Published var count = 0
}

private struct PulseZapretCard: View {
    @ObservedObject var engine: Engine
    let openNetworkSettings: @MainActor () -> Void
    let openRepair: @MainActor (Bool) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var spin = CycleSpinState()

    private var applyingSystemRoute: Bool {
        engine.state == .running && !engine.systemRouteReady
    }

    private var healthy: Bool {
        engine.state == .running && !engine.selecting && !applyingSystemRoute && engine.checkResult?.passed == true
    }

    private var degraded: Bool {
        engine.state == .running && !engine.selecting && !applyingSystemRoute && engine.checkResult?.passed == false
    }

    private var isFailed: Bool {
        if case .failed = engine.state { return true }
        return false
    }

    private var dotStatus: LiveStatusDotView.Status {
        if isFailed { return .failed }
        if engine.vpnActive { return .off }
        if engine.waitingForApproval || engine.needsInstallation || engine.selecting || applyingSystemRoute || engine.state == .starting || engine.state == .stopping {
            return .busy
        }
        if engine.state == .running {
            return (engine.checkResult?.answered ?? 0) > 0 ? .on : .busy
        }
        return .off
    }

    private var tagText: String {
        if engine.vpnActive { return L10n.text("VPN active", "Активен VPN") }
        if engine.waitingForApproval { return L10n.text("Waiting for approval", "Ждём разрешение") }
        if engine.needsInstallation { return L10n.text("Setup needed", "Нужна установка") }
        if isFailed { return L10n.text("Unavailable", "Не работает") }
        if engine.selecting && engine.requested { return L10n.text("Selecting profile…", "Подбор профиля…") }
        if applyingSystemRoute { return L10n.text("Applying route…", "Применяем маршрут…") }
        if engine.state == .running {
            if engine.checkResult == nil { return L10n.text("Checking…", "Проверка…") }
            return engine.shortRoute.isEmpty ? ":\(engine.port)" : engine.shortRoute
        }
        return engine.state.label
    }

    private var borderColor: Color {
        if isFailed { return Color.red.opacity(colorScheme == .dark ? 0.36 : 0.32) }
        if healthy { return Color.green.opacity(colorScheme == .dark ? 0.32 : 0.34) }
        if dotStatus == .busy { return Color.orange.opacity(colorScheme == .dark ? 0.32 : 0.30) }
        return Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.085)
    }

    private var surfaceColor: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.058 : 0.032)
    }

    private var probeItems: [(label: String, state: StageDotState, detail: String)] {
        let mediaLabel = L10n.text("Media", "Медиа")
        let defaults = [("YT", "YT"), (mediaLabel, mediaLabel), ("Discord", "Discord")]
        if let probes = engine.checkResult?.probes, probes.count == 3 {
            return probes.map { ($0.label, $0.ok ? .pass : .fail, $0.detail) }
        }
        let checking = engine.requested || engine.selecting || engine.state == .starting || engine.state == .running
        return defaults.map { ($0.1, checking ? .checking : .idle, "") }
    }

    private var errorOrSetupMessage: String? {
        if engine.vpnActive {
            return L10n.text("VPN is active — Zapret cannot start", "Активен VPN — Zapret не может запуститься")
        }
        if engine.waitingForApproval {
            return L10n.text("Confirm network service with Touch ID", "Подтверди сетевую службу через Touch ID")
        }
        if engine.needsInstallation {
            return L10n.text("Move Kontur to Applications", "Установи Kontur в «Программы»")
        }
        if case .failed(let msg) = engine.state { return msg }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                LiveStatusDotView(status: dotStatus)
                    .frame(width: 9, height: 9)
                Text("Zapret")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text("· " + tagText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(isFailed ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                Spacer(minLength: 4)
                EngineSwitch(engine: engine, openNetworkSettings: openNetworkSettings)
                    .frame(width: 40, height: 24)
            }

            DashedHairline()
                .stroke(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.085),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(height: 1)

            HStack(spacing: 8) {
                if let notice = errorOrSetupMessage {
                    Text(notice)
                        .font(.system(size: 10.5))
                        .foregroundStyle(isFailed ? AnyShapeStyle(Color.red) : (engine.vpnActive ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.orange)))
                        .lineLimit(1)
                        .help(notice)
                    Spacer(minLength: 4)
                    if engine.waitingForApproval || engine.needsInstallation {
                        Button(action: openNetworkSettings) {
                            Text(L10n.text("Setup…", "Настроить…"))
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    } else if engine.needsNetworkAuthorization && !SystemSOCKS.hasBackup {
                        Button {
                            engine.startFromMenu(approveService: true, openNetworkSettings: openNetworkSettings)
                        } label: {
                            Text(L10n.text("Allow…", "Разрешить…"))
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(engine.busy)
                    } else if isFailed {
                        Button {
                            openRepair(true)
                        } label: {
                            Text(L10n.text("Fix", "Починить"))
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(Color.red)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.red.opacity(colorScheme == .dark ? 0.18 : 0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.text("Run auto-repair for Zapret", "Запустить автопочинку Zapret"))
                    }
                } else {
                    HStack(spacing: 10) {
                        ForEach(Array(probeItems.enumerated()), id: \.offset) { _, item in
                            StageDotPill(label: item.label, state: item.state, detail: item.detail)
                        }
                    }
                    Spacer(minLength: 4)
                    if degraded {
                        Button {
                            openRepair(false)
                        } label: {
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Color.orange)
                                .frame(width: 22, height: 22)
                                .background(Color.orange.opacity(colorScheme == .dark ? 0.18 : 0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.text("Diagnose & fix Zapret", "Диагностика и починка Zapret"))
                        .help(L10n.text("Diagnose & fix Zapret", "Диагностика и починка Zapret"))
                    }
                    Button {
                        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                            withAnimation(.easeOut(duration: 0.36)) { spin.count += 1 }
                        }
                        engine.switchProfile()
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(Double(spin.count) * 360))
                            .frame(width: 22, height: 22)
                            .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(engine.state != .running || engine.selecting)
                    .opacity(engine.state == .running && !engine.selecting ? 1 : 0.35)
                    .accessibilityLabel(L10n.text("Switch to next Zapret profile", "Переключить на следующий профиль Zapret"))
                    .help(L10n.text("Switch to next Zapret profile", "Переключить на следующий профиль Zapret"))
                }
            }
            .frame(height: 22)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 11).fill(surfaceColor))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(borderColor, lineWidth: 0.75))
    }
}

private struct PulseTelegramCard: View {
    @ObservedObject var engine: Engine
    let openNetworkSettings: @MainActor () -> Void
    let openTelegram: @MainActor () -> Void
    let openRepair: @MainActor (Bool) -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var healthy: Bool {
        engine.state == .running && engine.checkResult?.passed == true
    }

    private var degraded: Bool {
        engine.state == .running && engine.checkResult?.passed == false
    }

    private var isFailed: Bool {
        if case .failed = engine.state { return true }
        return false
    }

    private var dotStatus: LiveStatusDotView.Status {
        if isFailed { return .failed }
        if engine.state == .starting || engine.state == .stopping { return .busy }
        if engine.state == .running { return healthy ? .on : .busy }
        return .off
    }

    private var tagText: String {
        if case .failed(let msg) = engine.state { return msg }
        if engine.state == .running {
            if let result = engine.checkResult {
                return result.passed ? L10n.text("DC2 ok", "DC2 ок") : L10n.text("No DC2 response", "Нет ответа DC2")
            }
            return L10n.text("Checking DC2…", "Проверка DC2…")
        }
        return engine.state.label
    }

    private var borderColor: Color {
        if isFailed { return Color.red.opacity(colorScheme == .dark ? 0.36 : 0.32) }
        if healthy { return Color.green.opacity(colorScheme == .dark ? 0.32 : 0.34) }
        return Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.085)
    }

    var body: some View {
        HStack(spacing: 7) {
            LiveStatusDotView(status: dotStatus)
                .frame(width: 9, height: 9)
            Text("TG WS Proxy")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Text("· " + tagText)
                .font(.system(size: 10.5))
                .foregroundStyle(isFailed ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .help(engine.checkResult?.detail ?? tagText)
            Spacer(minLength: 4)
            if isFailed || degraded {
                Button {
                    openRepair(true)
                } label: {
                    Text(L10n.text("Fix", "Починить"))
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(isFailed ? Color.red : Color.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background((isFailed ? Color.red : Color.orange).opacity(colorScheme == .dark ? 0.18 : 0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(L10n.text("Run auto-repair for TG WS Proxy", "Запустить автопочинку TG WS Proxy"))
            } else if engine.proxyLink != nil {
                Button(action: openTelegram) {
                    Text("TG ↗")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.065), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Open MTProto link in Telegram", "Открыть ссылку MTProto в Telegram"))
                .help(L10n.text("Open MTProto link in Telegram", "Открыть ссылку MTProto в Telegram"))
            }
            EngineSwitch(engine: engine, openNetworkSettings: openNetworkSettings)
                .frame(width: 40, height: 24)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.primary.opacity(colorScheme == .dark ? 0.058 : 0.032)))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(borderColor, lineWidth: 0.75))
    }
}

private struct PopoverMenuBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if #available(macOS 26.0, *) {
            // Layer menu-calibrated frost over NSPopover's live Liquid Glass
            // so Kontur matches NSMenu brightness/opacity in Light & Dark modes
            // without replacing Liquid Glass with flat legacy blur.
            if colorScheme == .dark {
                Color(nsColor: .windowBackgroundColor).opacity(0.42)
            } else {
                Color.white.opacity(0.56)
            }
        } else {
            MenuMaterialView()
        }
    }
}

private struct MenuMaterialView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .active
    }
}

private enum StageDotState {
    case idle, checking, pass, fail
}

private struct StageDotPill: View {
    let label: String
    let state: StageDotState
    let detail: String

    private var dotColor: Color {
        switch state {
        case .idle: Color.secondary.opacity(0.45)
        case .checking: Color.orange
        case .pass: Color.green
        case .fail: Color.red
        }
    }

    private var textColor: Color {
        switch state {
        case .idle: Color.secondary.opacity(0.65)
        case .checking: Color.orange
        case .pass: Color.primary
        case .fail: Color.red
        }
    }

    private var stateAccessibilityValue: String {
        switch state {
        case .idle: L10n.text("Idle", "Неактивно")
        case .checking: L10n.text("Checking", "Проверка")
        case .pass: L10n.text("Reachable", "Доступно")
        case .fail: L10n.text("Unavailable", "Недоступно")
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(dotColor)
                .frame(width: 5, height: 5)
            Text(label)
                .font(.system(size: 10.5, weight: state == .pass ? .medium : .regular))
                .foregroundStyle(textColor)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(stateAccessibilityValue)
        .help(detail.isEmpty ? label : detail)
    }
}

private struct DashedHairline: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

private struct PulseRestoreSection: View {
    @ObservedObject var zapret: Engine
    let action: @MainActor () -> Void

    var body: some View {
        if SystemSOCKS.hasBackup && !zapret.requested {
            PulseRestoreButton(disabled: zapret.busy, action: action)
        }
    }
}

private struct PulseRestoreButton: View {
    let disabled: Bool
    let action: @MainActor () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 11, weight: .medium))
                Text(L10n.text("Restore Network Settings…", "Восстановить настройки сети…"))
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
            }
            .foregroundStyle(Color.orange)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.orange.opacity(colorScheme == .dark ? 0.12 : 0.10), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }
}

private struct PulseRepairBanner: View {
    let proposal: QuickRepairProposal
    let repairing: Bool
    let fix: @MainActor () -> Void
    let dismiss: @MainActor () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var tint: Color {
        proposal.isError ? .red : .orange
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint)
                Text(proposal.headline)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button(action: dismiss) {
                    Text(L10n.text("No", "Нет"))
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(repairing)
                Button(action: fix) {
                    Text(L10n.text("Fix", "Починить"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(tint.opacity(colorScheme == .dark ? 0.22 : 0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(repairing)
            }
            Text(proposal.proposal)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(tint.opacity(colorScheme == .dark ? 0.11 : 0.075), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.28), lineWidth: 0.75))
    }
}

private struct PulseRepairDismissedNote: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text(L10n.text("Deferred · available anytime in Repair", "Отложено · доступно в «Починка»"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
    }
}

private struct PulseDock: View {
    let hasProblem: Bool
    let openSettings: @MainActor () -> Void
    let openRepair: @MainActor () -> Void
    let openActivity: @MainActor () -> Void
    let quitApp: @MainActor () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.085))
                .frame(height: 1)
            HStack(spacing: 4) {
                PulseDockButton(title: L10n.text("Settings", "Настройки"), action: openSettings)
                PulseDockButton(title: L10n.text("Repair", "Починка"), showBadge: hasProblem, action: openRepair)
                PulseDockButton(title: L10n.text("Activity", "Журнал"), action: openActivity)
                PulseDockButton(title: L10n.text("Quit", "Выйти"), action: quitApp)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }
}

@MainActor
private final class DockHoverState: ObservableObject {
    @Published var hovered = false
}

private struct PulseDockButton: View {
    let title: String
    var showBadge = false
    let action: @MainActor () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var hoverState = DockHoverState()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if showBadge {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5, height: 5)
                }
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(hoverState.hovered ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.primary.opacity(hoverState.hovered ? (colorScheme == .dark ? 0.08 : 0.055) : 0))
            )
        }
        .buttonStyle(.plain)
        .onHover { hoverState.hovered = $0 }
    }
}

private struct LiveStatusDotView: NSViewRepresentable {
    enum Status: Equatable {
        case off, busy, on, failed
    }

    let status: Status

    func makeNSView(context: Context) -> LiveStatusDotNSView {
        LiveStatusDotNSView()
    }

    func updateNSView(_ view: LiveStatusDotNSView, context: Context) {
        view.setStatus(status)
    }
}

private final class LiveStatusDotNSView: NSView {
    private let halo = CALayer()
    private let core = CALayer()
    private var status: LiveStatusDotView.Status = .off

    override var intrinsicContentSize: NSSize { NSSize(width: 9, height: 9) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(halo)
        layer?.addSublayer(core)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        applyAppearanceAndAnimation()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceAndAnimation()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            core.removeAllAnimations()
            halo.removeAllAnimations()
        } else {
            applyAppearanceAndAnimation()
        }
    }

    func setStatus(_ newStatus: LiveStatusDotView.Status) {
        guard status != newStatus else { return }
        status = newStatus
        applyAppearanceAndAnimation()
    }

    private func applyAppearanceAndAnimation() {
        let dotSize: CGFloat = 6.5
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        var resolvedColor: CGColor = NSColor.tertiaryLabelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            switch status {
            case .off: resolvedColor = NSColor.tertiaryLabelColor.cgColor
            case .busy: resolvedColor = NSColor.systemOrange.cgColor
            case .on: resolvedColor = NSColor.systemGreen.cgColor
            case .failed: resolvedColor = NSColor.systemRed.cgColor
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        core.bounds = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
        core.cornerRadius = dotSize / 2
        core.position = center
        core.backgroundColor = resolvedColor
        core.opacity = 1

        halo.bounds = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
        halo.cornerRadius = dotSize / 2
        halo.position = center
        halo.backgroundColor = resolvedColor
        halo.opacity = 0
        CATransaction.commit()

        core.removeAllAnimations()
        halo.removeAllAnimations()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        if status == .on {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.85
            scale.toValue = 2.05
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.45
            fade.toValue = 0.0
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 2.1
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.repeatCount = .infinity
            halo.add(group, forKey: "breathe")
        } else if status == .busy {
            let blink = CABasicAnimation(keyPath: "opacity")
            blink.fromValue = 1.0
            blink.toValue = 0.35
            blink.duration = 0.75
            blink.autoreverses = true
            blink.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            blink.repeatCount = .infinity
            core.add(blink, forKey: "blink")
        }
    }
}

private struct PulseSignalBarsView: NSViewRepresentable {
    let active: Bool
    let busy: Bool

    func makeNSView(context: Context) -> PulseSignalBarsNSView {
        PulseSignalBarsNSView()
    }

    func updateNSView(_ view: PulseSignalBarsNSView, context: Context) {
        view.update(active: active, busy: busy)
    }
}

private final class PulseSignalBarsNSView: NSView {
    private let bars = [CALayer(), CALayer(), CALayer()]
    private var active = false
    private var busy = false
    private var hasState = false

    override var intrinsicContentSize: NSSize { NSSize(width: 14, height: 12) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for bar in bars {
            bar.anchorPoint = CGPoint(x: 0.5, y: 0)
            layer?.addSublayer(bar)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        render()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        render()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            for bar in bars { bar.removeAllAnimations() }
        } else {
            render()
        }
    }

    func update(active: Bool, busy: Bool) {
        if hasState && self.active == active && self.busy == busy { return }
        hasState = true
        self.active = active
        self.busy = busy
        render()
    }

    private func render() {
        let width: CGFloat = 2.4
        let height: CGFloat = 10.5
        let spacing: CGFloat = 2.2
        let totalW = CGFloat(bars.count) * width + CGFloat(bars.count - 1) * spacing
        let startX = (bounds.width - totalW) * 0.5 + width * 0.5

        var color: CGColor = NSColor.tertiaryLabelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if active { color = NSColor.systemGreen.cgColor }
            else if busy { color = NSColor.systemOrange.cgColor }
            else { color = NSColor.tertiaryLabelColor.cgColor }
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let staticHeights: [CGFloat] = active ? [0.55, 0.95, 0.70] : busy ? [0.45, 0.72, 0.52] : [0.34, 0.34, 0.34]
        let now = CACurrentMediaTime()

        for (index, bar) in bars.enumerated() {
            bar.removeAllAnimations()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            bar.cornerRadius = width / 2
            bar.position = CGPoint(x: startX + CGFloat(index) * (width + spacing), y: 1)
            bar.backgroundColor = color
            bar.transform = CATransform3DMakeScale(1, staticHeights[index], 1)
            CATransaction.commit()

            guard !reduceMotion, (active || busy) else { continue }
            let anim = CABasicAnimation(keyPath: "transform.scale.y")
            anim.fromValue = active ? 0.36 : 0.30
            anim.toValue = active ? 1.0 : 0.78
            anim.duration = active ? 0.85 : 1.0
            anim.beginTime = now + Double(index) * 0.18
            anim.autoreverses = true
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            anim.repeatCount = .infinity
            bar.add(anim, forKey: "pulse")
        }
    }
}

struct EngineSwitch: NSViewRepresentable {
    @ObservedObject var engine: Engine
    let openNetworkSettings: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(engine: engine, openNetworkSettings: openNetworkSettings) }

    func makeNSView(context: Context) -> ProxySwitchButton {
        let control = ProxySwitchButton(frame: NSRect(x: 0, y: 0, width: 40, height: 24))
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed(_:))
        control.setAccessibilityLabel(engine.kind.name)
        return control
    }

    func updateNSView(_ control: ProxySwitchButton, context: Context) {
        let failed: Bool
        if case .failed = engine.state { failed = true } else { failed = false }
        control.show(engine.waitingForApproval ? .waiting : engine.requested ? .on : .off, failed: failed)
        control.isEnabled = !engine.vpnActive && (engine.requested || engine.waitingForApproval || !engine.busy)
    }

    @MainActor
    final class Coordinator: NSObject {
        let engine: Engine
        let openNetworkSettings: @MainActor () -> Void

        init(engine: Engine, openNetworkSettings: @escaping @MainActor () -> Void) {
            self.engine = engine
            self.openNetworkSettings = openNetworkSettings
        }

        @objc func changed(_ sender: ProxySwitchButton) {
            if engine.requested || engine.waitingForApproval {
                engine.autostart = false
                engine.stop(allowNetworkInteraction: true)
            } else {
                engine.autostart = true
                engine.startFromMenu(openNetworkSettings: openNetworkSettings)
            }

        }

    }
}

@MainActor
private final class InstallationState: ObservableObject {
    @Published var plan: AppInstallation.Plan?
    @Published var error: String?
    @Published var working = false
}

struct NetworkGuide: View {
    let installed: Bool
    @ObservedObject var engine: Engine
    let install: () -> Void
    let done: () -> Void
    @StateObject private var setup = InstallationState()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                KonturIconView(size: 26)
                Text(installed ? L10n.text("Allow the Network Service", "Разреши сетевую службу") : L10n.text("Install Kontur", "Установи Kontur"))
                    .font(.title3.weight(.semibold))
            }
            if installed {
                Text(L10n.text("Confirm once with Touch ID so Kontur can switch local SOCKS5 automatically without asking again.", "Подтверди один раз через Touch ID, чтобы Kontur сам включал и отключал локальный SOCKS5 без повторных запросов."))
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.text("If Kontur closes or Mac restarts, the background service restores your internet automatically.", "При выходе из Kontur, сбое или перезагрузке Mac служба автоматически вернёт обычные настройки сети."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L10n.text("Kontur will reopen from Applications and continue starting Zapret.", "Kontur откроется из папки «Программы» и продолжит включение Zapret."))
                    .fixedSize(horizontal: false, vertical: true)
                if setup.plan?.action == .replace {
                    Text(L10n.text("Applications contains an older version. Updating will keep your Kontur settings.", "В «Программах» есть более старая версия. Замена сохранит настройки Kontur."))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = setup.error {
                    Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            HStack {
                if installed {
                    Button(L10n.text("Enable Service (Touch ID)", "Подключить службу (Touch ID)")) {
                        done()
                        engine.startFromMenu(approveService: true, openNetworkSettings: {})
                    }
                    .keyboardShortcut(.defaultAction)
                    Spacer()
                    Button(L10n.text("Close", "Закрыть"), action: done).keyboardShortcut(.cancelAction)
                } else {
                    Button(L10n.text("Show in Finder", "Показать в Finder")) {
                        if Bundle.main.bundleURL.path.contains("/AppTranslocation/") {
                            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"))
                        } else {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }
                    }
                    Spacer()
                    if setup.working { ProgressView().controlSize(.small).accessibilityLabel(L10n.text("Installing", "Установка")) }
                    Button(installTitle, action: beginInstallation)
                        .keyboardShortcut(.defaultAction)
                        .disabled(setup.plan == nil || setup.working)
                }
            }
        }
        .padding(22)
        .frame(width: 430, height: 278)
        .task { if !installed { await checkInstallation() } }
        .onChange(of: engine.waitingForApproval) { waiting in
            if installed && !waiting { done() }
        }
    }

    private var installTitle: String {
        switch setup.plan?.action {
        case .replace: L10n.text("Update and Continue", "Обновить и продолжить")
        case .openInstalled: L10n.text("Open and Continue", "Открыть и продолжить")
        default: L10n.text("Install and Continue", "Установить и продолжить")
        }
    }

    private func checkInstallation() async {
        let source = Bundle.main.bundleURL
        let destination = NetworkAccess.installationURL
        do {
            setup.plan = try await Task.detached { try AppInstallation.plan(source: source, destination: destination) }.value
        } catch {
            setup.error = error.localizedDescription
        }
    }

    private func beginInstallation() {
        guard !setup.working, let plan = setup.plan else { return }
        setup.working = true
        setup.error = nil
        let source = Bundle.main.bundleURL
        let destination = NetworkAccess.installationURL
        Task {
            defer { setup.working = false }
            do {
                _ = try await Task.detached {
                    try AppInstallation.install(source: source, destination: destination, plan: plan)
                }.value
                install()
            } catch {
                if (error as NSError).domain == NSCocoaErrorDomain &&
                    (error as NSError).code == NSFileWriteNoPermissionError {
                    setup.error = L10n.text("macOS denied the copy. Choose Show in Finder, move Kontur.app into Applications, and open it from there.", "macOS не разрешила копирование. Нажми «Показать в Finder», перенеси Kontur.app в «Программы» и открой его оттуда.")
                } else {
                    setup.error = error.localizedDescription
                }
            }
        }
    }
}

@MainActor
final class LoginState: ObservableObject {
    @Published var status = SMAppService.mainApp.status
    @Published var error: String?
    @Published var networkStatus = NetworkAccess.service.status
    @Published var networkError = NetworkAccess.legacyRetirementError
    @Published var usingDirectMode = NetworkAccess.usingDirectMode
    @Published var networkBusy = false

    func refresh() {
        status = SMAppService.mainApp.status
        networkStatus = NetworkAccess.service.status
        usingDirectMode = NetworkAccess.usingDirectMode
    }
}

private struct ZapretNetworkAccessSection: View {
    @ObservedObject var zapret: Engine
    @ObservedObject var login: LoginState
    let authorizeNetwork: () -> Void
    let unregisterNetwork: () -> Void

    var body: some View {
        Section(L10n.text("Zapret Network Access", "Сетевой доступ Zapret")) {
            if NetworkAccess.isHelperInstalledForCurrentBuild && !login.usingDirectMode {
                Label(L10n.text("Background service active — no Touch ID needed", "Служба активна — Touch ID больше не требуется"), systemImage: "checkmark.circle")
                Text(L10n.text("Automatically enables and restores local SOCKS5 without repeated prompts.", "Автоматически включает и отключает локальный SOCKS5 без повторных запросов."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L10n.text("Remove Network Service", "Удалить сетевую службу"), action: unregisterNetwork)
                    .disabled(!NetworkAccess.isInstalled || zapret.busy || login.networkBusy)
            } else {
                Button(L10n.text("Enable One-Time Setup (No More Touch ID)…", "Настроить один раз (без Touch ID в будущем)…"), action: authorizeNetwork)
                    .disabled(!NetworkAccess.isInstalled || zapret.busy || login.networkBusy)
                Text(L10n.text("Confirm once with Touch ID so Kontur never asks again and always restores internet cleanly.", "Подтверди один раз через Touch ID — больше Kontur не будет спрашивать разрешение и всегда чисто вернёт интернет."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if login.networkBusy { ProgressView().controlSize(.small) }
            if let error = login.networkError { Text(error).foregroundStyle(.red) }
        }
    }
}

struct SettingsView: View {
    let engines: [Engine]
    @ObservedObject var updates: UpdateController
    @AppStorage(UpdateController.automaticKey) private var automaticUpdates = true
    @StateObject private var router: SettingsRouter
    let back: () -> Void
    let openTelegram: () -> Void
    let copyTelegramLink: () -> Void
    let copySOCKSAddress: () -> Void
    let openRepair: () -> Void
    @AppStorage(L10n.preferenceKey) private var language = L10n.Choice.system.rawValue
    @StateObject private var login = LoginState()
    @AppStorage(CheckInterval.key) private var checkInterval = CheckInterval.balanced.rawValue

    init(engines: [Engine], updates: UpdateController, initialTab: Int, back: @escaping () -> Void,
         openTelegram: @escaping () -> Void, copyTelegramLink: @escaping () -> Void,
         copySOCKSAddress: @escaping () -> Void, openRepair: @escaping () -> Void) {
        self.engines = engines
        self.updates = updates
        _router = StateObject(wrappedValue: SettingsRouter(tab: initialTab))
        self.back = back
        self.openTelegram = openTelegram
        self.copyTelegramLink = copyTelegramLink
        self.copySOCKSAddress = copySOCKSAddress
        self.openRepair = openRepair
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: back) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L10n.text("Back to Kontur", "Назад в Kontur"))
                KonturIconView(size: 20)
                Text("Kontur").font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Picker("", selection: $router.selectedTab) {
                    Text(L10n.text("Settings", "Настройки")).tag(0)
                    Text(L10n.text("Activity", "Журнал")).tag(1)
                }
                .labelsHidden()
                .accessibilityLabel(L10n.text("Section", "Раздел"))
                .pickerStyle(.segmented)
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            Divider()
            if router.selectedTab == 0 {
                Form {
                    Section {
                        Picker(L10n.text("Language", "Язык"), selection: $language) {
                            ForEach(L10n.Choice.allCases, id: \.rawValue) { choice in
                                Text(choice.label).tag(choice.rawValue)
                            }
                        }
                    }
                    Section {
                        Toggle(L10n.text("Open Kontur at Login", "Открывать Kontur при входе в macOS"), isOn: Binding(
                            get: { login.status == .enabled || login.status == .requiresApproval },
                            set: changeLogin))
                        if login.status == .requiresApproval {
                            Button(L10n.text("Open Login Items Settings", "Открыть настройки объектов входа")) { SMAppService.openSystemSettingsLoginItems() }
                        }
                        if let message = login.error { Text(message).foregroundStyle(.red) }
                    }
                    Section(L10n.text("Updates", "Обновления")) {
                        Toggle(L10n.text("Install updates automatically", "Устанавливать обновления автоматически"),
                               isOn: $automaticUpdates)
                        Button(L10n.text("Check for Updates", "Проверить обновления")) {
                            Task { await updates.check() }
                        }
                        .disabled(updates.busy)
                        if let release = updates.release {
                            Text(L10n.text("Available version", "Доступна версия") + " " + release.manifest.version)
                            Button(L10n.text("Update", "Обновить")) {
                                Task { await updates.install() }
                            }
                            .disabled(updates.busy)
                        }
                        if updates.busy { ProgressView().controlSize(.small) }
                        if let message = updates.message { Text(message).font(.caption) }
                    }
                    if let zapret = engines.first(where: { $0.kind == .zapret }) {
                        ZapretNetworkAccessSection(
                            zapret: zapret,
                            login: login,
                            authorizeNetwork: authorizeNetwork,
                            unregisterNetwork: unregisterNetwork
                        )
                    }
                    Section(L10n.text("Diagnostics & Auto-Repair", "Диагностика и починка")) {
                        Button {
                            openRepair()
                        } label: {
                            Label(L10n.text("Open Auto-Repair…", "Открыть автопочинку…"), systemImage: "wrench.and.screwdriver")
                        }
                        Text(L10n.text("Checks active VPNs, occupied ports, stale macOS proxies, keys and components, and fixes issues automatically.",
                                       "Проверяет VPN, занятые порты, зависшие прокси macOS, ключи и компоненты и автоматически исправляет сбои."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section(L10n.text("Automatic Selection", "Автоподбор")) {
                        Picker(L10n.text("Check Connection", "Проверять подключение"), selection: $checkInterval) {
                            ForEach(CheckInterval.allCases, id: \.rawValue) { interval in
                                Text(interval.label).tag(interval.rawValue)
                            }
                        }
                        Text(L10n.text("Longer intervals reduce background activity. If the first check fails, Kontur retries after five seconds.", "Редкие проверки снижают фоновую нагрузку. При первом сбое повторная проверка запускается через 5 секунд."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(engines) { engine in
                        EngineSettings(engine: engine, otherEngine: engines.first { $0 !== engine },
                                       openTelegram: openTelegram, copyTelegramLink: copyTelegramLink,
                                       copySOCKSAddress: copySOCKSAddress)
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(engines) { JournalView(engine: $0) }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .id(language)
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let next = NetworkAccess.usingDirectMode
            if login.usingDirectMode != next { login.usingDirectMode = next }
        }
    }

    private func authorizeNetwork() {
        guard !login.networkBusy else { return }
        login.networkError = nil
        guard NetworkAccess.isInstalled else {
            login.networkError = L10n.text("Move Kontur to Applications and open it from there.", "Перемести Kontur в папку «Программы» и открой оттуда.")
            return
        }
        login.networkBusy = true
        Task {
            defer { login.networkBusy = false }
            do {
                try await NetworkAccess.installPrivilegedHelper()
                login.refresh()
            } catch {
                login.networkError = error.localizedDescription
                login.refresh()
            }
        }
    }

    private func unregisterNetwork() {
        guard !login.networkBusy, NetworkAccess.isInstalled,
              !engines.contains(where: { $0.kind == .zapret && $0.busy }) else { return }
        login.networkError = nil
        if let zapret = engines.first(where: { $0.kind == .zapret }),
           [Int(zapret.port), zapret.lastRoutedPort].compactMap({ $0 })
             .contains(where: { SystemSOCKS.isActive(port: $0) }) {
            login.networkError = L10n.text("Wait for the system proxy route to be restored.",
                                           "Дождись восстановления сетевых настроек.")
            return
        }
        login.networkBusy = true
        Task {
            defer { login.networkBusy = false }
            do {
                try await NetworkAccess.uninstallPrivilegedHelper()
                login.refresh()
            } catch {
                login.networkError = error.localizedDescription
                login.refresh()
            }
        }
    }

    private func changeLogin(_ enabled: Bool) {
        login.error = nil
        do {
            if enabled {
                guard NetworkAccess.isInstalled else {
                    throw NetworkAccess.Failure(L10n.text("Install Kontur.app in Applications to open it at login", "Для запуска при входе установи Kontur.app в «Программы»"))
                }
                try SMAppService.mainApp.register()
            }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            login.error = error.localizedDescription
        }
        login.status = SMAppService.mainApp.status
    }
}

@MainActor
final class PortDraft: ObservableObject {
    @Published var value = ""
}

struct EngineSettings: View {
    @ObservedObject var engine: Engine
    var otherEngine: Engine?
    let openTelegram: () -> Void
    let copyTelegramLink: () -> Void
    let copySOCKSAddress: () -> Void
    @StateObject private var draft = PortDraft()

    private var portNumber: UInt16? {
        guard let number = UInt16(draft.value.trimmingCharacters(in: .whitespacesAndNewlines)),
              number >= 1024, number != otherEngine.flatMap({ UInt16($0.port) }) else { return nil }
        return number
    }

    var body: some View {
        Section(engine.kind.name) {
            LabeledContent(L10n.text("Bundled Version", "Встроенная версия"), value: engine.version)
            LabeledContent(L10n.text("Proxy Address", "Адрес прокси"), value: "127.0.0.1:\(engine.port)")
            LabeledContent(L10n.text("Mode", "Режим"), value: engine.route.isEmpty ? L10n.text("Automatic Selection", "Автоподбор") : engine.route)
            if !engine.checkDetail.isEmpty { LabeledContent(L10n.text("Last Check", "Последняя проверка"), value: engine.checkDetail) }
            HStack {
                TextField(L10n.text("Local Port", "Локальный порт"), text: $draft.value)
                    .frame(maxWidth: 170)
                    .onSubmit(applyPort)
                Spacer()
                Button(L10n.text("Apply", "Применить"), action: applyPort)
                    .disabled(portNumber == nil || portNumber == UInt16(engine.port))
            }
            .disabled(engine.busy)
            if portNumber == nil {
                Text(L10n.text("Choose an available port from 1024 through 65535 that differs from the other proxy port.", "Укажи свободный порт от 1024 до 65535, отличный от порта второго прокси."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle(L10n.text("Start When Kontur Opens", "Запускать при открытии Kontur"), isOn: $engine.autostart)
            if engine.kind == .zapret {
                VStack(alignment: .leading, spacing: 6) {
                    Button(L10n.text("Check Now", "Проверить связь"), action: { engine.recheckNow() })
                        .disabled(engine.state != .running || engine.selecting)
                    Button(L10n.text("Next Profile", "Сменить профиль"), action: { engine.switchProfile() })
                        .disabled(engine.state != .running || engine.selecting)
                    Button(L10n.text("Copy SOCKS5 Address", "Скопировать SOCKS5"), action: copySOCKSAddress)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Button(L10n.text("Connect in Telegram…", "Подключить в Telegram…"), action: openTelegram).disabled(engine.proxyLink == nil)
                    Button(L10n.text("Copy MTProto Link", "Скопировать ссылку MTProto"), action: copyTelegramLink).disabled(engine.proxyLink == nil)
                }
            }
            Text(engine.kind == .zapret
                 ? L10n.text("Enables SOCKS5 for the active macOS network. Verifies YouTube, YouTube Media, and Discord API.", "Включает SOCKS5 для активной сети macOS. Проверяет YouTube, YT Медиа и Discord API.")
                 : L10n.text("Choose Connect in Telegram to add the MTProto proxy. The health check contacts DC2.", "Добавь MTProto через пункт «Подключить в Telegram…». Проверка обращается к DC2."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { draft.value = engine.port }
        .onChange(of: engine.port) { value in draft.value = value }
    }

    private func applyPort() {
        guard !engine.busy, let portNumber else { return }
        engine.port = String(portNumber)
    }
}

struct JournalView: View {
    @ObservedObject var engine: Engine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(engine.kind.name, systemImage: engine.kind.icon)
                    .font(.headline)
                Spacer()
                if !engine.journal.isEmpty {
                    Button(L10n.text("Copy", "Копировать")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(engine.journal.reversed().joined(separator: "\n"), forType: .string)
                    }
                    .controlSize(.small)
                    Button(L10n.text("Clear", "Очистить")) {
                        engine.clearJournal()
                    }
                    .controlSize(.small)
                }
            }
            Text(engine.journal.isEmpty ? L10n.text("No activity yet", "Событий пока нет") : engine.journal.reversed().joined(separator: "\n"))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(engine.journal.isEmpty ? .secondary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 0.75)
                )
        }
    }
}

struct RepairPopoverView: View {
    @ObservedObject var coordinator: RepairCoordinator
    let back: @MainActor () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var surfaceFill: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.04)
    }

    private var surfaceBorder: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.085)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button(action: back) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L10n.text("Back", "Назад"))
                KonturIconView(size: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.text("Auto-Repair", "Автопочинка"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(L10n.text("Diagnostics & automatic recovery", "Диагностика и исправление сбоев"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await coordinator.scan(includeInternetCheck: true) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                        Text(L10n.text("Scan", "Проверить"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(coordinator.scanning || coordinator.repairing)
                .opacity((coordinator.scanning || coordinator.repairing) ? 0.45 : 1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let outcome = coordinator.outcome {
                        outcomeBanner(outcome)
                    } else if coordinator.scanning && coordinator.report == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L10n.text("Inspecting system, ports, network and components…",
                                           "Проверяем систему, порты, сеть и компоненты…"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 10).fill(surfaceFill))
                    }

                    if let report = coordinator.report, !report.issues.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.text("Detected Issues", "Найденные проблемы"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            ForEach(report.issues) { issue in
                                issueCard(issue)
                            }
                        }
                    }

                    if !coordinator.steps.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.text("Repair Progress", "Ход починки"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 7) {
                                ForEach(coordinator.steps) { step in
                                    stepRow(step)
                                }
                            }
                            .padding(11)
                            .background(RoundedRectangle(cornerRadius: 10).fill(surfaceFill))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(surfaceBorder, lineWidth: 0.75))
                        }
                    }

                    if let report = coordinator.report, !report.checks.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.text("System Checks", "Проверка системы"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 7) {
                                ForEach(report.checks) { check in
                                    checkRow(check)
                                }
                            }
                            .padding(11)
                            .background(RoundedRectangle(cornerRadius: 10).fill(surfaceFill))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(surfaceBorder, lineWidth: 0.75))
                        }
                    }
                }
                .padding(16)
            }

            Divider()

            HStack(spacing: 8) {
                Button(L10n.text("Activity Log", "Журнал")) {
                    coordinator.showActivityLog()
                }
                Spacer()
                if coordinator.repairing {
                    Button(L10n.text("Stop", "Остановить")) {
                        coordinator.cancelRepair()
                    }
                    Button(L10n.text("Repairing…", "Чиним…")) {}
                        .disabled(true)
                        .buttonStyle(.borderedProminent)
                } else if coordinator.report?.hasAutoFixableIssues == true {
                    Button(L10n.text("Not Now", "Не сейчас"), action: back)
                        .keyboardShortcut(.cancelAction)
                    Button(L10n.text("Fix", "Починить")) {
                        Task { await coordinator.runRepair() }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button(L10n.text("Scan Again", "Проверить снова")) {
                        Task { await coordinator.scan(includeInternetCheck: true) }
                    }
                    .disabled(coordinator.scanning)
                    Button(L10n.text("Done", "Готово"), action: back)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder
    private func outcomeBanner(_ outcome: RepairOutcome) -> some View {
        let info: (icon: String, color: Color, title: String, detail: String) = {
            switch outcome {
            case .fixed(let detail):
                return ("checkmark.seal.fill", .green, L10n.text("Fixed", "Исправлено"), detail)
            case .partial(let detail):
                return ("exclamationmark.triangle.fill", .orange, L10n.text("Partially fixed", "Частично исправлено"), detail)
            case .stillBlocked(let detail):
                return ("xmark.octagon.fill", .red, L10n.text("Action needed or blocked", "Проблема сохраняется"), detail)
            case .nothingToFix:
                return ("checkmark.circle.fill", .green, L10n.text("All clear", "Всё в порядке"),
                        L10n.text("No issues found — everything is ready.", "Проблем не найдено — всё готово к работе."))
            }
        }()

        HStack(alignment: .top, spacing: 9) {
            Image(systemName: info.icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(info.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(info.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(info.color.opacity(colorScheme == .dark ? 0.13 : 0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(info.color.opacity(0.32), lineWidth: 0.75))
    }

    @ViewBuilder
    private func issueCard(_ issue: RepairIssue) -> some View {
        let tint: Color = issue.severity == .error ? .red : .orange
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(tint)
                    .frame(width: 7, height: 7)
                Text(issue.title)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
            }
            Text(issue.detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 5) {
                Image(systemName: "wrench.and.screwdriver")
                    .font(.system(size: 10))
                    .foregroundStyle(tint)
                Text(L10n.text("Fix: ", "Решение: ") + issue.proposedFix)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let alt = issue.alternative {
                Button {
                    Task { await coordinator.runQuickAction(actions: alt.actions) }
                } label: {
                    Text(alt.label)
                        .font(.system(size: 11, weight: .medium))
                }
                .disabled(coordinator.repairing)
                .help(alt.detail)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(colorScheme == .dark ? 0.10 : 0.065), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.26), lineWidth: 0.75))
    }

    @ViewBuilder
    private func stepRow(_ step: RepairStepLog) -> some View {
        HStack(alignment: .top, spacing: 8) {
            switch step.status {
            case .running:
                ProgressView().controlSize(.small)
                    .frame(width: 14, height: 14)
            case .succeeded:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.green)
            case .failed:
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.red)
            case .skipped:
                Image(systemName: "minus.circle")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(step.title)
                    .font(.system(size: 11.5, weight: .medium))
                if !step.detail.isEmpty {
                    Text(step.detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(step.status == .failed ? Color.red : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func checkRow(_ check: DiagnosticCheck) -> some View {
        let icon: (name: String, color: Color) = {
            switch check.status {
            case .ok: return ("checkmark.circle.fill", .green)
            case .warning: return ("exclamationmark.circle.fill", .orange)
            case .error: return ("xmark.circle.fill", .red)
            }
        }()
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon.name)
                .font(.system(size: 11.5))
                .foregroundStyle(icon.color)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(check.title)
                    .font(.system(size: 11.5, weight: .medium))
                Text(check.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

@main
struct Kontur {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let controller = MenuController()
        app.setActivationPolicy(.accessory)
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}
