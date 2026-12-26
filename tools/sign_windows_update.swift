#!/usr/bin/env swift
// Adapted from Poor Man's Text, Copyright (C) 2026 Daniel Müller, WTFPL v2.
// https://github.com/DanielMuellerIR/poormans_text/blob/main/LICENSE

import CryptoKit
import Foundation
import Security

// Der private Schlüssel wird aus dem lokalen Schlüsselbund nur zum Signieren
// in den Arbeitsspeicher geladen. Nur --init legt einen fehlenden Schlüssel an.
let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "org.favenio.windows-update",
    kSecAttrAccount as String: "p256-v1",
]

func signingKey(create: Bool) throws -> P256.Signing.PrivateKey {
    var item: CFTypeRef?
    var lookup = query
    lookup[kSecReturnData as String] = true
    let status = SecItemCopyMatching(lookup as CFDictionary, &item)
    if status == errSecItemNotFound && create {
        let key = P256.Signing.PrivateKey()
        var insert = query
        insert[kSecValueData as String] = key.rawRepresentation
        let result = SecItemAdd(insert as CFDictionary, nil)
        guard result == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(result))
        }
        return key
    }
    guard status == errSecSuccess, let bytes = item as? Data else {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    return try P256.Signing.PrivateKey(rawRepresentation: bytes)
}

struct Package: Encodable {
    let size: Int
    let sha256: String

    init(_ url: URL, machine: UInt16) throws {
        let maxSize = 1024 * 1024 * 1024
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false,
              let fileSize = values.fileSize, (64...maxSize).contains(fileSize)
        else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count == fileSize, data.starts(with: [0x4d, 0x5a]) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
        }

        // Der PE-Header bestätigt die Zielarchitektur unabhängig vom Dateinamen.
        let pe = Int(data[0x3c]) | (Int(data[0x3d]) << 8) | (Int(data[0x3e]) << 16) | (Int(data[0x3f]) << 24)
        guard pe >= 64, pe <= data.count - 24, data[pe..<(pe + 4)].elementsEqual([0x50, 0x45, 0x00, 0x00])
        else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
        }
        let packageMachine = UInt16(data[pe + 4]) | (UInt16(data[pe + 5]) << 8)
        let characteristics = UInt16(data[pe + 22]) | (UInt16(data[pe + 23]) << 8)
        guard packageMachine == machine, characteristics & 0x2002 == 0x0002 else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
        }
        size = data.count
        sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct Manifest: Encodable {
    let schema = "org.favenio.windows.1"
    let version: String
    let x64, arm64: Package
}

struct Envelope: Encodable {
    let payload, signature: Data
}

func validVersion(_ version: String) -> Bool {
    let components = version.split(separator: ".", omittingEmptySubsequences: false)
    return components.count == 3 && components.allSatisfy {
        guard let part = Int32($0), part >= 0 else { return false }
        return String(part) == $0
    }
}

func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--init"] {
        print(try signingKey(create: true).publicKey.derRepresentation.base64EncodedString())
        return
    }
    guard args.count == 2, validVersion(args[0]) else {
        fputs("Usage: swift tools/sign_windows_update.swift --init | VERSION PACKAGE_DIRECTORY\n", stderr)
        exit(64)
    }

    let version = args[0]
    let folder = URL(fileURLWithPath: args[1], isDirectory: true)
    let target = folder.appendingPathComponent("windows-update.json")
    guard !FileManager.default.fileExists(atPath: target.path) else {
        throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: target])
    }
    let x64 = try Package(folder.appendingPathComponent("Favenio-\(version)-windows-x64-Setup.exe"), machine: 0x8664)
    let arm64 = try Package(folder.appendingPathComponent("Favenio-\(version)-windows-arm64-Setup.exe"), machine: 0xaa64)

    let key = try signingKey(create: false)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let source = try String(contentsOf: root.appendingPathComponent("windows/App/WindowsUpdate.cs"), encoding: .utf8)
    let expected = key.publicKey.derRepresentation.base64EncodedString()
    guard source.contains("internal const string PublicKey = \"\(expected)\";") else {
        fputs("Der Schlüssel stimmt nicht mit dem der Windows-App überein.\n", stderr)
        exit(1)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let payload = try encoder.encode(Manifest(version: version, x64: x64, arm64: arm64))
    let signature = try key.signature(for: payload).rawRepresentation
    try encoder.encode(Envelope(payload: payload, signature: signature))
        .write(to: target, options: .withoutOverwriting)
}

do {
    try run()
} catch {
    fputs("Windows-Signatur fehlgeschlagen: \(error.localizedDescription)\n", stderr)
    exit(1)
}
