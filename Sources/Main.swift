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
    private lazy var hosting: NSHostingController<AnyView> = {
        let controller = NSHostingController(rootView: AnyView(EmptyView()))
        controller.sizingOptions = [.preferredContentSize]
        return controller
    }()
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
                engines.first { $0.kind == .zapret }?.startFromMenu(
                    approveService: true,
                    retryHelper: !NetworkAccess.daemonBrokenForBuild,
                    openNetworkSettings: showNetworkGuide
                )
            } else {
                showNetworkGuide()
            }
        },
        openActivity: { [weak self] in
            self?.showSettings(tab: 1)
        }
    )
    private var networkGuide: NSPanel?
    private var startupTask: Task<Void, Never>?
    private var quitting = false
    private var launchInstalled: [String]?
    private var pendingUpdate: (directory: URL, resume: [String])?
    private lazy var updates = UpdateController { [weak self] directory, automatic in
        guard let self, !quitting, pendingUpdate == nil else { throw UpdateError.installationFailed }
        let active = engines.filter(\.requested)
        var resume = active.map { $0.kind == .zapret ? Self.resumeZapret : Self.resumeTelegram }
        if !automatic { resume.append(Self.interactiveUpdate) }
        quitting = true
        do {
            try await stopEnginesForExit(allowInteraction: !automatic)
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
    private static let interactiveUpdate = "--interactive-update"

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = ProcessInfo.processInfo.arguments
        let lockPath = FileManager.default.temporaryDirectory.appendingPathComponent("local.kontur.menubar.lock").path
        instanceLock = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        var locked = instanceLock >= 0 && flock(instanceLock, LOCK_EX | LOCK_NB) == 0
        if !locked && instanceLock >= 0 && arguments.contains("--finish-update") {
            for _ in 0..<25 {
                usleep(100_000)
                if flock(instanceLock, LOCK_EX | LOCK_NB) == 0 {
                    locked = true
                    break
                }
            }
        }
        guard locked else {
            if instanceLock >= 0 { close(instanceLock) }
            instanceLock = -1
            NSApp.terminate(nil)
            return
        }
        finishUpdate(arguments)
        status.button?.image = KonturLogo.menuBarIcon()
        status.button?.toolTip = "Kontur"
        status.button?.target = self
        status.button?.action = #selector(togglePopover)
        status.button?.setAccessibilityLabel("Kontur")
        // Keep dismissal in one place. The status button owns its entire click.
        popover.behavior = .applicationDefined
        popover.delegate = self
        popover.animates = false
        if #available(macOS 14.0, *) { popover.hasFullSizeContent = true }
        _ = repair

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        sleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.popover.performClose(nil)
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

        let resumingUpdate = arguments.contains("--resume-update")
        let interactiveUpdate = arguments.contains(Self.interactiveUpdate)
        let resumingSetup = NetworkAccess.isInstalled && arguments.contains(Self.resumeZapret)
        startupTask = Task { @MainActor in
            defer { startupTask = nil }
            await NetworkAccess.retireLegacyService()
            guard !quitting else { return }
            var canStartZapret = true
            let zapretEngine = engines.first { $0.kind == .zapret }
            if zapretEngine?.busy != true && zapretEngine?.requested != true {
                do {
                    try await NetworkAccess.restore()
                } catch {
                    if error is SystemSOCKS.AuthorizationRequired,
                       case .valid(let savedService, let savedPort) = SystemSOCKS.backupStatus,
                       SystemSOCKS.isConfiguredInPreferences(port: savedPort, services: [savedService]),
                       let zapretEngine {
                        if (!resumingUpdate && zapretEngine.autostart) || resumingSetup {
                            // Adopt the already-configured SOCKS5 route so internet works immediately without Touch ID.
                            zapretEngine.port = String(savedPort)
                        } else {
                            do {
                                try await NetworkAccess.restore(allowInteraction: true)
                            } catch {
                                canStartZapret = false
                                if !zapretEngine.busy && !zapretEngine.requested {
                                    zapretEngine.recordStartupRecoveryFailure(error)
                                }
                            }
                        }
                    } else {
                        canStartZapret = false
                        if let zapretEngine, !zapretEngine.busy && !zapretEngine.requested {
                            zapretEngine.recordStartupRecoveryFailure(error)
                        }
                    }
                }
            }
            guard !quitting else { return }
            for engine in engines {
                if engine.busy || engine.requested { continue }
                if engine.kind == .zapret && !canStartZapret { continue }
                if engine.kind == .zapret && resumingSetup && (!resumingUpdate || interactiveUpdate) {
                    engine.startFromMenu(openNetworkSettings: showNetworkGuide)
                    continue
                }
                if (!resumingUpdate && engine.autostart) || (engine.kind == .zapret && resumingSetup) ||
                    (engine.kind == .telegram && arguments.contains(Self.resumeTelegram)) {
                    engine.start()
                }
            }
            updates.startSchedule()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag && !popover.isShown && !quitting { togglePopover() }
        return true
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
        if popover.contentViewController == nil { popover.contentViewController = hosting }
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

    private func isStatusClick(_ point: NSPoint) -> Bool {
        guard let frame = statusButtonFrame else { return false }
        let menuHeight = status.button?.window?.screen?.safeAreaInsets.top ?? 0
        return frame.insetBy(dx: -1, dy: -max(1, (menuHeight - frame.height) / 2)).contains(point)
    }

    private func trackPopoverDismissal() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [clicks, .keyDown]) { [weak self] event in
            guard let self, let popoverWindow = hosting.view.window else { return event }
            if event.type == .keyDown {
                guard event.keyCode == 53, event.window === popoverWindow else { return event }
                popover.performClose(nil)
                return nil
            }
            var window = event.window
            while let current = window {
                if current === popoverWindow { return event }
                window = current.parent
            }
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            // The status button's own action closes the popover on a second click.
            if !isStatusClick(point) { popover.performClose(nil) }
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] event in
            MainActor.assumeIsolated {
                // macOS may deliver the menu-bar mouse-down through SystemUIServer
                // before sending the button action to this process on mouse-up.
                let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
                guard let self, !self.isStatusClick(point) else { return }
                self.popover.performClose(nil)
            }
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
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.statusButtonFrame != anchor else { return }
                self.popover.performClose(nil)
            }
        }
        timer.tolerance = 0.1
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
        .frame(width: 400, height: min(475, max(260, availableHeight - 36)))))
        if refresh {
            Task { @MainActor [weak self] in
                await self?.repair.openAndScan(autoStart: autoStart)
            }
        }
    }

    private func showNetworkGuide() {
        let installed = NetworkAccess.isInstalled
        let window: NSPanel
        if let existing = networkGuide {
            window = existing
            window.level = installed ? .floating : .normal
        } else {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 430, height: 278),
                styleMask: [.titled, .closable], backing: .buffered, defer: false
            )
            panel.title = L10n.text("Zapret Setup", "Настройка Zapret")
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.level = installed ? .floating : .normal
            networkGuide = panel
            window = panel
        }
        let zapret = engines.first { $0.kind == .zapret }!
        window.contentViewController = NSHostingController(rootView: NetworkGuide(
            installed: installed, engine: zapret,
            install: { [weak self] in self?.installAndContinue() },
            done: { [weak window] in window?.close() }))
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
        .id(tab)
        .frame(width: 400, height: min(475, max(260, availableHeight - 36)))))
    }

    private func stopEnginesForExit(allowInteraction: Bool = false) async throws {
        if let startupTask {
            startupTask.cancel()
            await startupTask.value
        }
        if let zapret = engines.first(where: { $0.kind == .zapret }),
           zapret.busy, !zapret.requested {
            let ownedPorts = Set([Int(zapret.port), zapret.lastRoutedPort].compactMap { $0 })
            let services = zapret.activeRoutedServices
            let routeRemains = SystemSOCKS.hasBackup || ownedPorts.contains {
                SystemSOCKS.isActive(port: $0) || SystemSOCKS.isConfiguredInPreferences(port: $0, services: services)
            }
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
            let services = zapret?.activeRoutedServices ?? []
            try await NetworkAccess.restore(ports: ownedPorts, services: services, allowInteraction: allowInteraction)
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
        VStack(spacing: 0) {
            if let zapret, let telegram {
                MetroDashboard(zapret: zapret, telegram: telegram, repair: repair,
                               openNetworkSettings: openNetworkSettings, openRepair: openRepair,
                               openSettings: openSettings, openActivity: openActivity,
                               openTelegram: openTelegram, quitApp: quitApp)
            }
            VStack(alignment: .leading, spacing: 9) {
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
            .padding(.horizontal, 17)
        }
        .padding(.bottom, 12)
        .frame(width: 354)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PopoverMenuBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if opaque {
            MetroPalette.surface
        } else if #available(macOS 26.0, *) {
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

private struct PulseRestoreSection: View {
    @ObservedObject var zapret: Engine
    let action: @MainActor () -> Void

    var body: some View {
        if !zapret.requested && (SystemSOCKS.hasBackup || zapret.runningPID != nil) {
            PulseRestoreButton(disabled: !zapret.canRestoreNetwork, action: action)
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
