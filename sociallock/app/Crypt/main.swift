// askesis-crypt: encrypts and decrypts saved passwords for the Askesis engine.
// Keys and passwords come in on stdin and go out on stdout, never on the command line.
//
//   askesis-crypt                  one JSON request on stdin, one JSON reply on stdout (used by the engine)
//   askesis-crypt recover FOLDER   asks for your recovery key and prints the passwords saved in FOLDER,
//                                  for when there's no Askesis at all. Runs without a network.

import Foundation

func fail(_ s: String) -> Never {
    FileHandle.standardError.write(Data((s + "\n").utf8))
    exit(1)
}

func folderItems(_ dir: URL) throws -> [[String: Any]] {
    try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "askesis" }
        .compactMap { try? JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as? [String: Any] }
}

func aad(_ i: [String: Any]) -> String? {
    guard let v = i["vault_id"] as? String, let id = i["id"] as? String, let a = i["account"] as? String,
          let c = i["created"] as? Int else { return nil }
    return "askesis-item-v1|\(v)|\(id)|\(a)|\(c)"
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "recover" {
    let dir = URL(fileURLWithPath: CommandLine.arguments[2])
    do {
        let headers = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("askesis-key") && $0.pathExtension == "json" }
            .compactMap { try? JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as? [String: Any] }
        guard !headers.isEmpty else { fail("There's no usable askesis-key.json in that folder.") }
        var typed = ""
        if isatty(0) == 1 { typed = getpass("Recovery key (not shown while you type): ").map { String(cString: $0) } ?? "" } else { typed = readLine() ?? "" }
        _ = try VaultCrypto.recoveryBytes(typed)
        guard let (key, vault) = headers.lazy.compactMap({ h in (try? VaultCrypto.recover(h, recovery: typed)).map { ($0, h["vault_id"] as? String) } }).first
        else { fail("That recovery key doesn't match. Check each group of letters and numbers.") }
        let k = try VaultCrypto.derive(key, VaultCrypto.itemInfo)
        let items = try folderItems(dir).filter { $0["vault_id"] as? String == vault }.sorted { ($0["created"] as? Int ?? 0) > ($1["created"] as? Int ?? 0) }
        for i in items {
            guard let a = aad(i), let d = (i["data"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let p = try? VaultCrypto.open(d, key: k, aad: a),
                  let o = try? JSONSerialization.jsonObject(with: p) as? [String: Any], let pw = o["password"] as? String else {
                print("\(i["account"] ?? "?")\t(damaged file)"); continue
            }
            let when = Date(timeIntervalSince1970: Double(i["created"] as? Int ?? 0) / 1000)
            print("\(i["account"] ?? "?")\t\(when.formatted(date: .abbreviated, time: .shortened))\t\(pw)")
        }
    } catch { fail(error.localizedDescription) }
    exit(0)
}

// What comes out of a seal once its date has passed: askesis-crypt unwrap PASSWORDS_FOLDER FILE
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "unwrap" {
    do {
        let dir = URL(fileURLWithPath: CommandLine.arguments[2])
        let text = try String(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3]), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let mark = "askesis-wrapped-v1:"
        guard text.hasPrefix(mark), let r = try JSONSerialization.jsonObject(with: Data(text.dropFirst(mark.count).utf8)) as? [String: Any],
              let v = r["vault_id"] as? String, let id = r["id"] as? String, let a = r["account"] as? String,
              let d = (r["data"] as? String).flatMap({ Data(base64Encoded: $0) }) else { fail("That file isn't a sealed Askesis password.") }
        let headers = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("askesis-key") && $0.pathExtension == "json" }
            .compactMap { try? JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as? [String: Any] }
        guard let h = headers.first(where: { $0["vault_id"] as? String == v }) else { fail("Its key file isn't in that folder.") }
        let typed = isatty(0) == 1 ? getpass("Recovery key (not shown while you type): ").map { String(cString: $0) } ?? "" : readLine() ?? ""
        let k = try VaultCrypto.derive(VaultCrypto.recover(h, recovery: typed), VaultCrypto.itemInfo)
        let p = try VaultCrypto.open(d, key: k, aad: "askesis-sealed-v1|\(v)|\(id)|\(a)")
        print("\(a)\t\((try JSONSerialization.jsonObject(with: p) as? [String: Any])?["password"] as? String ?? "?")")
    } catch { fail(error.localizedDescription) }
    exit(0)
}

func run(_ r: [String: Any]) throws -> [String: Any] {
    func key() throws -> Data {
        guard let k = (r["key"] as? String).flatMap({ Data(base64Encoded: $0) }), k.count == 32 else { throw CryptError(message: "Missing key.") }
        return k
    }
    let header = r["header"] as? [String: Any] ?? [:]
    switch r["op"] as? String {
    case "seal", "open":
        let k = try VaultCrypto.derive(key(), VaultCrypto.itemInfo), sealing = r["op"] as? String == "seal"
        let out = (r["items"] as? [[String: String]] ?? []).map { i -> Any in
            guard let d = Data(base64Encoded: i["data"] ?? ""), let a = i["aad"],
                  let x = try? (sealing ? VaultCrypto.seal(d, key: k, aad: a) : VaultCrypto.open(d, key: k, aad: a)) else { return NSNull() }
            return x.base64EncodedString()
        }
        return ["items": out]
    case "check":  // which of these headers belong to this key
        let k = try key()
        return ["ok": (r["headers"] as? [[String: Any]] ?? []).map { VaultCrypto.checkHeader($0, key: k) }]
    case "setup":  // the app does this itself; here for the tests
        let k = try VaultCrypto.random(32), rec = try VaultCrypto.newRecoveryKey()
        return ["key": k.base64EncodedString(), "recovery": rec,
                "header": try VaultCrypto.makeHeader(key: k, vaultId: UUID().uuidString, rev: 1, recovery: rec)]
    case "rekey":
        let rec = try VaultCrypto.newRecoveryKey()
        return ["recovery": rec, "header": try VaultCrypto.makeHeader(key: key(), vaultId: header["vault_id"] as? String ?? "",
                                                                      rev: (header["rev"] as? Int ?? 0) + 1, recovery: rec)]
    case "recover":
        return ["key": try VaultCrypto.recover(header, recovery: r["recovery"] as? String ?? "").base64EncodedString()]
    default: throw CryptError(message: "Unknown request.")
    }
}

do {
    guard let r = try JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile()) as? [String: Any] else {
        throw CryptError(message: "Bad request.")
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["ok": true, "data": try run(r)]))
} catch {
    let out = try? JSONSerialization.data(withJSONObject: ["ok": false, "error": error.localizedDescription])
    FileHandle.standardOutput.write(out ?? Data("{\"ok\":false}".utf8))
}
