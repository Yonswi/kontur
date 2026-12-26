import SwiftUI
import AppKit

enum MetroPalette {
    static let zapret = adaptive(0x19765F, 0x78D5B3)
    static let telegram = adaptive(0x376B9C, 0x94BCE5)
    static let surface = adaptive(0xF9FAFB, 0x20242A)
    static let alert = adaptive(0xAB3832, 0xFF9990)

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

private struct MetroGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) var opaque
    let radius: CGFloat
    let tint: Color
    let interactive: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if opaque {
            content.background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.16)))
        } else if #available(macOS 26, *) {
            content.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            content.background(tint, in: shape).background(.thinMaterial, in: shape)
        }
    }
}

extension View {
    func metroGlass(radius: CGFloat, tint: Color = .clear, interactive: Bool = false) -> some View {
        modifier(MetroGlass(radius: radius, tint: tint, interactive: interactive))
    }
}

@MainActor
private struct MetroLine {
    let engine: Engine
    let stations: [MetroStationState]
    let status: String
    let enabled: Bool

    init(_ engine: Engine) {
        self.engine = engine
        let z = engine.kind == .zapret
        let count = z ? 3 : 1
        enabled = engine.requested && engine.state != .stopping
        var state = MetroStationState.skipped
        if engine.waitingForNetwork {
            status = L10n.text("Waiting for network", "Ждём сеть")
        } else if engine.vpnActive {
            status = L10n.text("VPN active", "Активен VPN")
        } else if engine.waitingForApproval {
            status = L10n.text("Approval needed", "Нужен доступ")
        } else if engine.needsInstallation {
            status = L10n.text("Setup needed", "Нужна установка")
        } else if case .failed = engine.state {
            status = L10n.text("Failed", "Ошибка")
        } else if engine.selecting {
            status = L10n.text("Selecting profile", "Подбор профиля")
            state = .waiting
        } else if engine.state == .running && z && !engine.systemRouteReady {
            status = L10n.text("Applying SOCKS", "Применяем SOCKS")
            state = .waiting
        } else if engine.state == .running && enabled {
            if let result = engine.checkResult, result.probes.count == count {
                stations = result.probes.map { $0.ok ? .passed : .failed }
                status = result.passed ? L10n.text("Online", "В сети") :
                    result.answered > 0 ? L10n.text("Partial", "Частично") : L10n.text("No response", "Нет ответа")
                return
            }
            status = L10n.text("Checking", "Проверка")
            state = .waiting
        } else if engine.state == .starting || (enabled && engine.state == .off) {
            status = L10n.text("Starting", "Запуск")
            state = .waiting
        } else {
            status = engine.state == .stopping ? L10n.text("Stopping", "Остановка") : Engine.State.off.label
            state = .off
        }
        stations = Array(repeating: state, count: count)
    }
}

struct MetroDashboard: View {
    @ObservedObject var zapret: Engine
    @ObservedObject var telegram: Engine
    @ObservedObject var repair: RepairCoordinator
    let openNetworkSettings: @MainActor () -> Void
    let openRepair: @MainActor (Bool) -> Void
    let openSettings: @MainActor () -> Void
    let openActivity: @MainActor () -> Void
    let openTelegram: @MainActor () -> Void
    let quitApp: @MainActor () -> Void
    private final class Selection: ObservableObject { @Published var index: Int? }
    @StateObject private var selection = Selection()
    private var selected: Int? {
        get { selection.index }
        nonmutating set { selection.index = newValue }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var names: [String] { ["YouTube", "Media", "Discord", "Telegram DC2"] }

    private func summary(_ states: [MetroStationState]) -> (String, String) {
        let count = states.filter { $0 == .passed }.count
        if repair.repairing { return (L10n.text("Restoring", "Восстановление"), L10n.text("Repairing connections", "Восстанавливаем подключения")) }
        if repair.scanning { return (L10n.text("Diagnostics", "Диагностика"), L10n.text("Checking routes", "Проверяем маршруты")) }
        if zapret.waitingForNetwork || telegram.waitingForNetwork {
            return (L10n.text("Waiting for network", "Ждём сеть"), L10n.text("Checks will resume automatically", "Проверки возобновятся автоматически"))
        }
        if zapret.waitingForApproval || zapret.needsInstallation || zapret.needsNetworkAuthorization {
            return (L10n.text("Setup required", "Нужен доступ"), L10n.text("Allow Kontur to set up SOCKS", "Разреши Контуру настроить SOCKS"))
        }
        if states.contains(.failed) || [zapret, telegram].contains(where: { if case .failed = $0.state { true } else { false } }) {
            var issues = states.indices.filter { states[$0] == .failed }.map { names[$0] }
            for engine in [zapret, telegram] { if case .failed = engine.state { issues.append(engine.kind.name) } }
            return (count > 0 ? L10n.text("Partial access", "Частичный доступ") : L10n.text("Connection error", "Ошибка связи"),
                    L10n.text("Check ", "Проверь ") + issues.joined(separator: ", "))
        }
        if zapret.vpnActive { return (L10n.text("VPN active", "Активен VPN"), L10n.text("Zapret paused while VPN is active", "Запуск Zapret приостановлен")) }
        if states.contains(.waiting) {
            return (L10n.text("Connecting", "Подключение"), L10n.text("Checking routes and services", "Проверяем маршруты и сервисы"))
        }
        if zapret.state == .stopping || telegram.state == .stopping {
            return (L10n.text("Disconnecting", "Отключение"), L10n.text("Stopping selected routes", "Останавливаем выбранные маршруты"))
        }
        if count == 4 { return (L10n.text("Connected", "На связи"), L10n.text("All services are available", "Все сервисы доступны")) }
        if count > 0 { return (L10n.text("Connected", "На связи"), states[3] == .passed ? L10n.text("Only Telegram DC2 is active", "Активен только Telegram DC2") : L10n.text("Only Zapret is active", "Активен только Zapret")) }
        return (L10n.text("Off", "Выключено"), L10n.text("Select a route to connect", "Выбери маршрут для подключения"))
    }

    var body: some View {
        let z = MetroLine(zapret), t = MetroLine(telegram)
        let states = z.stations + t.stations
        let info = summary(states)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(nsImage: KonturLogo.menuBarIcon()).frame(width: 19, height: 19)
                Text("KONTUR").font(.system(size: 15, weight: .bold)).tracking(0.25)
                Spacer()
                icon("slider.horizontal.3", L10n.text("Settings", "Настройки"), openSettings)
                icon("clock.arrow.circlepath", L10n.text("Activity", "Журнал"), openActivity)
                icon("rectangle.portrait.and.arrow.right", L10n.text("Quit Kontur", "Выйти из Kontur"), quitApp)
            }.frame(height: 48).metroRise()
            Divider()
            if let selected {
                details(selected, states: states)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(info.0).font(.system(size: 27, weight: .bold)).tracking(-0.85)
                    Text(info.1).font(.system(size: 13)).foregroundStyle(.secondary).help(info.1)
                }.lineLimit(1).minimumScaleFactor(0.83).frame(height: 72, alignment: .bottomLeading).metroRise(0.035)
                MetroMap(stations: states, zapretOn: z.enabled, telegramOn: t.enabled,
                         onStation: { selected = $0 })
                    .padding(.vertical, 6).metroRise(0.07)
            }
            HStack(spacing: 8) {
                gate(z, tint: MetroPalette.zapret).metroRise(0.12)
                gate(t, tint: MetroPalette.telegram).metroRise(0.17)
            }
            if zapret.waitingForApproval || zapret.needsInstallation || zapret.needsNetworkAuthorization {
                Button(L10n.text("Set up network access…", "Настроить доступ к сети…")) {
                    if zapret.needsNetworkAuthorization && !SystemSOCKS.hasBackup && !zapret.busy {
                        zapret.startFromMenu(approveService: true, openNetworkSettings: openNetworkSettings)
                    } else { openNetworkSettings() }
                }.padding(.top, 8)
            }
            HStack {
                Button { openRepair(false) } label: {
                    Label(L10n.text("Diagnostics", "Диагностика"), systemImage: "wrench.and.screwdriver")
                }.foregroundStyle(repair.hasActiveProblem ? MetroPalette.alert : .secondary)
                Spacer()
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { selected = selected == nil ? 0 : nil }
                } label: {
                    HStack(spacing: 6) {
                        Text(selected == nil ? L10n.text("Stations", "Станции") : L10n.text("Map", "Карта"))
                        Image(systemName: selected == nil ? "arrow.right" : "arrow.left")
                    }
                }
            }.font(.system(size: 13, weight: .semibold)).buttonStyle(.plain)
                .foregroundStyle(.secondary).padding(.top, 15).padding(.bottom, 5).metroRise(0.2)
        }.frame(width: 320)
    }

    private func icon(_ symbol: String, _ title: String, _ action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 26, height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(.secondary).help(title).accessibilityLabel(title)
    }

    private func gate(_ line: MetroLine, tint: Color) -> some View {
        let engine = line.engine
        let on = line.enabled || engine.waitingForApproval
        let color = on ? tint : Color.secondary
        return Button {
            if on {
                engine.autostart = false
                engine.stop(allowNetworkInteraction: true)
            } else {
                if engine.kind == .telegram || (NetworkAccess.isInstalled && !SystemSOCKS.isVPNPrimary()) {
                    engine.autostart = true
                }
                engine.startFromMenu(openNetworkSettings: openNetworkSettings)
            }
        } label: {
            HStack(spacing: 6) {
                Text(engine.kind == .zapret ? "Z" : "T").font(.system(size: 12, weight: .bold, design: .monospaced))
                    .frame(width: 23, height: 30).background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 5))
                    .foregroundStyle(color)
                VStack(alignment: .leading, spacing: 3) {
                    Text(engine.kind.name).font(.system(size: 12, weight: .semibold))
                    Text(line.status).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76))
                }.lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                Image(systemName: "power").font(.system(size: 15, weight: .medium)).foregroundStyle(color)
            }.padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 58)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .metroGlass(radius: 15, tint: color.opacity(on ? 0.075 : 0.015), interactive: true)
            .disabled(engine.state == .stopping || (!engine.requested && (engine.vpnActive || (!engine.waitingForApproval && engine.busy))))
            .accessibilityLabel(engine.kind.name).accessibilityValue(line.status)
            .help((on ? L10n.text("Turn off ", "Выключить ") : L10n.text("Turn on ", "Включить ")) + engine.kind.name)
    }

    private func details(_ index: Int, states: [MetroStationState]) -> some View {
        let engine = index == 3 ? telegram : zapret
        let slot = index == 3 ? 0 : index
        let verified = states[index] == .passed || states[index] == .failed
        let detail = verified ? engine.checkResult?.probes[slot].detail : nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                ForEach(0..<4) { i in
                    Button(names[i]) { selected = i }
                        .buttonStyle(.plain).font(.system(size: 12, weight: i == index ? .bold : .regular))
                        .foregroundStyle(i == index ? Color.primary : .secondary)
                    if i < 3 { Spacer(minLength: 1) }
                }
            }
            Divider()
            HStack {
                Text(engine.kind.name).bold()
                Spacer()
                Text(MetroLine(engine).status)
            }
            Text(L10n.text("Local process", "Локальный процесс") + " · " + (engine.runningPID == nil ? L10n.text("Stopped", "Остановлен") : L10n.text("Running", "Запущен")))
            if index != 3 {
                Text("SOCKS5 · " + (engine.systemRouteReady ? L10n.text("Applied", "Применён") : L10n.text("Not applied", "Не применён")) + (zapret.shortRoute.isEmpty ? "" : " · " + zapret.shortRoute)).lineLimit(1)
            }
            ScrollView {
                Text(detail ?? (engine.state == .running ? L10n.text("No confirmed check yet", "Результата проверки пока нет") : engine.state.label))
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            if index == 3 {
                Button(L10n.text("Open Telegram", "Открыть Telegram"), action: openTelegram).disabled(engine.proxyLink == nil)
            } else {
                Button(L10n.text("Next Zapret profile", "Следующий профиль Zapret")) { zapret.switchProfile() }
                    .disabled(zapret.state != .running || !zapret.requested || zapret.selecting ||
                              zapret.vpnActive || zapret.waitingForNetwork || zapret.needsNetworkAuthorization ||
                              zapret.waitingForApproval || !zapret.systemRouteReady)
            }
        }.font(.system(size: 13)).padding(.vertical, 16).frame(height: 270)
    }
}

struct MetroPageHeader: View {
    let title: String
    let symbol: String
    let back: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: back) {
                Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                    .frame(width: 29, height: 29).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .metroGlass(radius: 15, interactive: true)
            .accessibilityLabel(L10n.text("Back", "Назад"))
            Text(title).font(.system(size: 17, weight: .bold)).tracking(-0.4)
            Spacer()
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(MetroPalette.zapret)
            Divider().frame(height: 15)
            Image(nsImage: KonturLogo.menuBarIcon()).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).frame(height: 50)
    }
}

private final class MetroEntrance: ObservableObject {
    @Published var visible = false
}

private struct MetroRise: ViewModifier {
    @Environment(\.accessibilityReduceMotion) var reduced
    @StateObject private var entrance = MetroEntrance()
    let delay: Double

    func body(content: Content) -> some View {
        let visible = entrance.visible || reduced
        content
            .opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : 7)
            .onAppear {
                guard !entrance.visible else { return }
                withAnimation(reduced ? nil : .timingCurve(0.18, 0.76, 0.26, 1, duration: 0.36).delay(delay)) {
                    entrance.visible = true
                }
            }
    }
}

extension View {
    func metroRise(_ delay: Double = 0) -> some View { modifier(MetroRise(delay: delay)) }
}
