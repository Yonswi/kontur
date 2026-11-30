import Foundation
import ServiceManagement

@MainActor
enum NetworkApproval {
    static func request(status: () -> SMAppService.Status, register: () throws -> Void) throws -> SMAppService.Status {
        switch status() {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        default:
            do { try register() }
            catch {
                let current = status()
                if current == .enabled || current == .requiresApproval { return current }
                throw error
            }
            return status()
        }
    }

    static func complete(openSettings: () -> Void,
                         status: () -> SMAppService.Status,
                         register: () throws -> Void,
                         wait: () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }) async throws {
        try Task.checkCancellation()
        let current = try request(status: status, register: register)
        if current == .enabled { return }
        guard current == .requiresApproval else {
            throw NetworkAccess.Failure(L10n.text("macOS did not register the network service. Select Zapret to try again.", "macOS не зарегистрировала сетевую службу. Нажми на Zapret, чтобы повторить."))
        }
        openSettings()
        for _ in 0..<180 {
            if status() == .enabled { return }
            try await wait()
            try Task.checkCancellation()
        }
        throw NetworkAccess.Failure(L10n.text("Approval was not granted. Select Zapret again to open macOS Settings.", "Разрешение не получено. Нажми ещё раз, чтобы открыть настройки macOS."))
    }
}
