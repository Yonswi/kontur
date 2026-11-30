import Foundation

struct ProxyProfile: Sendable {
    let englishName: String
    let russianName: String
    let englishShortName: String
    let russianShortName: String
    let arguments: [String]

    var name: String { L10n.text(englishName, russianName) }
    var shortName: String { L10n.text(englishShortName, russianShortName) }

    static let zapret = [
        Self(englishName: "TLS record (SNI) + disorder", russianName: "TLS-запись (SNI) + disorder",
             englishShortName: "TLS (SNI)", russianShortName: "TLS-запись (SNI)",
             arguments: ["--filter-tcp=80", "--methodeol", "--new",
                         "--filter-tcp=443", "--tlsrec=sniext", "--split-pos=1,midsld", "--disorder"]),
        Self(englishName: "SNI splitting + disorder", russianName: "Разделение SNI + disorder",
             englishShortName: "SNI split", russianShortName: "Разделение SNI",
             arguments: ["--filter-tcp=80", "--methodeol", "--new",
                         "--filter-tcp=443", "--split-pos=1,midsld", "--disorder"]),
        Self(englishName: "TLS record (domain) + disorder", russianName: "TLS-запись (домен) + disorder",
             englishShortName: "TLS (domain)", russianShortName: "TLS-запись (домен)",
             arguments: ["--filter-tcp=80", "--methodeol", "--new",
                         "--filter-tcp=443", "--tlsrec=midsld", "--split-pos=1,midsld", "--disorder"]),
        Self(englishName: "TLS record (sniext+1) + disorder", russianName: "TLS-запись (sniext+1) + disorder",
             englishShortName: "TLS +1", russianShortName: "TLS-запись +1",
             arguments: ["--filter-tcp=80", "--methodeol", "--new",
                         "--filter-tcp=443", "--tlsrec=sniext+1", "--split-pos=2", "--disorder"]),
        Self(englishName: "TLS record + multisplit", russianName: "TLS-запись + сплит",
             englishShortName: "TLS split", russianShortName: "TLS-сплит",
             arguments: ["--filter-tcp=80", "--methodeol", "--new",
                         "--filter-tcp=443", "--tlsrec=sniext", "--split-pos=1,midsld"]),
        Self(englishName: "TLS record + OOB (SNI)", russianName: "TLS-запись + OOB (SNI)",
             englishShortName: "TLS + OOB", russianShortName: "TLS + OOB",
             arguments: ["--filter-tcp=80", "--methodeol", "--new",
                         "--filter-tcp=443", "--tlsrec=sniext", "--split-pos=1,midsld", "--oob"])
    ]
    static let telegram = Self(englishName: "WebSocket · CF and TCP fallback", russianName: "WebSocket · резерв CF и TCP",
                               englishShortName: "WebSocket", russianShortName: "WebSocket",
                               arguments: [])
}

enum CheckInterval: Int, CaseIterable {
    case responsive = 20
    case balanced = 60
    case economical = 180

    static let key = "proxy.checkInterval"

    static var saved: Self {
        Self(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .balanced
    }

    var label: String {
        switch self {
        case .responsive: L10n.text("Every 20 seconds", "Каждые 20 секунд")
        case .balanced: L10n.text("Every minute", "Раз в минуту")
        case .economical: L10n.text("Every 3 minutes", "Раз в 3 минуты")
        }
    }
}

enum ProxyCheck {
    struct Probe: Sendable, Identifiable {
        let id: String
        let label: String
        let ok: Bool
        let detail: String
    }

    struct Result: Sendable {
        let answered: Int
        let expected: Int
        let detail: String
        let unavailable: [String]
        let probes: [Probe]

        var passed: Bool { answered == expected }
        var shortReason: String {
            unavailable.isEmpty ? "" : L10n.text("No response: ", "Нет ответа: ") + unavailable.joined(separator: ", ")
        }

        static func combine(_ results: [Self]) -> Self {
            Self(answered: results.reduce(0) { $0 + $1.answered },
                 expected: results.reduce(0) { $0 + $1.expected },
                 detail: results.map(\.detail).joined(separator: " · "),
                 unavailable: results.flatMap(\.unavailable),
                 probes: results.flatMap(\.probes))
        }
    }

    nonisolated static func zapret(port: String, launcher: URL, resources: URL) async -> Result? {
        async let youtube = measure(port: port, launcher: launcher, resources: resources,
                                    site: "YouTube", label: "YT", address: "https://www.youtube.com/generate_204",
                                    expectedCodes: 204...204, minBytes: 0)
        async let media = measure(port: port, launcher: launcher, resources: resources,
                                  site: L10n.text("YT Media", "YT Медиа"),
                                  label: L10n.text("Media", "Медиа"),
                                  address: "https://i.ytimg.com/vi/dQw4w9WgXcQ/default.jpg",
                                  expectedCodes: 200...200, minBytes: 1024)
        async let discord = measure(port: port, launcher: launcher, resources: resources,
                                    site: "Discord", label: "Discord", address: "https://discord.com/api/v10/gateway",
                                    expectedCodes: 200...200, minBytes: 10)
        guard let youtube = await youtube, let media = await media, let discord = await discord else { return nil }
        return .combine([youtube, media, discord])
    }

    nonisolated static func telegram(port: String, key: String, launcher: URL, resources: URL) async -> Result? {
        await measure(port: port, launcher: launcher, resources: resources, site: "Telegram",
                      label: "DC2", address: "", telegramKey: key)
    }

    private nonisolated static func measure(port: String, launcher: URL, resources: URL,
                                            site: String, label: String, address: String,
                                            expectedCodes: ClosedRange<Int> = 200...299,
                                            minBytes: Int = 0,
                                            telegramKey: String? = nil) async -> Result? {
        func failed(_ reason: String) -> Result {
            let message = "\(site): \(reason)"
            return Result(answered: 0, expected: 1, detail: message, unavailable: [site],
                          probes: [Probe(id: site, label: label, ok: false, detail: message)])
        }
        guard !Task.isCancelled else { return nil }
        let test = Process()
        let output = Pipe()
        test.standardError = FileHandle.nullDevice
        if let telegramKey {
            test.standardOutput = FileHandle.nullDevice
            test.executableURL = launcher
            test.arguments = [resources.appendingPathComponent("TG").path, "--kontur-probe", port]
            test.environment = ["MENUBAR_TG_SECRET": telegramKey]
        } else {
            test.standardOutput = output
            test.environment = ["PATH": "/usr/bin:/bin"]
            test.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            test.arguments = ["-q", "--silent", "--output", "/dev/null", "--write-out", "%{http_code} %{size_download}",
                              "--noproxy", "", "--proxy", "socks5h://127.0.0.1:\(port)",
                              "--connect-timeout", "5", "--max-time", "8", address]
        }
        let (events, exit) = AsyncStream<Int32>.makeStream()
        test.terminationHandler = { process in
            exit.yield(process.terminationStatus)
            exit.finish()
        }
        do {
            try test.run()
            try? output.fileHandleForWriting.close()
        } catch {
            try? output.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            exit.finish()
            return failed(L10n.text("could not start the check", "не удалось запустить проверку"))
        }
        defer {
            if test.isRunning { test.terminate() }
            try? output.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }

        let result = await withTaskGroup(of: Int32?.self) { group in
            group.addTask {
                var iterator = events.makeAsyncIterator()
                return await iterator.next()
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard !Task.isCancelled else { return nil }
        guard let status = result else {
            return failed(L10n.text("check timed out", "истекло время проверки"))
        }
        if telegramKey != nil && status != 0 {
            return failed(L10n.text("the server did not respond", "сервер не ответил"))
        }
        if telegramKey == nil {
            let parts = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: " ")
            let code = parts.first.flatMap { Int($0) } ?? 0
            let bytes = parts.dropFirst().first.flatMap { Int($0) } ?? 0
            let detail: String
            switch status {
            case 0:
                if !expectedCodes.contains(code) {
                    detail = (300..<400).contains(code)
                        ? L10n.text("redirected (HTTP \(code))", "перенаправление (HTTP \(code))")
                        : "HTTP \(code)"
                } else if bytes < minBytes {
                    detail = L10n.text("incomplete response (\(bytes) B)", "неполный ответ (\(bytes) Б)")
                } else {
                    detail = ""
                }
            case 5, 6: detail = L10n.text("could not resolve the address", "не удалось разрешить адрес")
            case 7: detail = L10n.text("could not connect", "не удалось открыть соединение")
            case 28: detail = L10n.text("the server did not respond in time", "сервер не ответил вовремя")
            case 35, 60: detail = L10n.text("TLS error", "ошибка TLS")
            case 52, 56: detail = L10n.text("connection reset by DPI", "соединение сброшено (DPI)")
            case 97: detail = L10n.text("the proxy did not connect", "прокси не открыл соединение")
            default: detail = L10n.text("check failed (code \(status))", "ошибка проверки \(status)")
            }
            if !detail.isEmpty { return failed(detail) }
        }
        let okMessage = L10n.text("\(site): reachable", "\(site): доступен")
        return Result(answered: 1, expected: 1, detail: okMessage, unavailable: [],
                      probes: [Probe(id: site, label: label, ok: true, detail: okMessage)])
    }
}
