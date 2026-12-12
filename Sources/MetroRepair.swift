import SwiftUI

struct RepairPopoverView: View {
    @ObservedObject var coordinator: RepairCoordinator
    let back: @MainActor () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private struct Status {
        let title: String
        let detail: String
        let symbol: String
        let tint: Color
        var inProgress = false
    }

    private var warning: Color {
        colorScheme == .dark
            ? Color(red: 0.96, green: 0.76, blue: 0.48)
            : Color(red: 0.53, green: 0.35, blue: 0.09)
    }

    private var currentStatus: Status {
        if coordinator.repairing {
            return Status(title: L10n.text("Restoring routes", "Восстанавливаем маршруты"),
                          detail: L10n.text("Follow the repair steps below", "Ход починки появится ниже"),
                          symbol: "wrench", tint: MetroPalette.telegram, inProgress: true)
        }
        if coordinator.scanning {
            return Status(title: L10n.text("Checking the network", "Проверяем сеть"),
                          detail: L10n.text("Results will appear here", "Здесь появятся результаты проверки"),
                          symbol: "arrow.triangle.branch", tint: MetroPalette.telegram, inProgress: true)
        }
        if let outcome = coordinator.outcome {
            switch outcome {
            case .fixed(let detail):
                return Status(title: L10n.text("Fixed", "Исправлено"), detail: detail,
                              symbol: "checkmark", tint: MetroPalette.zapret)
            case .partial(let detail):
                return Status(title: L10n.text("Partially fixed", "Частично исправлено"), detail: detail,
                              symbol: "exclamationmark", tint: warning)
            case .stillBlocked(let detail):
                return Status(title: L10n.text("Action needed", "Проблема сохраняется"), detail: detail,
                              symbol: "xmark", tint: MetroPalette.alert)
            case .nothingToFix:
                return clearStatus
            }
        }
        if let report = coordinator.report {
            if report.isHealthy { return clearStatus }
            let tint = report.issues.contains { $0.severity == .error } ? MetroPalette.alert : warning
            return Status(title: L10n.text("Issues found", "Найдены проблемы"),
                          detail: report.summaryHeadline, symbol: "exclamationmark", tint: tint)
        }
        return Status(title: L10n.text("Check your connection", "Проверка связи"),
                      detail: L10n.text("Checks leave network settings unchanged", "Проверка не меняет настройки сети"),
                      symbol: "arrow.triangle.branch", tint: MetroPalette.telegram)
    }

    private var clearStatus: Status {
        Status(title: L10n.text("All clear", "Всё в порядке"),
               detail: L10n.text("No issues found in the last check", "Последняя проверка не нашла проблем"),
               symbol: "checkmark", tint: MetroPalette.zapret)
    }

    var body: some View {
        VStack(spacing: 0) {
            MetroPageHeader(title: L10n.text("Diagnostics", "Диагностика"),
                            symbol: "wrench.and.screwdriver", back: back)
            Divider()
                .padding(.horizontal, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    summary(currentStatus)
                    if coordinator.steps.isEmpty && (coordinator.scanning || coordinator.report == nil) {
                        inspectionPlan
                    }
                    if !coordinator.steps.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionTitle(L10n.text("Repair steps", "Ход починки"))
                            route {
                                ForEach(coordinator.steps) { step in
                                    stepRow(step)
                                }
                            }
                        }
                    }
                    if let report = coordinator.report, !coordinator.scanning {
                        if !report.issues.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                sectionTitle(L10n.text("Issues", "Проблемы"))
                                ForEach(report.issues) { issue in
                                    issueCard(issue)
                                }
                            }
                        }
                        if !report.checks.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                sectionTitle(L10n.text("System checks", "Проверка системы"), time: report.timestamp)
                                route {
                                    ForEach(report.checks) { check in
                                        checkRow(check)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }.metroRise(0.03)

            Divider()
                .padding(.horizontal, 16)
            controls.metroRise(0.08)
        }
    }

    // The inspector returns a single report. These stops describe scope,
    // never fabricated per-step progress or results from a previous scan.
    private var inspectionPlan: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle(L10n.text("What Kontur checks", "Что проверяет Контур"))
            VStack(spacing: 0) {
                scope("globe", L10n.text("Internet", "Интернет"),
                      L10n.text("Active network and direct access", "Активная сеть и прямой доступ"), MetroPalette.zapret)
                scope("arrow.triangle.branch", L10n.text("System route", "Маршрут macOS"),
                      L10n.text("SOCKS5, other proxies and VPN", "SOCKS5, другие прокси и VPN"), MetroPalette.zapret)
                scope("network", L10n.text("Local services", "Локальные службы"),
                      L10n.text("Background processes and port conflicts", "Фоновые процессы и занятые порты"), MetroPalette.telegram)
                scope("shippingbox", L10n.text("Components", "Компоненты"),
                      "Zapret · TG WS Proxy · Telegram", MetroPalette.telegram)
            }
            .background(alignment: .leading) {
                Rectangle()
                    .fill(LinearGradient(colors: [MetroPalette.zapret, MetroPalette.telegram],
                                         startPoint: .top, endPoint: .bottom))
                    .opacity(0.52)
                    .frame(width: 1.5)
                    .frame(width: 28)
                    .padding(.vertical, 26)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .metroGlass(radius: 16)
        }
    }

    private func scope(_ symbol: String, _ title: String, _ detail: String, _ tint: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(MetroPalette.surface, in: Circle())
                .overlay(Circle().strokeBorder(tint.opacity(0.66), lineWidth: 1.25))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.72))
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }

    private func summary(_ status: Status) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(status.tint.opacity(0.13))
                Circle()
                    .strokeBorder(status.tint.opacity(0.56), lineWidth: 1.3)
                if status.inProgress {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: status.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(status.tint)
                }
            }
            .frame(width: 38, height: 38)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(status.title)
                    .font(.system(size: 20, weight: .semibold))
                    .tracking(-0.4)
                    .accessibilityAddTraits(.isHeader)
                Text(status.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .metroGlass(radius: 18, tint: status.tint.opacity(0.09))
        .accessibilityElement(children: .combine)
    }

    private func sectionTitle(_ title: String, time: Date? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let time {
                Spacer()
                Text(time, format: .dateTime.hour().minute())
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L10n.text("Last check time", "Время последней проверки"))
                    .accessibilityValue(time.formatted(.dateTime.hour().minute()))
            }
        }
        .padding(.horizontal, 2)
    }

    private func route<Content: View>(@ViewBuilder rows: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: rows)
            .background(alignment: .leading) {
                Capsule()
                    .fill(MetroPalette.telegram.opacity(0.26))
                    .frame(width: 1.5)
                    .padding(.vertical, 16)
                    .offset(x: 9.25)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .metroGlass(radius: 16)
    }

    private func issueCard(_ issue: RepairIssue) -> some View {
        let tint = issue.severity == .error ? MetroPalette.alert : warning
        return HStack(alignment: .top, spacing: 10) {
            marker(symbol: "exclamationmark", tint: tint)
            VStack(alignment: .leading, spacing: 6) {
                Text(issue.title)
                    .font(.system(size: 13, weight: .semibold))
                Text(issue.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Label(issue.proposedFix, systemImage: "wrench")
                    .font(.system(size: 12, weight: .medium))
                if let alternative = issue.alternative {
                    Button {
                        Task { await coordinator.runQuickAction(actions: alternative.actions) }
                    } label: {
                        Label(alternative.label, systemImage: "arrow.turn.down.right")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .disabled(coordinator.repairing || coordinator.scanning)
                    .help(alternative.detail)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .metroGlass(radius: 14, tint: tint.opacity(0.075))
    }

    private func marker(symbol: String, tint: Color) -> some View {
        Circle()
            .fill(MetroPalette.surface)
            .overlay {
                Circle().strokeBorder(tint.opacity(0.86), lineWidth: 1.25)
            }
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(tint)
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
    }

    private func stop(title: String, detail: String, symbol: String,
                      tint: Color, statusLabel: String, inProgress: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if inProgress {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 20, height: 20)
                    .background(MetroPalette.surface, in: Circle())
                    .accessibilityHidden(true)
            } else {
                marker(symbol: symbol, tint: tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
        .accessibilityValue(statusLabel)
    }

    private func stepRow(_ step: RepairStepLog) -> some View {
        switch step.status {
        case .running:
            stop(title: step.title, detail: step.detail, symbol: "ellipsis", tint: MetroPalette.telegram,
                 statusLabel: L10n.text("In progress", "В процессе"), inProgress: true)
        case .succeeded:
            stop(title: step.title, detail: step.detail, symbol: "checkmark", tint: MetroPalette.zapret,
                 statusLabel: L10n.text("Completed", "Выполнено"))
        case .failed:
            stop(title: step.title, detail: step.detail, symbol: "xmark", tint: MetroPalette.alert,
                 statusLabel: L10n.text("Failed", "Ошибка"))
        case .skipped:
            stop(title: step.title, detail: step.detail, symbol: "minus", tint: .secondary,
                 statusLabel: L10n.text("Skipped", "Пропущено"))
        }
    }

    private func checkRow(_ check: DiagnosticCheck) -> some View {
        switch check.status {
        case .ok:
            stop(title: check.title, detail: check.detail, symbol: "checkmark", tint: MetroPalette.zapret,
                 statusLabel: L10n.text("Passed", "Пройдено"))
        case .warning:
            stop(title: check.title, detail: check.detail, symbol: "exclamationmark", tint: warning,
                 statusLabel: L10n.text("Warning", "Предупреждение"))
        case .error:
            stop(title: check.title, detail: check.detail, symbol: "xmark", tint: MetroPalette.alert,
                 statusLabel: L10n.text("Failed", "Ошибка"))
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button {
                coordinator.showActivityLog()
            } label: {
                Label(L10n.text("Activity", "Журнал"), systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 7)
                    .frame(height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)

            if coordinator.repairing {
                action(L10n.text("Stop", "Остановить"), symbol: "stop.fill", tint: warning) {
                    coordinator.cancelRepair()
                }
            } else if coordinator.scanning {
                action(L10n.text("Back", "Назад"), symbol: "chevron.left", tint: MetroPalette.telegram, run: back)
            } else if coordinator.report == nil {
                action(L10n.text("Check connection", "Проверить связь"), symbol: "play.fill", tint: MetroPalette.zapret) {
                    Task { await coordinator.openAndScan(autoStart: false) }
                }
            } else {
                Button {
                    Task { await coordinator.openAndScan(autoStart: false) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 34, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .metroGlass(radius: 11, interactive: true)
                .accessibilityLabel(L10n.text("Scan again", "Проверить снова"))
                .help(L10n.text("Scan again", "Проверить снова"))

                if coordinator.report?.hasAutoFixableIssues == true {
                    Button(L10n.text("Not now", "Не сейчас"), action: back)
                        .font(.system(size: 12))
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                    action(L10n.text("Fix", "Починить"), symbol: "wrench", tint: MetroPalette.telegram) {
                        Task { await coordinator.runRepair() }
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    action(L10n.text("Done", "Готово"), symbol: "checkmark", tint: MetroPalette.telegram, run: back)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func action(_ title: String, symbol: String, tint: Color, run: @escaping @MainActor () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 11)
                .frame(height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .metroGlass(radius: 11, tint: tint.opacity(0.15), interactive: true)
    }
}
