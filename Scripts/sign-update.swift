import Foundation
import Security
import CryptoKit
import LocalAuthentication

let service = "local.kontur.publisher.secure-enclave"
let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: service,
    kSecAttrAccount as String: "release-signing-v1",
    kSecAttrSynchronizable as String: false,
]
let auth = LAContext()
auth.localizedReason = "Подписать пакет обновления Kontur для GitHub"
func loadKey(create: Bool) throws -> SecureEnclave.P256.Signing.PrivateKey {
    var found: CFTypeRef?
    var lookup = query
    lookup[kSecReturnData as String] = true
    let status = SecItemCopyMatching(lookup as CFDictionary, &found)
    if status == errSecSuccess, let wrappedReference = found as? Data {
        return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: wrappedReference, authenticationContext: auth)
    }
    guard status == errSecItemNotFound && create else {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    var error: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                      [.privateKeyUsage, .userPresence], &error) else {
        throw error!.takeRetainedValue()
    }
    let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access, authenticationContext: auth)
    var entry = query
    // CryptoKit returns a device-bound encrypted reference. The raw key remains in Secure Enclave.
    entry[kSecValueData as String] = key.dataRepresentation
    entry[kSecAttrLabel as String] = "Kontur GitHub Release Signing (Secure Enclave reference)"
    let added = SecItemAdd(entry as CFDictionary, nil)
    guard added == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(added)) }
    return key
}
do {
    switch Array(CommandLine.arguments.dropFirst()) {
    case ["initialize"], ["public"]:
        let key = try loadKey(create: CommandLine.arguments[1] == "initialize")
        print(key.publicKey.x963Representation.base64EncodedString())
    case let sign where sign.count == 3 && sign[0] == "sign":
        let key = try loadKey(create: false)
        let input = try Data(contentsOf: URL(fileURLWithPath: sign[1]))
        let signature = try key.signature(for: input).derRepresentation
        try signature.write(to: URL(fileURLWithPath: sign[2]), options: .withoutOverwriting)
    default:
        fputs("Usage: sign-update initialize | public | sign manifest.json signature.sig\n", stderr)
        exit(64)
    }
} catch {
    let nserror = error as NSError
    fputs("\(nserror.domain) \(nserror.code): \(nserror.localizedDescription)\n", stderr)
    exit(1)
}
