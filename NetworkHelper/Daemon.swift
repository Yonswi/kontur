import Foundation
import SystemConfiguration

@MainActor
final class RoutingLease {
    private(set) var owner: UUID?
    private var recovery: (id: UUID, task: Task<Void, Never>)?
    private let hasBackup: () -> Bool
    private let enable: (Int) throws -> Void
    private let restore: () throws -> Void
    private let pause: (Duration) async -> Void

    init(hasBackup: @escaping () -> Bool = { SystemSOCKS.hasBackup },
         enable: @escaping (Int) throws -> Void = { try SystemSOCKS.enable(port: $0) },
         restore: @escaping () throws -> Void = { try SystemSOCKS.restore() },
         pause: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.hasBackup = hasBackup
        self.enable = enable
        self.restore = restore
        self.pause = pause
    }

    func acquire(_ id: UUID, port: Int, isCancelled: () -> Bool = { false }) -> String? {
        guard (1024...65535).contains(port) else { return "Недопустимый порт SOCKS5" }
        guard owner == nil else { return "Системный прокси уже управляется другой копией Контура" }
        do {
            if hasBackup() { try restore() }
            guard !isCancelled() else { return "Network client disconnected" }
            try enable(port)
            if isCancelled() {
                try? restore()
                recoverIfUnowned()
                return "Network client disconnected"
            }
            owner = id
            recovery?.task.cancel()
            recovery = nil
            return nil
        } catch {
            recoverIfUnowned()
            return error.localizedDescription
        }
    }

    func release(_ id: UUID) throws {
        guard owner == id else { return }
        try restore()
        owner = nil
    }

    func disconnect(_ id: UUID) {
        guard owner == id else { return }
        owner = nil
        recoverIfUnowned()
    }

    func recoverIfUnowned() {
        guard recovery == nil, owner == nil, hasBackup() else { return }
        let recoveryID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if recovery?.id == recoveryID { recovery = nil }
            }
            var delay = 1
            while !Task.isCancelled && owner == nil && hasBackup() {
                do {
                    try restore()
                    return
                } catch {
                    await pause(.seconds(delay))
                    delay = min(delay * 2, 30)
                }
            }
        }
        recovery = (recoveryID, task)
    }
}

private let routingWorkQueue = DispatchQueue(label: "local.kontur.network.work", qos: .userInitiated)

private struct XPCReplyBox: @unchecked Sendable {
    let call: (String?) -> Void
}

final class RoutingSession: NSObject, KonturNetworkService, @unchecked Sendable {
    private let id = UUID()
    private let lease: RoutingLease
    private let lock = NSLock()
    private var invalidated = false

    init(lease: RoutingLease) {
        self.lease = lease
    }

    private var isInvalidated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return invalidated
    }

    func enable(_ port: Int, reply: @escaping (String?) -> Void) {
        let replyBox = XPCReplyBox(call: reply)
        routingWorkQueue.async { [self] in
            guard !isInvalidated else {
                replyBox.call("Network client disconnected")
                return
            }
            let problem: String? = DispatchQueue.main.sync {
                guard !self.isInvalidated else { return "Network client disconnected" }
                return lease.acquire(id, port: port, isCancelled: { self.isInvalidated })
            }
            replyBox.call(problem)
        }
    }

    func restore(reply: @escaping (String?) -> Void) {
        let replyBox = XPCReplyBox(call: reply)
        routingWorkQueue.async { [self] in
            let problem: String? = DispatchQueue.main.sync {
                do {
                    try lease.release(id)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
            replyBox.call(problem)
        }
    }

    func invalidate() {
        lock.lock()
        invalidated = true
        lock.unlock()
        routingWorkQueue.async { [self] in
            DispatchQueue.main.sync {
                lease.disconnect(id)
            }
        }
    }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let lease: RoutingLease

    init(lease: RoutingLease) {
        self.lease = lease
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        var consoleUID: uid_t = 0
        guard SCDynamicStoreCopyConsoleUser(nil, &consoleUID, nil) != nil, consoleUID != 0,
              connection.effectiveUserIdentifier == consoleUID else { return false }
        let session = RoutingSession(lease: lease)
        connection.exportedInterface = NSXPCInterface(with: KonturNetworkService.self)
        connection.exportedObject = session
        connection.invalidationHandler = {
            session.invalidate()
        }
        connection.resume()
        return true
    }
}

#if !NETWORK_TEST
@main struct NetworkDaemon {
    @MainActor static func main() {
        guard geteuid() == 0, CommandLine.arguments.count == 2 else { exit(77) }
        let hash = CommandLine.arguments[1]
        guard hash.count == 40, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { exit(78) }
        let safeRestore: () throws -> Void = {
            if SystemSOCKS.backupStatus == .corrupted {
                try SystemSOCKS.forceResetStaleBackup()
            } else {
                try SystemSOCKS.restore()
            }
        }
        let lease = RoutingLease(restore: safeRestore)
        lease.recoverIfUnowned()

        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: routingWorkQueue)
        termination.setEventHandler {
            do {
                try safeRestore()
                exit(0)
            } catch {
                exit(1)
            }
        }
        termination.resume()

        let listener = NSXPCListener(machServiceName: konturNetworkServiceName)
        listener.setConnectionCodeSigningRequirement("cdhash H\"\(hash)\"")
        let delegate = ListenerDelegate(lease: lease)
        listener.delegate = delegate
        listener.resume()
        withExtendedLifetime((listener, delegate, termination)) { RunLoop.main.run() }
    }
}
#endif
