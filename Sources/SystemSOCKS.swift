import Darwin
import Foundation
import Security
import SystemConfiguration

private final class AuthState: @unchecked Sendable {
    private let lock = NSLock()
    private var ref: AuthorizationRef?

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        if let existing = ref {
            AuthorizationFree(existing, [])
            ref = nil
        }
    }

    func withAuthorization<T>(allowInteraction: Bool, forceRefresh: Bool, body: (AuthorizationRef) throws -> T) throws -> (result: T, usedCached: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if forceRefresh, let existing = ref {
            AuthorizationFree(existing, [])
            ref = nil
        }
        let hadCached = ref != nil
        var authorization = ref
        if authorization == nil {
            guard AuthorizationCreate(nil, nil, [], &authorization) == errAuthorizationSuccess else {
                throw SystemSOCKS.AuthorizationRequired()
            }
        }
        guard let authorization else { throw SystemSOCKS.AuthorizationRequired() }
        let status: OSStatus = "system.services.systemconfiguration.network".withCString { name in
            var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { pointer in
                var rights = AuthorizationRights(count: 1, items: pointer)
                return AuthorizationCopyRights(authorization, &rights, nil,
                                               SystemSOCKS.authorizationFlags(allowInteraction: allowInteraction), nil)
            }
        }
        if status == errAuthorizationCanceled {
            if ref == nil { AuthorizationFree(authorization, []) }
            throw SystemSOCKS.Failure("Authorization was canceled", "Авторизация отменена")
        }
        guard status == errAuthorizationSuccess else {
            if ref == nil { AuthorizationFree(authorization, []) }
            throw SystemSOCKS.AuthorizationRequired()
        }
        ref = authorization
        return (try body(authorization), hadCached)
    }
}

enum SystemSOCKS {
    struct AuthorizationRequired: LocalizedError {
        var errorDescription: String? {
            L10n.text("Confirm network access to change the system proxy",
                      "Подтверди сетевой доступ для изменения системного прокси")
        }
    }

    static func authorizationFlags(allowInteraction: Bool) -> AuthorizationFlags {
        var flags: AuthorizationFlags = [.extendRights, .preAuthorize]
        if allowInteraction { flags.insert(.interactionAllowed) }
        return flags
    }

    enum BackupStatus: Equatable, Sendable {
        case none, valid(service: String, port: Int), corrupted
    }

    struct ConflictingProxyInfo: Equatable, Sendable {
        let serviceID: String
        let activeKinds: [String]
        var summary: String { activeKinds.joined(separator: ", ") }
    }

    private static let backupKey = "zapret.systemSOCKS.backup"
    private static let enabled = kSCPropNetProxiesSOCKSEnable as String
    private static let host = kSCPropNetProxiesSOCKSProxy as String
    private static let portKey = kSCPropNetProxiesSOCKSPort as String
    private static let keys = [enabled, host, portKey]
    private static let authState = AuthState()
    private static var defaults: UserDefaults {
        geteuid() == 0 ? (UserDefaults(suiteName: "local.kontur.network") ?? .standard) : .standard
    }

    static var hasBackup: Bool { defaults.dictionary(forKey: backupKey) != nil }

    static func clearUserBackupRecord() {
        UserDefaults.standard.removeObject(forKey: backupKey)
        UserDefaults.standard.synchronize()
    }

    static var backupStatus: BackupStatus {
        guard let backup = defaults.dictionary(forKey: backupKey) else { return .none }
        guard let service = backup["service"] as? String, !service.isEmpty,
              let port = backup["port"] as? Int, (1024...65535).contains(port),
              backup["previous"] as? [String: Any] != nil else {
            return .corrupted
        }
        return .valid(service: service, port: port)
    }

    static func resetAuthorization() {
        authState.reset()
    }

    static func isActive(port: Int) -> Bool {
        guard let settings = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return false }
        return (settings[enabled] as? NSNumber)?.boolValue == true
            && settings[host] as? String == "127.0.0.1"
            && settings[portKey] as? Int == port
    }

    static func isConfiguredInPreferences(port: Int, services: [String] = []) -> Bool {
        guard let prefs = SCPreferencesCreate(nil, "Kontur" as CFString, nil) else { return false }
        SCPreferencesSynchronize(prefs)
        var serviceIDs = services.isEmpty ? primaryNetworkServiceIDs() : services
        if serviceIDs.isEmpty, case .valid(let savedService, _) = backupStatus {
            serviceIDs = [savedService]
        }
        for serviceID in serviceIDs {
            guard let service = SCNetworkServiceCopy(prefs, serviceID as CFString),
                  let proxies = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies),
                  let settings = SCNetworkProtocolGetConfiguration(proxies) as? [String: Any] else { continue }
            if (settings[enabled] as? NSNumber)?.boolValue == true
                && settings[host] as? String == "127.0.0.1"
                && settings[portKey] as? Int == port {
                return true
            }
        }
        return false
    }

    static func enable(port: Int, allowInteraction: Bool = false) throws {
        guard !hasBackup else { throw Failure("Previous network settings have not been restored", "Прежние настройки сети ещё не восстановлены") }
        let services = primaryServices()
        guard let service = services.first else { throw Failure("No active macOS network service", "Нет активной сетевой службы macOS") }
        var wroteBackup = false
        do {
            try update(service, allowInteraction: allowInteraction) { settings in
                let otherConflicting = ["HTTPEnable", "HTTPSEnable", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"]
                let hasOtherProxy = otherConflicting.contains(where: { (settings[$0] as? NSNumber)?.boolValue == true })
                let socksOn = (settings[enabled] as? NSNumber)?.boolValue == true
                let isOwnLoopback = socksOn
                    && settings[host] as? String == "127.0.0.1"
                    && settings[portKey] as? Int == port
                guard !hasOtherProxy && (!socksOn || isOwnLoopback) else {
                    throw Failure("The active network already has a system proxy", "В активной сети уже настроен системный прокси")
                }
                var previous: [String: Any] = [:]
                if isOwnLoopback {
                    // Adopt a leftover Kontur loopback SOCKS5 entry so restoring cleanly disables it.
                    previous[enabled] = 0
                } else {
                    for key in keys { previous[key] = settings[key] }
                }
                if !wroteBackup {
                    defaults.set(["service": service, "port": port, "previous": previous], forKey: backupKey)
                    guard defaults.synchronize() else {
                        defaults.removeObject(forKey: backupKey)
                        throw Failure("Could not save previous network settings", "Не удалось сохранить прежние настройки сети")
                    }
                    wroteBackup = true
                }
                settings[enabled] = 1
                settings[host] = "127.0.0.1"
                settings[portKey] = port
                return true
            }
        } catch let error as Failure {
            if wroteBackup && !isConfiguredInPreferences(port: port, services: [service]) {
                defaults.removeObject(forKey: backupKey)
                defaults.synchronize()
            }
            if isVPNPrimary() && error.errorDescription == Failure("Could not find proxy settings for the selected network", "Не найдены настройки прокси выбранной сети").errorDescription {
                throw Failure("A VPN is active — disconnect it before enabling Zapret", "Активен VPN — отключи его перед запуском Zapret")
            }
            throw error
        } catch {
            if wroteBackup && !isConfiguredInPreferences(port: port, services: [service]) {
                defaults.removeObject(forKey: backupKey)
                defaults.synchronize()
            }
            throw error
        }
    }

    static func restore(allowInteraction: Bool = false) throws {
        guard let backup = defaults.dictionary(forKey: backupKey) else { return }
        guard let service = backup["service"] as? String, !service.isEmpty,
              let port = backup["port"] as? Int, (1024...65535).contains(port),
              let previous = backup["previous"] as? [String: Any] else {
            throw Failure("The saved network settings are invalid", "Сохранённые настройки сети повреждены")
        }
        try update(service, allowRemovedService: true, allowInteraction: allowInteraction, retryApply: {
            isActive(port: port) && primaryServices().contains(service)
        }) { settings in
            guard (settings[enabled] as? NSNumber)?.boolValue == true,
                  settings[host] as? String == "127.0.0.1",
                  settings[portKey] as? Int == port else { return false }
            for key in keys { settings[key] = previous[key] }
            return true
        }
        defaults.removeObject(forKey: backupKey)
        defaults.synchronize()
    }

    private static func primaryServices() -> [String] {
        ["IPv4", "IPv6"].compactMap { family in
            let key = "State:/Network/Global/" + family
            return (SCDynamicStoreCopyValue(nil, key as CFString) as? [String: Any])?["PrimaryService"] as? String
        }
    }

    static func primaryNetworkServiceIDs() -> [String] {
        var seen = Set<String>()
        return primaryServices().filter { seen.insert($0).inserted }
    }

    static func primaryVPNRoute() -> (interface: String, serviceID: String?)? {
        for family in ["IPv4", "IPv6"] {
            let key = "State:/Network/Global/" + family
            guard let global = SCDynamicStoreCopyValue(nil, key as CFString) as? [String: Any],
                  let iface = global["PrimaryInterface"] as? String else { continue }
            if iface.hasPrefix("utun") || iface.hasPrefix("ppp") || iface.hasPrefix("ipsec") {
                guard let service = global["PrimaryService"] as? String else { return (iface, nil) }
                if SCDynamicStoreCopyValue(nil, "Setup:/Network/Service/\(service)/Interface" as CFString) == nil {
                    return (iface, service)
                }
                if let svcIP = SCDynamicStoreCopyValue(nil, "State:/Network/Service/\(service)/\(family)" as CFString) as? [String: Any],
                   (svcIP["OverridePrimary"] as? NSNumber)?.boolValue == true {
                    return (iface, service)
                }
            }
        }
        return nil
    }

    static func primaryVPNInterface() -> String? {
        primaryVPNRoute()?.interface
    }

    static func isVPNPrimary() -> Bool {
        primaryVPNInterface() != nil
    }

    static func detectConflictingProxies(ignoringLoopbackPort: Int? = nil) -> ConflictingProxyInfo? {
        let services = primaryNetworkServiceIDs()
        var readFromPreferences = false
        if let prefs = SCPreferencesCreate(nil, "Kontur" as CFString, nil) {
            SCPreferencesSynchronize(prefs)
            for serviceID in services {
                guard let service = SCNetworkServiceCopy(prefs, serviceID as CFString),
                      let proxies = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies),
                      let settings = SCNetworkProtocolGetConfiguration(proxies) as? [String: Any] else { continue }
                readFromPreferences = true
                let kinds = activeProxyDescriptions(in: settings, ignoringLoopbackPort: ignoringLoopbackPort)
                if !kinds.isEmpty {
                    return ConflictingProxyInfo(serviceID: serviceID, activeKinds: kinds)
                }
            }
        }
        if !readFromPreferences, let dynamic = SCDynamicStoreCopyProxies(nil) as? [String: Any] {
            let kinds = activeProxyDescriptions(in: dynamic, ignoringLoopbackPort: ignoringLoopbackPort)
            if !kinds.isEmpty {
                return ConflictingProxyInfo(serviceID: services.first ?? "", activeKinds: kinds)
            }
        }
        return nil
    }

    final class ProxyRouteObserver: @unchecked Sendable {
        private var store: SCDynamicStore?
        private let queue = DispatchQueue(label: "local.kontur.proxy-observer", qos: .utility)
        private let queueKey = DispatchSpecificKey<UInt8>()
        private let lock = NSLock()
        private var handler: (@Sendable () -> Void)?

        init(onChange: @escaping @Sendable () -> Void) {
            self.handler = onChange
            queue.setSpecific(key: queueKey, value: 1)
            var context = SCDynamicStoreContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )
            let store = SCDynamicStoreCreate(nil, "KonturProxyObserver" as CFString, { _, _, info in
                guard let info else { return }
                let observer = Unmanaged<ProxyRouteObserver>.fromOpaque(info).takeUnretainedValue()
                observer.fire()
            }, &context)
            self.store = store
            if let store {
                let keys = [
                    "State:/Network/Global/Proxies",
                    "State:/Network/Global/IPv4",
                    "State:/Network/Global/IPv6",
                ] as CFArray
                SCDynamicStoreSetNotificationKeys(store, keys, nil)
                SCDynamicStoreSetDispatchQueue(store, queue)
            }
        }

        private func fire() {
            lock.lock()
            let callback = handler
            lock.unlock()
            callback?()
        }

        func invalidate() {
            lock.lock()
            handler = nil
            lock.unlock()
            if let store {
                SCDynamicStoreSetNotificationKeys(store, nil, nil)
                SCDynamicStoreSetDispatchQueue(store, nil)
            }
            if DispatchQueue.getSpecific(key: queueKey) == nil {
                queue.sync {}
            }
        }

        deinit {
            invalidate()
        }
    }

    static func clearConflictingProxies(allowInteraction: Bool = false) throws {
        let services = primaryNetworkServiceIDs()
        guard !services.isEmpty else {
            throw Failure("No active macOS network service", "Нет активной сетевой службы macOS")
        }
        if isVPNPrimary() {
            throw Failure("A VPN is active — disconnect it before enabling Zapret", "Активен VPN — отключи его перед запуском Zapret")
        }
        let proxyFlags = [enabled, "HTTPEnable", "HTTPSEnable", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"]
        let proxyValueKeys = [host, portKey, "HTTPProxy", "HTTPPort", "HTTPSProxy", "HTTPSPort", "ProxyAutoConfigURLString"]
        for service in services {
            try update(service, allowInteraction: allowInteraction) { settings in
                let dirty = proxyFlags.contains { (settings[$0] as? NSNumber)?.boolValue == true }
                    || proxyValueKeys.contains { settings[$0] != nil }
                guard dirty else { return false }
                for flag in proxyFlags { settings[flag] = 0 }
                for key in proxyValueKeys { settings.removeValue(forKey: key) }
                return true
            }
        }
        if hasBackup {
            defaults.removeObject(forKey: backupKey)
            defaults.synchronize()
        }
    }

    static func forceResetStaleBackup(ports: Set<Int> = [], services: [String] = [], allowInteraction: Bool = false) throws {
        if case .valid = backupStatus {
            do {
                try restore(allowInteraction: allowInteraction)
                return
            } catch let error as Failure {
                let canceled = Failure("Authorization was canceled", "Авторизация отменена").errorDescription
                if error.errorDescription == canceled { throw error }
            }
        }
        if !ports.isEmpty {
            var seen = Set<String>()
            let targets = (primaryNetworkServiceIDs() + services).filter { !$0.isEmpty && seen.insert($0).inserted }
            for service in targets {
                try update(service, allowRemovedService: true, allowInteraction: allowInteraction) { settings in
                    guard (settings[enabled] as? NSNumber)?.boolValue == true,
                          settings[host] as? String == "127.0.0.1",
                          let currentPort = settings[portKey] as? Int,
                          ports.contains(currentPort) else { return false }
                    for key in keys { settings[key] = nil }
                    return true
                }
            }
        }
        defaults.removeObject(forKey: backupKey)
        defaults.synchronize()
    }

    private static func activeProxyDescriptions(in settings: [String: Any], ignoringLoopbackPort: Int?) -> [String] {
        var kinds: [String] = []
        if (settings[enabled] as? NSNumber)?.boolValue == true {
            let sHost = settings[host] as? String ?? ""
            let sPort = settings[portKey] as? Int
            let isOwnLoopback = ignoringLoopbackPort != nil && sHost == "127.0.0.1" && sPort == ignoringLoopbackPort
            if !isOwnLoopback {
                if !sHost.isEmpty, let sPort {
                    kinds.append("SOCKS5 \(sHost):\(sPort)")
                } else {
                    kinds.append("SOCKS5")
                }
            }
        }
        if (settings["HTTPEnable"] as? NSNumber)?.boolValue == true {
            let hHost = settings["HTTPProxy"] as? String ?? ""
            let hPort = settings["HTTPPort"] as? Int
            kinds.append(!hHost.isEmpty && hPort != nil ? "HTTP \(hHost):\(hPort!)" : "HTTP")
        }
        if (settings["HTTPSEnable"] as? NSNumber)?.boolValue == true {
            let sHost = settings["HTTPSProxy"] as? String ?? ""
            let sPort = settings["HTTPSPort"] as? Int
            kinds.append(!sHost.isEmpty && sPort != nil ? "HTTPS \(sHost):\(sPort!)" : "HTTPS")
        }
        if (settings["ProxyAutoConfigEnable"] as? NSNumber)?.boolValue == true {
            kinds.append("PAC")
        }
        if (settings["ProxyAutoDiscoveryEnable"] as? NSNumber)?.boolValue == true {
            kinds.append(L10n.text("Auto Discovery", "Автообнаружение"))
        }
        return kinds
    }

    private static func update(_ serviceID: String, allowRemovedService: Bool = false,
                               allowInteraction: Bool = false,
                               retryApply: () -> Bool = { false },
                               change: (inout [String: Any]) throws -> Bool) throws {
        var forceRefresh = false
        var retryWithInteraction = false
        for attempt in 0..<2 {
            let needsRetry: Bool
            if geteuid() == 0 {
                needsRetry = try applyPreferencesUpdate(
                    SCPreferencesCreate(nil, "Kontur" as CFString, nil),
                    serviceID: serviceID,
                    allowRemovedService: allowRemovedService,
                    attempt: attempt,
                    retryApply: retryApply,
                    change: change
                )
            } else {
                let canInteract = attempt == 0 ? allowInteraction : (allowInteraction && retryWithInteraction)
                let outcome = try authState.withAuthorization(allowInteraction: canInteract,
                                                              forceRefresh: forceRefresh) { auth in
                    try applyPreferencesUpdate(
                        SCPreferencesCreateWithAuthorization(nil, "Kontur" as CFString, nil, auth),
                        serviceID: serviceID,
                        allowRemovedService: allowRemovedService,
                        attempt: attempt,
                        retryApply: retryApply,
                        change: change
                    )
                }
                needsRetry = outcome.result
                retryWithInteraction = outcome.usedCached
            }
            if needsRetry {
                forceRefresh = true
                continue
            }
            return
        }
    }

    private static func applyPreferencesUpdate(
        _ preferences: SCPreferences?,
        serviceID: String,
        allowRemovedService: Bool,
        attempt: Int,
        retryApply: () -> Bool,
        change: (inout [String: Any]) throws -> Bool
    ) throws -> Bool {
        guard let prefs = preferences else {
            throw Failure("Could not open macOS network settings", "Не удалось открыть настройки сети macOS")
        }
        guard SCPreferencesLock(prefs, true) else {
            if geteuid() != 0 && attempt == 0 && SCError() == kSCStatusAccessError {
                return true
            }
            throw Failure("Could not open macOS network settings", "Не удалось открыть настройки сети macOS")
        }
        defer { SCPreferencesUnlock(prefs) }
        SCPreferencesSynchronize(prefs)
        guard let service = SCNetworkServiceCopy(prefs, serviceID as CFString) else {
            if allowRemovedService, let services = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService],
               !services.contains(where: { SCNetworkServiceGetServiceID($0) as String? == serviceID }) {
                return false
            }
            throw Failure("Could not find proxy settings for the selected network", "Не найдены настройки прокси выбранной сети")
        }
        guard let proxies = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies) else {
            throw Failure("Could not find proxy settings for the selected network", "Не найдены настройки прокси выбранной сети")
        }
        var settings = SCNetworkProtocolGetConfiguration(proxies) as? [String: Any] ?? [:]
        guard try change(&settings) else {
            if retryApply() && !SCPreferencesApplyChanges(prefs) {
                if geteuid() != 0 && attempt == 0 && SCError() == kSCStatusAccessError {
                    return true
                }
                throw Failure("Could not apply the network settings", "Не удалось применить настройки сети")
            }
            return false
        }
        guard SCNetworkProtocolSetConfiguration(proxies, settings as CFDictionary) else {
            throw Failure("macOS did not apply the proxy settings", "macOS не применила настройки прокси")
        }
        guard SCPreferencesCommitChanges(prefs) else {
            if geteuid() != 0 && attempt == 0 && SCError() == kSCStatusAccessError {
                return true
            }
            throw Failure("macOS did not apply the proxy settings", "macOS не применила настройки прокси")
        }
        guard SCPreferencesApplyChanges(prefs) else {
            if geteuid() != 0 && attempt == 0 && SCError() == kSCStatusAccessError {
                return true
            }
            throw Failure("macOS did not apply the proxy settings", "macOS не применила настройки прокси")
        }
        return false
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ english: String, _ russian: String) {
            // Keep responses from installed versions compatible with the app's pipe reader.
            errorDescription = geteuid() == 0 ? russian : L10n.text(english, russian)
        }
    }
}
