import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import Security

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
                               arguments: ["--pool-size", "1", "--buf-kb", "128"])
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
    struct Probe: Sendable, Identifiable, Equatable {
        let id: String
        let label: String
        let ok: Bool
        let detail: String
    }

    struct Result: Sendable, Equatable {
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
        guard !Task.isCancelled else { return nil }
        guard let portNum = UInt16(port) else {
            let message = "Telegram: " + L10n.text("the server did not respond", "сервер не ответил")
            return Result(answered: 0, expected: 1, detail: message, unavailable: ["Telegram"],
                          probes: [Probe(id: "Telegram", label: "DC2", ok: false, detail: message)])
        }
        let ok = await Task.detached(priority: .utility) {
            nativeTelegramProbe(port: portNum, hexSecret: key)
        }.value
        guard !Task.isCancelled else { return nil }
        if !ok {
            let message = "Telegram: " + L10n.text("the server did not respond", "сервер не ответил")
            return Result(answered: 0, expected: 1, detail: message, unavailable: ["Telegram"],
                          probes: [Probe(id: "Telegram", label: "DC2", ok: false, detail: message)])
        }
        let okMessage = L10n.text("Telegram: reachable", "Telegram: доступен")
        return Result(answered: 1, expected: 1, detail: okMessage, unavailable: [],
                      probes: [Probe(id: "Telegram", label: "DC2", ok: true, detail: okMessage)])
    }

    private nonisolated static func nativeTelegramProbe(port: UInt16, hexSecret: String) -> Bool {
        guard let secret = decodeHex(hexSecret), secret.count == 16 else { return false }
        let reservedStarts: [[UInt8]] = [
            [0x48, 0x45, 0x41, 0x44], [0x50, 0x4F, 0x53, 0x54],
            [0x47, 0x45, 0x54, 0x20], [0xEE, 0xEE, 0xEE, 0xEE],
            [0xDD, 0xDD, 0xDD, 0xDD], [0x16, 0x03, 0x01, 0x02],
            [0x4F, 0x50, 0x54, 0x49],
        ]
        var header = [UInt8](repeating: 0, count: 64)
        while true {
            guard SecRandomCopyBytes(kSecRandomDefault, header.count, &header) == errSecSuccess else { return false }
            let first4 = Array(header[0..<4])
            let next4 = Array(header[4..<8])
            if header[0] != 0xEF && !reservedStarts.contains(first4) && next4 != [0, 0, 0, 0] {
                break
            }
        }
        let keyIV = Array(header[8..<56])
        let revKeyIV = Array(keyIV.reversed())
        guard let outbound = makeAESCTR(keyIV: keyIV, secret: secret),
              let inbound = makeAESCTR(keyIV: revKeyIV, secret: secret) else { return false }
        defer {
            CCCryptorRelease(outbound)
            CCCryptorRelease(inbound)
        }

        var initPlain = [UInt8]()
        initPlain.reserveCapacity(64)
        initPlain.append(contentsOf: header[0..<56])
        initPlain.append(contentsOf: [0xDD, 0xDD, 0xDD, 0xDD])
        var dc2 = Int16(2).littleEndian
        withUnsafeBytes(of: &dc2) { initPlain.append(contentsOf: $0) }
        initPlain.append(contentsOf: header[62..<64])
        guard let encryptedInit = aesCTRUpdate(outbound, data: initPlain) else { return false }

        var nonce = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, nonce.count, &nonce) == errSecSuccess else { return false }
        var ts = timespec()
        clock_gettime(CLOCK_REALTIME, &ts)
        let msgId = (((UInt64(ts.tv_sec) << 32) | ((UInt64(ts.tv_nsec) << 32) / 1_000_000_000)) & ~UInt64(3)).littleEndian
        var authKeyId = UInt64(0).littleEndian
        var msgLen = UInt32(20).littleEndian
        var reqPQMulti = UInt32(0xBE7E8EF1).littleEndian
        var payload = [UInt8]()
        payload.reserveCapacity(40)
        withUnsafeBytes(of: &authKeyId) { payload.append(contentsOf: $0) }
        var msgIdCopy = msgId
        withUnsafeBytes(of: &msgIdCopy) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &msgLen) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &reqPQMulti) { payload.append(contentsOf: $0) }
        payload.append(contentsOf: nonce)

        var frame = [UInt8]()
        frame.reserveCapacity(4 + payload.count)
        var payloadLen = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &payloadLen) { frame.append(contentsOf: $0) }
        frame.append(contentsOf: payload)
        guard let encryptedFrame = aesCTRUpdate(outbound, data: frame) else { return false }

        var wirePacket = [UInt8]()
        wirePacket.reserveCapacity(64 + encryptedFrame.count)
        wirePacket.append(contentsOf: header[0..<56])
        wirePacket.append(contentsOf: encryptedInit[56..<64])
        wirePacket.append(contentsOf: encryptedFrame)

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var noSIGPIPE: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSIGPIPE, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)

        var addr = sockaddr_in(
            sin_len: UInt8(MemoryLayout<sockaddr_in>.size),
            sin_family: sa_family_t(AF_INET),
            sin_port: port.bigEndian,
            sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")),
            sin_zero: (0, 0, 0, 0, 0, 0, 0, 0)
        )
        let deadline = ContinuousClock.now + .seconds(6)
        let connectResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connectResult != 0 {
            guard errno == EINPROGRESS else { return false }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var err: Int32 = 0
            var errLen = socklen_t(MemoryLayout<Int32>.size)
            guard poll(&pfd, 1, 2000) == 1,
                  getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &errLen) == 0,
                  err == 0 else { return false }
        }
        guard writeAll(fd: fd, bytes: wirePacket, deadline: deadline),
              let rawLen = readExact(fd: fd, count: 4, deadline: deadline),
              let decLen = aesCTRUpdate(inbound, data: rawLen) else { return false }
        let size = UInt32(decLen[0]) | (UInt32(decLen[1]) << 8) | (UInt32(decLen[2]) << 16) | (UInt32(decLen[3]) << 24)
        guard size >= 40 && size <= 4096,
              let rawBody = readExact(fd: fd, count: Int(size), deadline: deadline),
              let response = aesCTRUpdate(inbound, data: rawBody) else { return false }
        guard response[0..<8].allSatisfy({ $0 == 0 }) else { return false }
        var expectedHeader = [UInt8]()
        var resPQ = UInt32(0x05162463).littleEndian
        withUnsafeBytes(of: &resPQ) { expectedHeader.append(contentsOf: $0) }
        expectedHeader.append(contentsOf: nonce)
        return Array(response[20..<40]) == expectedHeader
    }

    private nonisolated static func decodeHex(_ hex: String) -> [UInt8]? {
        let bytes = Array(hex.utf8)
        guard bytes.count % 2 == 0 else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(bytes.count / 2)
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 65...70: return c - 55
            case 97...102: return c - 87
            default: return nil
            }
        }
        for i in stride(from: 0, to: bytes.count, by: 2) {
            guard let hi = nibble(bytes[i]), let lo = nibble(bytes[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
        }
        return out
    }

    private nonisolated static func makeAESCTR(keyIV: [UInt8], secret: [UInt8]) -> CCCryptorRef? {
        var material = [UInt8]()
        material.reserveCapacity(48)
        material.append(contentsOf: keyIV[0..<32])
        material.append(contentsOf: secret)
        let key = Array(SHA256.hash(data: material))
        let iv = Array(keyIV[32..<48])
        var cryptor: CCCryptorRef?
        let status = CCCryptorCreateWithMode(
            CCOperation(kCCEncrypt),
            CCMode(kCCModeCTR),
            CCAlgorithm(kCCAlgorithmAES),
            CCPadding(ccNoPadding),
            iv,
            key,
            key.count,
            nil,
            0,
            0,
            CCModeOptions(kCCModeOptionCTR_BE),
            &cryptor
        )
        return status == kCCSuccess ? cryptor : nil
    }

    private nonisolated static func aesCTRUpdate(_ cryptor: CCCryptorRef, data: [UInt8]) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: data.count)
        var moved = 0
        let status = CCCryptorUpdate(cryptor, data, data.count, &out, out.count, &moved)
        guard status == kCCSuccess, moved == data.count else { return nil }
        return out
    }

    private nonisolated static func remainingMillis(_ deadline: ContinuousClock.Instant) -> Int32 {
        let diff = ContinuousClock.now.duration(to: deadline)
        let ms = diff.components.seconds * 1000 + diff.components.attoseconds / 1_000_000_000_000_000
        return ms > 0 ? Int32(min(ms, 60_000)) : 0
    }

    private nonisolated static func writeAll(fd: Int32, bytes: [UInt8], deadline: ContinuousClock.Instant) -> Bool {
        var offset = 0
        while offset < bytes.count {
            let ms = remainingMillis(deadline)
            if ms <= 0 { return false }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&pfd, 1, ms)
            if ready < 0 {
                if errno == EINTR { continue }
                return false
            }
            if ready == 0 { return false }
            let sent = bytes.withUnsafeBytes { buf in
                Darwin.send(fd, buf.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
            }
            if sent < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return false
            }
            if sent == 0 { return false }
            offset += sent
        }
        return true
    }

    private nonisolated static func readExact(fd: Int32, count: Int, deadline: ContinuousClock.Instant) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: count)
        var received = 0
        while received < count {
            let ms = remainingMillis(deadline)
            if ms <= 0 { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, ms)
            if ready < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if ready == 0 { return nil }
            let n = buffer.withUnsafeMutableBytes { buf in
                Darwin.recv(fd, buf.baseAddress!.advanced(by: received), count - received, 0)
            }
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return nil
            }
            if n == 0 { return nil }
            received += n
        }
        return buffer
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
            if test.isRunning {
                test.terminate()
                let pid = test.processIdentifier
                Task.detached(priority: .utility) {
                    try? await Task.sleep(for: .milliseconds(300))
                    if test.isRunning { kill(pid, SIGKILL) }
                }
            }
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
