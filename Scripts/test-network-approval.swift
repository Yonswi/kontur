import AppKit
import Foundation
import Security
import ServiceManagement

@main struct ApprovalTests {
    @MainActor static func main() async throws {
        precondition(!SystemSOCKS.authorizationFlags(allowInteraction: false).contains(.interactionAllowed))
        precondition(SystemSOCKS.authorizationFlags(allowInteraction: true).contains(.interactionAllowed))
        let pin = String(repeating: "a", count: 40)
        let data = Data(NetworkAccess.daemonPlist(cdhash: pin).utf8)
        let config = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        precondition(NetworkAccess.daemonLabel != konturNetworkServiceName)
        precondition(NetworkAccess.installedPlistURL.lastPathComponent == NetworkAccess.daemonLabel + ".plist")
        precondition(config["Label"] as? String == NetworkAccess.daemonLabel)
        precondition(config["MachServices"] as? [String: Bool] == [konturNetworkServiceName: true])
        precondition(config["RunAtLoad"] as? Bool == true)
        precondition(config["ProgramArguments"] as? [String] == [NetworkAccess.installedDaemonURL.path, pin])
        let installScript = NetworkAccess.installHelperScript(
            daemonSource: "/Applications/Kontur.app/Contents/Helpers/KonturNetworkDaemon",
            daemonDest: NetworkAccess.installedDaemonURL.path,
            plistDest: NetworkAccess.installedPlistURL.path,
            expectedSHA: String(repeating: "b", count: 64),
            plistContent: NetworkAccess.daemonPlist(cdhash: pin)
        )
        precondition(installScript.contains("/bin/cp -X "))
        precondition(installScript.contains("/usr/bin/xattr -d com.apple.quarantine"))
        precondition(installScript.contains("/bin/launchctl enable system/\(NetworkAccess.daemonLabel)"))
        precondition(installScript.contains("/bin/launchctl bootout system/\(NetworkAccess.daemonLabel) 2>/dev/null || true"))
        precondition(installScript.contains("[ ! -f \"$legacy\" ]"))
        precondition(installScript.contains("/usr/bin/base64 -d"))
        let syntaxCheck = Process()
        syntaxCheck.executableURL = URL(fileURLWithPath: "/bin/sh")
        syntaxCheck.arguments = ["-n", "-c", installScript]
        try syntaxCheck.run()
        syntaxCheck.waitUntilExit()
        precondition(syntaxCheck.terminationStatus == 0)
        NetworkAccess.markDaemonUnavailable()
        precondition(NetworkAccess.daemonBrokenForBuild)
        NetworkAccess.resetDaemonFallback()
        precondition(!NetworkAccess.daemonBrokenForBuild)
        verifyHelperErrorLocalization()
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
        control.isEnabled = false
        precondition((control.layer?.opacity ?? 1.0) < 0.5)
        control.isEnabled = true
        precondition((control.layer?.opacity ?? 0.0) > 0.99)
        print("Only /Applications/Kontur.app can register; switch positions 11 / 20 / 29 and disabled opacity verified.")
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

    @MainActor private static func verifyHelperErrorLocalization() {
        let translated = NetworkAccess.localizedHelperError("Сетевая служба недоступна")
        precondition(translated == L10n.text("The network service is unavailable", "Сетевая служба недоступна"))
        precondition(NetworkAccess.isDaemonInfrastructureFailure(NetworkAccess.Failure(translated)))
        let unknown = NetworkAccess.localizedHelperError("unexpected")
        precondition(NetworkAccess.isDaemonInfrastructureFailure(NetworkAccess.Failure(unknown)))
        print("Network helper error localization and infrastructure classification verified")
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
