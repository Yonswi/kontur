import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class LoginState: ObservableObject {
    @Published var status: SMAppService.Status = .notRegistered
    @Published var error: String?
    @Published var networkError = NetworkAccess.legacyRetirementError
    @Published var networkBusy = false
    @Published private(set) var serviceReady: Bool?
    private var preferencesVisible = false
    private var serviceCheck: Task<Void, Never>?

    func showPreferences() {
        preferencesVisible = true
        refresh()
    }

    func hidePreferences() {
        preferencesVisible = false
        cancelServiceCheck()
    }

    private func cancelServiceCheck() {
        serviceCheck?.cancel()
        serviceCheck = nil
    }

    func refresh(reload: Bool = false) {
        guard preferencesVisible else { return }
        let nextStatus = SMAppService.mainApp.status
        if status != nextStatus { status = nextStatus }
        if reload { cancelServiceCheck() }
        guard serviceCheck == nil else { return }

        // usingDirectMode already verifies the installed helper. Keep that
        // file read and hash out of SwiftUI's body and the journal tab.
        if NetworkAccess.usingDirectMode {
            if serviceReady != false { serviceReady = false }
            return
        }
        serviceCheck = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let loaded = await RepairSystemInspector.networkServiceLoaded()
            guard !Task.isCancelled, let self else { return }
            serviceCheck = nil
            if serviceReady != loaded { serviceReady = loaded }
        }
    }
}

private struct ZapretNetworkAccessSection: View {
    @ObservedObject var zapret: Engine
    @ObservedObject var login: LoginState
    let authorizeNetwork: () -> Void
    let unregisterNetwork: () -> Void

    var body: some View {
        MetroSettingsSection(title: L10n.text("Zapret Network Access", "Сетевой доступ Zapret"), symbol: "network", tint: MetroPalette.zapret) {
            if login.serviceReady == nil {
                ProgressView().controlSize(.small)
            } else if login.serviceReady == true {
                Label(L10n.text("Network service loaded", "Сетевая служба загружена"), systemImage: "checkmark.circle")
                    .foregroundStyle(MetroPalette.zapret)
                Text(L10n.text("Automatically enables and restores local SOCKS5 without repeated prompts.", "Автоматически включает и отключает локальный SOCKS5 без повторных запросов."))
                    .metroSettingNote()
                Button(L10n.text("Remove Network Service", "Удалить сетевую службу"), action: unregisterNetwork)
                    .disabled(!NetworkAccess.isInstalled || zapret.busy || login.networkBusy)
            } else {
                Button(L10n.text("Set up network service…", "Настроить сетевую службу…"), action: authorizeNetwork)
                    .disabled(!NetworkAccess.isInstalled || zapret.busy || login.networkBusy)
                if !NetworkAccess.isInstalled {
                    Text(L10n.text("Move Kontur.app to Applications and open it from there to enable the network service.", "Перемести Kontur.app в папку «Программы» и открой оттуда, чтобы подключить сетевую службу."))
                        .metroSettingNote()
                } else {
                    Text(L10n.text("The service manages the proxy in the background. macOS may request approval again after an update.", "Служба управляет прокси в фоне. После обновления macOS может снова запросить разрешение."))
                        .metroSettingNote()
                }
            }
            if login.networkBusy { ProgressView().controlSize(.small) }
            if let error = login.networkError { Text(error).foregroundStyle(MetroPalette.alert) }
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
            HStack(spacing: 12) {
                Button(action: back) {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                        .frame(width: 29, height: 29).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .metroGlass(radius: 15, interactive: true)
                .accessibilityLabel(L10n.text("Back", "Назад"))
                HStack(spacing: 4) {
                    tab(0, L10n.text("Settings", "Настройки"), symbol: "slider.horizontal.3")
                    tab(1, L10n.text("Activity", "Журнал"), symbol: "clock.arrow.circlepath")
                }
                .padding(3)
                .metroGlass(radius: 12)
                Image(nsImage: KonturLogo.menuBarIcon()).accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            Divider()
            ScrollView {
                if router.selectedTab == 0 {
                    preferences
                        .onAppear { login.showPreferences() }
                        .onDisappear { login.hidePreferences() }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(engines) { JournalView(engine: $0) }
                    }
                    .padding(16)
                }
            }
            .metroRise(0.03)
            .id(router.selectedTab)
        }
        .id(language)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
    }

    private func tab(_ index: Int, _ title: String, symbol: String) -> some View {
        let selected = router.selectedTab == index
        return Button {
            router.selectedTab = index
        } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? MetroPalette.zapret : Color.primary.opacity(0.76))
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(selected ? MetroPalette.zapret.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 12) {
            MetroSettingsSection(title: L10n.text("General", "Основное"), symbol: "gearshape") {
                Picker(L10n.text("Language", "Язык"), selection: $language) {
                    ForEach(L10n.Choice.allCases, id: \.rawValue) { choice in
                        Text(choice.label).tag(choice.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle(L10n.text("Open Kontur at Login", "Открывать Kontur при входе в macOS"), isOn: Binding(
                    get: { login.status == .enabled || login.status == .requiresApproval },
                    set: changeLogin))
                if login.status == .requiresApproval {
                    Button(L10n.text("Open Login Items Settings", "Открыть настройки объектов входа")) {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                }
                if let message = login.error { Text(message).foregroundStyle(MetroPalette.alert) }
            }
            if let zapret = engines.first(where: { $0.kind == .zapret }) {
                ZapretNetworkAccessSection(
                    zapret: zapret,
                    login: login,
                    authorizeNetwork: authorizeNetwork,
                    unregisterNetwork: unregisterNetwork
                )
            }
            MetroSettingsSection(title: L10n.text("Checks & Diagnostics", "Проверки и диагностика"), symbol: "arrow.triangle.branch") {
                Picker(L10n.text("Check Connection", "Проверять подключение"), selection: $checkInterval) {
                    ForEach(CheckInterval.allCases, id: \.rawValue) { interval in
                        Text(interval.label).tag(interval.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.text("Longer intervals reduce background activity. If the first check fails, Kontur retries after five seconds.",
                               "Редкие проверки снижают фоновую нагрузку. При первом сбое повторная проверка запускается через 5 секунд."))
                    .metroSettingNote()
                Divider()
                Button(action: openRepair) {
                    Label(L10n.text("Open Auto-Repair…", "Открыть автопочинку…"), systemImage: "wrench.and.screwdriver")
                }
                Text(L10n.text("Checks active VPNs, occupied ports, stale macOS proxies, keys and components, and fixes issues automatically.",
                               "Проверяет VPN, занятые порты, зависшие прокси macOS, ключи и компоненты и автоматически исправляет сбои."))
                    .metroSettingNote()
            }
            ForEach(engines) { engine in
                EngineSettings(engine: engine, otherEngine: engines.first { $0 !== engine },
                               openTelegram: openTelegram, copyTelegramLink: copyTelegramLink,
                               copySOCKSAddress: copySOCKSAddress)
            }
            MetroSettingsSection(title: L10n.text("Updates", "Обновления"), symbol: "arrow.down.circle") {
                Toggle(L10n.text("Install updates automatically", "Устанавливать обновления автоматически"), isOn: $automaticUpdates)
                if let release = updates.release {
                    LabeledContent(L10n.text("Available version", "Доступна версия"), value: release.manifest.version)
                }
                HStack(spacing: 8) {
                    Button(L10n.text("Check for Updates", "Проверить обновления")) {
                        Task { await updates.check() }
                    }
                    .disabled(updates.busy)
                    if updates.release != nil {
                        Button(L10n.text("Update", "Обновить")) {
                            Task { await updates.install() }
                        }
                        .disabled(updates.busy)
                    }
                    if updates.busy { ProgressView().controlSize(.small) }
                }
                if let message = updates.message { Text(message).metroSettingNote() }
            }
        }
        .padding(16)
        .toggleStyle(.switch)
        .controlSize(.small)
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
                login.refresh(reload: true)
            } catch {
                login.networkError = error.localizedDescription
                login.refresh(reload: true)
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
                login.refresh(reload: true)
            } catch {
                login.networkError = error.localizedDescription
                login.refresh(reload: true)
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
        MetroSettingsSection(title: engine.kind.name, symbol: engine.kind.icon, tint: engine.kind == .zapret ? MetroPalette.zapret : MetroPalette.telegram) {
            LabeledContent(L10n.text("Bundled Version", "Встроенная версия"), value: engine.version)
            LabeledContent(L10n.text("Proxy Address", "Адрес прокси"), value: "127.0.0.1:\(engine.port)")
            LabeledContent(L10n.text("Mode", "Режим"), value: engine.route.isEmpty ? L10n.text("Automatic Selection", "Автоподбор") : engine.route)
            if !engine.checkDetail.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("Last Check", "Последняя проверка"))
                    Text(engine.checkDetail).metroSettingNote()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Text(L10n.text("Local Port", "Локальный порт"))
                Spacer(minLength: 4)
                TextField(L10n.text("Local Port", "Локальный порт"), text: $draft.value)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .accessibilityLabel(L10n.text("Local Port", "Локальный порт"))
                    .frame(maxWidth: 95)
                    .onSubmit(applyPort)
                Button(L10n.text("Apply", "Применить"), action: applyPort)
                    .disabled(portNumber == nil || portNumber == UInt16(engine.port))
            }
            .disabled(engine.busy)
            if portNumber == nil {
                Text(L10n.text("Choose an available port from 1024 through 65535 that differs from the other proxy port.", "Укажи свободный порт от 1024 до 65535, отличный от порта второго прокси."))
                    .metroSettingNote()
            }
            Toggle(L10n.text("Start When Kontur Opens", "Запускать при открытии Kontur"), isOn: $engine.autostart)
            if engine.kind == .zapret {
                VStack(alignment: .leading, spacing: 6) {
                    Button(L10n.text("Check Now", "Проверить связь"), action: { engine.recheckNow() })
                        .disabled(engine.state != .running || engine.selecting)
                    Button(L10n.text("Next Profile", "Сменить профиль"), action: { engine.switchProfile() })
                        .disabled(engine.state != .running || engine.selecting || !engine.requested || engine.vpnActive || !engine.systemRouteReady || engine.waitingForNetwork || engine.needsNetworkAuthorization)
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
                .metroSettingNote()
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

    private var tint: Color { engine.kind == .zapret ? MetroPalette.zapret : MetroPalette.telegram }

    var body: some View {
        MetroSettingsSection(title: engine.kind.name, symbol: engine.kind.icon, tint: tint) {
            if engine.journal.isEmpty {
                Text(L10n.text("No activity yet", "Событий пока нет"))
                    .metroSettingNote()
            } else {
                HStack(spacing: 8) {
                    Button(L10n.text("Copy", "Копировать")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(engine.journal.reversed().joined(separator: "\n"), forType: .string)
                    }
                    Button(L10n.text("Clear", "Очистить"), action: engine.clearJournal)
                }
                .controlSize(.small)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(engine.journal.reversed().enumerated()), id: \.offset) { index, entry in
                        journalEntry(entry, latest: index == 0, last: index == engine.journal.count - 1)
                    }
                }
            }
        }
    }

    private func journalEntry(_ value: String, latest: Bool, last: Bool) -> some View {
        let separator = value.range(of: " · ")
        let time = separator.map { String(value[..<$0.lowerBound]) }
        let message = separator.map { String(value[$0.upperBound...]) } ?? value
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if let time {
                    Text(time)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .frame(height: 14)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Text(message)
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 17)
        .padding(.top, 5)
        .padding(.bottom, last ? 2 : 10)
        .overlay(alignment: .leading) {
            // Each row owns its rail segment, including wrapped and lazy rows.
            // The marker and the time share a baseline band centred at 5 + 14/2.
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: 12)
                if !latest || !last {
                    var rail = Path()
                    rail.move(to: CGPoint(x: center.x, y: latest ? center.y : 0))
                    rail.addLine(to: CGPoint(x: center.x, y: last ? center.y : size.height))
                    context.stroke(rail, with: .color(tint.opacity(0.35)), lineWidth: 1)
                }
                let stop = Path(ellipseIn: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7))
                context.fill(stop, with: .color(MetroPalette.surface))
                context.stroke(stop, with: .color(tint.opacity(latest ? 1 : 0.72)), lineWidth: 1)
                if latest {
                    context.fill(Path(ellipseIn: CGRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3)),
                                 with: .color(tint))
                }
            }
            .frame(width: 8)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MetroSettingsSection<Content: View>: View {
    let title: String
    let symbol: String
    var tint: Color = .secondary
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 23, height: 23)
                    .background(tint.opacity(0.11), in: Circle())
                    .overlay(Circle().strokeBorder(tint.opacity(0.30), lineWidth: 1))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .layoutPriority(1)
                    .accessibilityAddTraits(.isHeader)
                Rectangle()
                    .fill(tint.opacity(0.20))
                    .frame(height: 1)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 8) {
                content
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .metroGlass(radius: 15, tint: tint.opacity(0.055))
    }
}

private extension View {
    func metroSettingNote() -> some View {
        font(.system(size: 11.5))
            .foregroundStyle(.primary.opacity(0.72))
            .fixedSize(horizontal: false, vertical: true)
    }
}
