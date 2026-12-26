// Askesis: how this Mac opens the vault key. A private key is made inside the Secure Enclave and can't leave it.
// Using it takes Touch ID or the Mac's password every single time. macOS checks that, not this app, also when the
// Touch ID sign is in Askesis's own window (Apple's LAAuthenticationView).
// What's stored (device-key.json) is the vault key encrypted to it, useless on any other computer.

import CryptoKit
import Foundation
import LocalAuthentication

enum DeviceKey {
    private static let info = "askesis-device-v1"

    /// What using the key takes.
    static func access() throws -> SecAccessControl {
        var flags: SecAccessControlCreateFlags = [.privateKeyUsage]
        if !isDemo { flags.insert(.userPresence) }  // the demo, on throwaway vaults, can't press a finger
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, nil) else {
            throw CryptError(message: "Set a password for this Mac first, then try again.")
        }
        return access
    }

    static func make(for key: Data, vaultId: String) throws -> [String: Any] {
        guard SecureEnclave.isAvailable else { throw CryptError(message: "This Mac has no Secure Enclave. Use the recovery key to unlock.") }
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access())
        let once = P256.KeyAgreement.PrivateKey()
        let k = try wrapKey(once.sharedSecretFromKeyAgreement(with: enclave.publicKey), once.publicKey, vaultId)
        return ["v": 1, "vault_id": vaultId, "enclave": enclave.dataRepresentation.base64EncodedString(),
                "once": once.publicKey.x963Representation.base64EncodedString(),
                "wrapped": try VaultCrypto.seal(key, key: k, aad: "\(info)|\(vaultId)").base64EncodedString()]
    }

    /// Asks for Touch ID or the password, unless `context` already has it. Call off the main thread.
    static func open(_ d: [String: Any], context: LAContext) throws -> Data {
        guard let id = d["vault_id"] as? String,
              let blob = (d["enclave"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let once = (d["once"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let wrapped = (d["wrapped"] as? String).flatMap({ Data(base64Encoded: $0) }) else {
            throw CryptError(message: "This Mac's key file is damaged. Use your recovery key.")
        }
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob, authenticationContext: context)
        let pub = try P256.KeyAgreement.PublicKey(x963Representation: once)
        let k = try wrapKey(enclave.sharedSecretFromKeyAgreement(with: pub), pub, id)
        return try VaultCrypto.open(wrapped, key: k, aad: "\(info)|\(id)")
    }

    private static func wrapKey(_ s: SharedSecret, _ once: P256.KeyAgreement.PublicKey, _ id: String) -> SymmetricKey {
        s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: once.x963Representation, sharedInfo: Data("\(info)|\(id)".utf8), outputByteCount: 32)
    }
}
