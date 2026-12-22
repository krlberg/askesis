// Askesis: the encryption for saved passwords. Only Apple's CryptoKit; nothing home-made.
//
//   vault key     32 random bytes. Encrypts everything. Never written to disk unprotected.
//   items         AES-256-GCM, with a key derived from the vault key (HKDF-SHA256). The account, date and id are
//                 authenticated too, so a file can't be passed off as another account's.
//   this Mac      the vault key is wrapped to a Secure Enclave key that needs Touch ID or the Mac's password
//                 every time (DeviceKey.swift). That file is useless on any other computer.
//   recovery key  160 random bits, shown once, for paper. It wraps the vault key too, for a new Mac.
//
// Compiled into the app and into the small helper `askesis-crypt` (Crypt/main.swift) the engine calls.

import CryptoKit
import Foundation
import Security

struct CryptError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum VaultCrypto {
    static let itemInfo = "askesis-items-v1"
    static let headerInfo = "askesis-header-v1"
    static let recoveryInfo = "askesis-recovery-v1"

    static func random(_ n: Int) throws -> Data {
        var d = Data(count: n)
        let rc = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        guard rc == errSecSuccess else { throw CryptError(message: "This Mac couldn't make a random key.") }
        return d
    }

    static func derive(_ key: Data, _ info: String, salt: Data = Data()) throws -> SymmetricKey {
        guard key.count >= 20 else { throw CryptError(message: "That key is too short.") }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: salt,
                                      info: Data(info.utf8), outputByteCount: 32)
    }

    static func seal(_ data: Data, key: SymmetricKey, aad: String) throws -> Data {
        guard let box = try AES.GCM.seal(data, using: key, authenticating: Data(aad.utf8)).combined else {
            throw CryptError(message: "Couldn't encrypt.")
        }
        return box  // nonce (12) + ciphertext + tag (16)
    }

    static func open(_ data: Data, key: SymmetricKey, aad: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Data(aad.utf8))
    }

    // MARK: the header (askesis-key.json): public, kept with every copy

    /// Proves, to whoever holds the vault key, that the header wasn't changed.
    static func headerMac(_ h: [String: Any], key: Data) throws -> String {
        guard let id = h["vault_id"] as? String, let rev = h["rev"] as? Int,
              let r = h["recovery"] as? [String: Any], let salt = r["salt"] as? String, let ct = r["wrapped"] as? String else {
            throw CryptError(message: "The key file is damaged.")
        }
        let text = ["askesis-key-v1", id, String(rev), salt, ct].joined(separator: "|")
        return Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: try derive(key, headerInfo))).base64EncodedString()
    }

    static func checkHeader(_ h: [String: Any], key: Data) -> Bool {
        guard let mac = h["mac"] as? String, let given = Data(base64Encoded: mac),
              let want = (try? headerMac(h, key: key)).flatMap({ Data(base64Encoded: $0) }), given.count == want.count else { return false }
        return zip(given, want).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// A header that opens with `recovery` (made here), for the vault key.
    static func makeHeader(key: Data, vaultId: String, rev: Int, recovery: String) throws -> [String: Any] {
        let salt = try random(16)
        let wrapped = try seal(key, key: derive(recoveryBytes(recovery), recoveryInfo, salt: salt), aad: "\(recoveryInfo)|\(vaultId)")
        var h: [String: Any] = ["v": 1, "vault_id": vaultId, "rev": rev,
                                "recovery": ["salt": salt.base64EncodedString(), "wrapped": wrapped.base64EncodedString()]]
        h["mac"] = try headerMac(h, key: key)
        return h
    }

    static func recover(_ h: [String: Any], recovery: String) throws -> Data {
        guard let id = h["vault_id"] as? String, let r = h["recovery"] as? [String: Any],
              let salt = (r["salt"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let wrapped = (r["wrapped"] as? String).flatMap({ Data(base64Encoded: $0) }) else {
            throw CryptError(message: "The key file is damaged.")
        }
        let k = try derive(recoveryBytes(recovery), recoveryInfo, salt: salt)
        guard let key = try? open(wrapped, key: k, aad: "\(recoveryInfo)|\(id)"), key.count == 32, checkHeader(h, key: key) else {
            throw CryptError(message: "That recovery key doesn't match. Check each group of letters and numbers.")
        }
        return key
    }

    // MARK: the recovery key: 32 characters, no look-alikes (Crockford's base 32: no I, L, O or U)

    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func newRecoveryKey() throws -> String {
        let chars = try random(20).reduce(into: (bits: 0, n: 0, out: [Character]())) { s, b in
            s.bits = (s.bits << 8) | Int(b); s.n += 8
            while s.n >= 5 { s.n -= 5; s.out.append(alphabet[(s.bits >> s.n) & 31]); s.bits &= (1 << s.n) - 1 }
        }.out
        return stride(from: 0, to: 32, by: 4).map { String(chars[$0..<$0 + 4]) }.joined(separator: "-")
    }

    static func normalize(_ typed: String) -> String {
        String(typed.uppercased().compactMap { c -> Character? in
            let c: Character = c == "O" ? "0" : (c == "I" || c == "L") ? "1" : c
            return alphabet.contains(c) ? c : nil
        })
    }

    static func recoveryBytes(_ typed: String) throws -> Data {
        let s = normalize(typed)
        guard s.count == 32 else { throw CryptError(message: "The recovery key has 32 letters and numbers. This one has \(s.count).") }
        var bits = 0, n = 0, out = Data()
        for c in s {
            bits = (bits << 5) | alphabet.firstIndex(of: c)!; n += 5
            if n >= 8 { n -= 8; out.append(UInt8((bits >> n) & 255)); bits &= (1 << n) - 1 }
        }
        return out
    }
}
