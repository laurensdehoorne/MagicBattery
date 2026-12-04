// Ed25519 signing for update archives. The private key lives only in the
// login Keychain; it is never printed or written to disk by this tool.
//
//   swift Tools/update_signing.swift generate     create the key (once), print the public key
//   swift Tools/update_signing.swift public-key   print the public key (base64) to embed in Updater.swift
//   swift Tools/update_signing.swift sign FILE    print the base64 signature of FILE
//   swift Tools/update_signing.swift verify FILE SIGFILE [PUBLIC_KEY]
//   swift Tools/update_signing.swift backup FILE   write the private key (base64) to a new 0600 file
//   swift Tools/update_signing.swift restore FILE  put a backed-up key into this Mac's Keychain
//
// Back the key up and keep the file somewhere safe and offline (password
// manager, encrypted USB stick), then delete it: without the key no installed
// copy will accept another update.

import CryptoKit
import Foundation
import Security

let service = "MagicBattery update signing key"
let account = "ed25519"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func loadKey() -> Curve25519.Signing.PrivateKey? {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnData as String: true,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = item as? Data else {
        fail("Couldn't read the signing key from the Keychain (OSStatus \(status)).")
    }
    guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else {
        fail("The Keychain item '\(service)' doesn't hold a valid Ed25519 key.")
    }
    return key
}

func store(_ key: Curve25519.Signing.PrivateKey) {
    let add: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecAttrLabel as String: service,
        kSecAttrDescription as String: "Ed25519 private key for Battery Monitor updates",
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        kSecValueData as String: key.rawRepresentation,
    ]
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess else { fail("Couldn't store the key in the Keychain (OSStatus \(status)).") }
}

func requireKey() -> Curve25519.Signing.PrivateKey {
    guard let key = loadKey() else { fail("No signing key in the Keychain. Run: swift Tools/update_signing.swift generate") }
    return key
}

let args = CommandLine.arguments.dropFirst()

switch args.first {
case "generate":
    if let existing = loadKey() {
        FileHandle.standardError.write(Data("A signing key already exists; not replacing it.\n".utf8))
        print(existing.publicKey.rawRepresentation.base64EncodedString())
        break
    }
    let key = Curve25519.Signing.PrivateKey()
    store(key)
    print(key.publicKey.rawRepresentation.base64EncodedString())

case "public-key":
    print(requireKey().publicKey.rawRepresentation.base64EncodedString())

case "sign":
    guard args.count == 2, let data = FileManager.default.contents(atPath: Array(args)[1]) else {
        fail("Usage: sign FILE")
    }
    let signature = try requireKey().signature(for: data)
    print(signature.base64EncodedString())

case "verify":
    let a = Array(args)
    guard a.count == 3 || a.count == 4,
          let data = FileManager.default.contents(atPath: a[1]),
          let sigText = try? String(contentsOfFile: a[2], encoding: .utf8),
          let signature = Data(base64Encoded: sigText.trimmingCharacters(in: .whitespacesAndNewlines))
    else { fail("Usage: verify FILE SIGFILE [PUBLIC_KEY]") }
    let publicKey: Curve25519.Signing.PublicKey
    if a.count == 4 {
        guard let raw = Data(base64Encoded: a[3]),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
        else { fail("Invalid public key.") }
        publicKey = key
    } else {
        publicKey = requireKey().publicKey
    }
    guard publicKey.isValidSignature(signature, for: data) else { fail("Signature INVALID") }
    print("Signature OK")

case "backup":
    let a = Array(args)
    guard a.count == 2 else { fail("Usage: backup FILE") }
    let path = a[1]
    guard !FileManager.default.fileExists(atPath: path) else { fail("\(path) already exists; not overwriting.") }
    let contents = Data((requireKey().rawRepresentation.base64EncodedString() + "\n").utf8)
    guard FileManager.default.createFile(atPath: path, contents: contents, attributes: [.posixPermissions: 0o600]) else {
        fail("Couldn't write \(path).")
    }
    FileHandle.standardError.write(Data("Private key written to \(path). Store it offline, then delete this file.\n".utf8))

case "restore":
    let a = Array(args)
    guard a.count == 2,
          let text = try? String(contentsOfFile: a[1], encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    else { fail("Usage: restore FILE (a file made by backup)") }
    if loadKey() != nil { fail("This Keychain already has a signing key; delete it in Keychain Access first.") }
    store(key)
    print(key.publicKey.rawRepresentation.base64EncodedString())

default:
    fail("Usage: swift Tools/update_signing.swift generate | public-key | sign FILE | verify FILE SIGFILE [PUBLIC_KEY] | backup FILE | restore FILE")
}
