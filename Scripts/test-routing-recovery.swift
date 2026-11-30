import Foundation

@main
struct RoutingRecoveryTests {
    @MainActor static func main() async throws {
        try await recoverAfterRestart()
        try await recoverAfterDisconnect()
        await recoverNewOwnerWithoutOldBackoff()
        await recoverAfterPartialApply()
        print("Routing lease ownership, retry, startup, and partial-apply recovery passed")
    }

    @MainActor private static func recoverAfterRestart() async throws {
        let system = SystemFixture()
        system.hasBackup = true
        system.restoreFailures = 7
        let lease = system.makeLease()
        lease.recoverIfUnowned()
        lease.recoverIfUnowned()
        await drain { !system.hasBackup }

        precondition(system.restoreAttempts == 8)
        precondition(system.delays == [1, 2, 4, 8, 16, 30, 30].map { .seconds($0) })
        precondition(lease.owner == nil)
    }

    @MainActor private static func recoverAfterDisconnect() async throws {
        let system = SystemFixture()
        let lease = system.makeLease()
        let first = UUID()
        let second = UUID()

        precondition(lease.acquire(first, port: 900) != nil)
        precondition(lease.acquire(first, port: 10808) == nil)
        precondition(lease.acquire(second, port: 10809) != nil)
        try lease.release(second)
        precondition(lease.owner == first && system.restoreAttempts == 0)

        system.restoreFailures = 1
        do {
            try lease.release(first)
            preconditionFailure("A failed restoration must stay retryable by its owner")
        } catch is FixtureError {}
        precondition(lease.owner == first && system.hasBackup)

        system.restoreFailures = 1
        lease.disconnect(first)
        precondition(lease.owner == nil)
        await drain { !system.hasBackup }
        precondition(system.restoreAttempts == 3)
        precondition(lease.acquire(second, port: 10809) == nil)
        try lease.release(second)
        precondition(!system.hasBackup && lease.owner == nil)
    }

    @MainActor private static func recoverNewOwnerWithoutOldBackoff() async {
        let system = SystemFixture()
        system.hasBackup = true
        system.restoreFailures = 1
        var waits: [CheckedContinuation<Void, Never>] = []
        let lease = system.makeLease {
            await withCheckedContinuation { waits.append($0) }
        }
        lease.recoverIfUnowned()
        await drain { waits.count == 1 }

        let owner = UUID()
        precondition(lease.acquire(owner, port: 10808) == nil)
        system.restoreFailures = 1
        lease.disconnect(owner)
        await drain { waits.count == 2 }
        precondition(system.restoreAttempts == 3 && system.hasBackup)

        // Waking the canceled first recovery must leave the new retry intact.
        waits.removeFirst().resume()
        for _ in 0..<100 { await Task.yield() }
        lease.recoverIfUnowned()
        for _ in 0..<100 { await Task.yield() }
        precondition(system.restoreAttempts == 3)

        waits.removeFirst().resume()
        await drain { !system.hasBackup }
        precondition(system.restoreAttempts == 4 && lease.owner == nil)
    }

    @MainActor private static func recoverAfterPartialApply() async {
        let system = SystemFixture()
        system.failEnable = true
        system.restoreFailures = 2
        let lease = system.makeLease()
        precondition(lease.acquire(UUID(), port: 10808) != nil)
        precondition(lease.owner == nil && system.hasBackup)
        await drain { !system.hasBackup }
        precondition(system.restoreAttempts == 3)
    }

    @MainActor private static func drain(until complete: () -> Bool) async {
        for _ in 0..<500 where !complete() {
            await Task.yield()
        }
        precondition(complete(), "Recovery task did not finish")
    }
}

private struct FixtureError: Error {}

@MainActor
private final class SystemFixture {
    var hasBackup = false
    var failEnable = false
    var restoreFailures = 0
    var restoreAttempts = 0
    var delays: [Duration] = []

    func makeLease(pause: (() async -> Void)? = nil) -> RoutingLease {
        RoutingLease(hasBackup: { self.hasBackup }, enable: { _ in
            self.hasBackup = true
            if self.failEnable { throw FixtureError() }
        }, restore: {
            self.restoreAttempts += 1
            if self.restoreFailures > 0 {
                self.restoreFailures -= 1
                throw FixtureError()
            }
            self.hasBackup = false
        }, pause: { delay in
            self.delays.append(delay)
            if let pause {
                await pause()
            } else {
                await Task.yield()
            }
        })
    }
}
