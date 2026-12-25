import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// What this phone keeps about the Pi. Everything lives in the Keychain and never leaves this device.
enum Vault {
    private static let service = "com.josecarter.pi5companion"

    static func read(_ name: String) -> Data? {
        var out: CFTypeRef?
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name, kSecReturnData: true]
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
    static func write(_ name: String, _ data: Data?) throws {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
        SecItemDelete(q as CFDictionary)
        guard let data else { return }
        var add = q
        add[kSecValueData] = data
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly // widgets read while the phone is locked
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Trouble.keychain(status) }
    }
    static func text(_ name: String) -> String? { read(name).flatMap { String(data: $0, encoding: .utf8) } }

    // The Pi has two systems, one on a USB drive and one on the microSD card. They answer at the same address, but each keeps its own list of phones.

    /// The id of each system that knows this phone, and the drive it lives on.
    static var systems: [String: String] { read("systems").flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:] }
    static func pass(_ node: String) -> Pass? { read("pass@" + node).flatMap { try? JSONDecoder().decode(Pass.self, from: $0) } }
    static func keep(_ pass: Pass, drive: String?) throws {
        try write("pass@" + pass.node, JSONEncoder().encode(pass))
        try write("systems", JSONEncoder().encode(systems.merging([pass.node: drive ?? ""]) { $1 }))
    }
    static func forget(_ node: String) {
        for k in ["pass@", "control@", "critical@"] { try? write(k + node, nil) }
        try? write("systems", JSONEncoder().encode(systems.filter { $0.key != node }))
    }
}

/// What one system of the Pi gave this phone when they were paired.
struct Pass: Codable, Equatable, Sendable { var node: String, client: String, token: String }

enum Trouble: LocalizedError {
    case keychain(OSStatus), refused(code: String, message: String), notPaired, stranger(String?), cancelled, http(Int), odd(String)
    var errorDescription: String? {
        switch self {
        case .keychain(let s): "The Keychain refused to store the key (\(s))"
        case .refused(_, let message): message
        case .notPaired: "This phone is not paired with the Pi"
        case .stranger(let drive): "The Pi started from \(Snapshot.Node.place(drive)). Open the app to pair with that system"
        case .cancelled: "Cancelled, nothing was sent"
        case .http(let code): "The Pi answered with status \(code)"
        case .odd(let what): what
        }
    }
}

/// Two P-256 keys that cannot be copied out of the phone. The critical one only works right after Face ID or the passcode.
enum Signer {
    enum Level: String { case control, critical }

    /// Makes a fresh key and returns its public half as an X9.63 point.
    static func make(_ level: Level, for node: String) throws -> Data {
        let name = "\(level.rawValue)@\(node)"
        #if targetEnvironment(simulator)
        let key = P256.Signing.PrivateKey()
        try Vault.write(name, key.rawRepresentation)
        return key.publicKey.x963Representation
        #else
        var error: Unmanaged<CFError>?
        let flags: SecAccessControlCreateFlags = level == .critical ? [.privateKeyUsage, .userPresence] : [.privateKeyUsage]
        let when = level == .critical ? kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard let access = SecAccessControlCreateWithFlags(nil, when, flags, &error) else { throw error!.takeRetainedValue() as Error }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        try Vault.write(name, key.dataRepresentation)
        return key.publicKey.x963Representation
        #endif
    }

    /// Off the main actor because Face ID holds the call until the person answers.
    @concurrent static func sign(_ text: String, _ level: Level, for node: String, reason: String) async throws -> Data {
        guard let stored = Vault.read("\(level.rawValue)@\(node)") else { throw Trouble.notPaired }
        #if targetEnvironment(simulator)
        return try P256.Signing.PrivateKey(rawRepresentation: stored).signature(for: Data(text.utf8)).derRepresentation
        #else
        let context = LAContext()
        context.localizedReason = reason
        do {
            return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: stored, authenticationContext: context).signature(for: Data(text.utf8)).derRepresentation
        } catch let e as LAError where [.userCancel, .appCancel, .systemCancel, .userFallback].contains(e.code) { throw Trouble.cancelled }
        #endif
    }
}
