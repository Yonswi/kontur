import AppKit
import Foundation
import Security
import ServiceManagement

@main struct ApprovalTests {
    @MainActor static func main() async throws {
        precondition(!SystemSOCKS.authorizationFlags(allowInteraction: false).contains(.interactionAllowed))
        precondition(SystemSOCKS.authorizationFlags(allowInteraction: true).contains(.interactionAllowed))
        try verifyHelperResponse()
        try await verifyNonblockingTransport()
        try await verifyDaemonFallbackToDirect()
        await verifyRouteReconciliation()
        precondition(NetworkAccess.isCanonical(bundle: URL(fileURLWithPath: "/Applications/Kontur.app")))
        precondition(!NetworkAccess.isCanonical(bundle: URL(fileURLWithPath: "/Applications/Kontur 15.app")))
        precondition(!NetworkAccess.isCanonical(bundle: URL(fileURLWithPath: "/tmp/Kontur.app")))
        let control = ProxySwitchButton(frame: NSRect(x: 0, y: 0, width: 40, height: 24))
        for (position, expected): (ProxySwitchPosition, CGFloat) in [(.off, 11), (.waiting, 20), (.on, 29)] {
            control.show(position, failed: false)
            precondition(control.layer?.sublayers?.last?.position.x == expected)
        }
        print("Only /Applications/Kontur.app can register; switch positions 11 / 20 / 29 verified.")
        var state = SMAppService.Status.notRegistered
        var registrations = 0
        var opened = 0

        try await NetworkApproval.complete(openSettings: { opened += 1 }, status: { state },
                                            register: { registrations += 1; state = .requiresApproval },
                                            wait: { state = .enabled })

        precondition(state == .enabled && opened == 1 && registrations == 1)

        try await NetworkApproval.complete(openSettings: { preconditionFailure("Unexpected settings") },
                                            status: { state },
                                            register: { preconditionFailure("Unexpected registration") })

        state = .requiresApproval
        try await NetworkApproval.complete(openSettings: { opened += 1 }, status: { state },
                                            register: { preconditionFailure("Duplicate registration") },
                                            wait: { state = .enabled })
        precondition(opened == 2 && registrations == 1)

        state = .notRegistered
        do {
            try await NetworkApproval.complete(openSettings: { preconditionFailure("Opened after failure") },
                                                status: { state },
                                                register: { throw CocoaError(.fileWriteNoPermission) })
            preconditionFailure("Lost registration error")
        } catch let error as CocoaError {
            precondition(error.code == .fileWriteNoPermission)
        }

        state = .notFound
        do {
            try await NetworkApproval.complete(openSettings: { preconditionFailure("Opened without registration") },
                                                status: { state }, register: {})
            preconditionFailure("Accepted a missing service")
        } catch is NetworkAccess.Failure {}

        state = .requiresApproval
        do {
            try await NetworkApproval.complete(openSettings: {}, status: { state },
                                                register: { preconditionFailure("Duplicate registration") },
                                                wait: {})
            preconditionFailure("Accepted without approval")
        } catch is NetworkAccess.Failure {}

        var launched = false
        let cancelled = Task { @MainActor in
            try await NetworkApproval.complete(openSettings: {}, status: { .requiresApproval },
                                                register: {})
            launched = true
        }
        await Task.yield()
        cancelled.cancel()
        do {
            try await cancelled.value
            preconditionFailure("Started after cancellation")
        } catch is CancellationError {}
        precondition(!launched)
        print("Network approval: first setup, resume, already enabled, cancellation and failure verified")
    }

    @MainActor private static func verifyHelperResponse() throws {
        let channel = Pipe()
        let clock = ContinuousClock()
        try channel.fileHandleForWriting.write(contentsOf: Data("READY\n".utf8))
        let started = clock.now
        try NetworkAccess.expect("READY", from: channel.fileHandleForReading, timeout: .milliseconds(200))
        precondition(started.duration(to: clock.now) < .milliseconds(200))
        try channel.fileHandleForWriting.write(contentsOf: Data("RESTORED\n".utf8))
        try NetworkAccess.expect("RESTORED", from: channel.fileHandleForReading, timeout: .milliseconds(200))

        do {
            try NetworkAccess.expect("READY", from: channel.fileHandleForReading, timeout: .milliseconds(75))
            preconditionFailure("Accepted missing helper response")
        } catch let error as NetworkAccess.Failure {
            precondition(error.localizedDescription == L10n.text("The Kontur network service did not respond", "Сетевая служба Kontur не ответила"))
        }

        try channel.fileHandleForWriting.write(contentsOf: Data("READY".utf8))
        do {
            try NetworkAccess.expect("READY", from: channel.fileHandleForReading, timeout: .milliseconds(75))
            preconditionFailure("Accepted incomplete helper response")
        } catch is NetworkAccess.Failure {}
        print("Network helper protocol: READY/RESTORED with open stdout, silence and partial response")
    }

    @MainActor private static func verifyNonblockingTransport() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let helper = folder.appendingPathComponent("mock-helper")
        try """
        #!/bin/sh
        printf 'READY\n'
        if [ "$1" = 10810 ]; then exit 17; fi
        IFS= read -r _
        /bin/sleep 1
        if [ "$1" = 10809 ]; then
            printf 'FAILED\n'
        else
            printf 'RESTORED\n'
        fi
        """.write(to: helper, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

        let transport = NetworkLeaseTransport()
        try await transport.enable(port: 10808, executable: helper)
        var restored = false
        let restoring = Task {
            try await transport.restore()
            restored = true
        }
        try await Task.sleep(for: .milliseconds(100))
        precondition(!restored, "The helper wait blocked the main actor")
        try await restoring.value

        try await transport.enable(port: 10809, executable: helper)
        do {
            try await transport.restore()
            preconditionFailure("Accepted failed restore")
        } catch is NetworkAccess.Failure {}
        try await transport.enable(port: 10808, executable: helper)
        try await transport.restore()
        let (exits, emitter) = AsyncStream<Void>.makeStream()
        try await transport.enable(port: 10810, executable: helper) {
            emitter.yield(())
            emitter.finish()
        }
        var exit = exits.makeAsyncIterator()
        _ = await exit.next()
        try await transport.enable(port: 10808, executable: helper)
        try await transport.restore()
        print("Network transport: UI stays responsive; failed replies and dead clients are recoverable")
    }

    @MainActor private static func verifyRouteReconciliation() async {
        var active = true
        var waits = 0
        var pending = 0
        let released = await NetworkAccess.waitForRouteRelease(
            active: { active },
            listenerRunning: { true },
            onPending: { pending += 1 },
            pause: {
                waits += 1
                if waits == 5 { active = false }
            })
        precondition(released && waits == 5 && pending == 1)

        let listenerExited = await NetworkAccess.waitForRouteRelease(
            active: { true },
            listenerRunning: { false },
            onPending: { preconditionFailure("There is no live listener to keep") },
            pause: { preconditionFailure("An unavailable listener cannot be held") })
        precondition(!listenerExited)

        active = true
        waits = 0
        pending = 0
        let graceReleased = await NetworkAccess.waitForRouteRelease(
            active: { active },
            listenerRunning: { true },
            onPending: { pending += 1 },
            graceChecks: 6,
            maxWaits: 24,
            pause: {
                waits += 1
                if waits == 2 { active = false }
            })
        precondition(graceReleased && waits == 2 && pending == 0)

        waits = 0
        pending = 0
        let boundedOut = await NetworkAccess.waitForRouteRelease(
            active: { true },
            listenerRunning: { true },
            onPending: { pending += 1 },
            graceChecks: 2,
            maxWaits: 4,
            pause: { waits += 1 })
        precondition(!boundedOut && waits == 4 && pending == 1)
        print("Routing teardown: keep a live listener until macOS releases the route")
    }

    @MainActor private static func verifyDaemonFallbackToDirect() async throws {
        var directCalled = 0
        let okDaemon = try await NetworkAccess.enableWithFallback(
            tryDaemon: {},
            enableDirect: { directCalled += 1 }
        )
        precondition(okDaemon && directCalled == 0)

        let unresponsiveError = NetworkAccess.Failure(L10n.text("The Kontur network service did not respond", "Сетевая служба Kontur не ответила"))
        let fellBack = try await NetworkAccess.enableWithFallback(
            tryDaemon: { throw unresponsiveError },
            enableDirect: { directCalled += 1 }
        )
        precondition(!fellBack && directCalled == 1)

        let semanticError = NetworkAccess.Failure(L10n.text("The active network already has a system proxy", "В активной сети уже настроен системный прокси"))
        do {
            _ = try await NetworkAccess.enableWithFallback(
                tryDaemon: { throw semanticError },
                enableDirect: { directCalled += 1 }
            )
            preconditionFailure("Semantic network error must not fall back to direct mode")
        } catch let error as NetworkAccess.Failure {
            precondition(error.localizedDescription == semanticError.localizedDescription && directCalled == 1)
        }
        print("Network daemon fallback: unresponsive daemon falls back to direct mode, semantic errors surface directly")
    }

}
