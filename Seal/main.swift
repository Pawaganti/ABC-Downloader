// ABC下载 macOS adaptation. Derive per-component keys and never persist a
// plaintext fallback when the Keychain is unavailable.
import Foundation
import Security
import CryptoKit

enum SealError: Error { case unavailable }
func secret(create: Bool) throws -> SymmetricKey {
    let query: [String:Any] = [kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "net.tidefetch.mac.parser.secrets",
        kSecAttrAccount as String: "ABC下载"]
    var request = query
    request[kSecReturnData as String] = true
    var value: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &value)
    if status == errSecSuccess, let bytes = value as? Data, bytes.count == 32 {
        return SymmetricKey(data: bytes)
    }
    guard create, status == errSecItemNotFound else { throw SealError.unavailable }
    let key = SymmetricKey(size: .bits256)
    var item = query
    item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    let result = SecItemAdd(item as CFDictionary, nil)
    if result == errSecDuplicateItem { return try secret(create: false) }
    guard result == errSecSuccess else { throw SealError.unavailable }
    return key
}
func transform(_ data: Data, using key: SymmetricKey, scope: String, encrypt: Bool) throws -> Data {
    let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data(scope.utf8), outputByteCount: 32)
    if encrypt {
        guard let result = try AES.GCM.seal(data, using: derived).combined else { throw SealError.unavailable }
        return result
    }
    return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: derived)
}
do {
    #if TEST_SEAL
    let key = SymmetricKey(size: .bits256)
    let original = Data("test".utf8)
    let encrypted = try transform(original, using: key, scope: "drive", encrypt: true)
    let roundTrip = try transform(encrypted, using: key, scope: "drive", encrypt: false)
    precondition(roundTrip == original && original != encrypted)
    precondition((try? transform(encrypted, using: key, scope: "parser", encrypt: false)) == nil)
    print("PASS encrypted round trip and scope isolation")
    #else
    let args = CommandLine.arguments
    guard args.count == 3, ["seal","open"].contains(args[1]), ["drive","parser"].contains(args[2]) else { exit(2) }
    let input = FileHandle.standardInput.readDataToEndOfFile()
    let encrypt = args[1] == "seal"
    let result = try transform(input, using: secret(create: encrypt), scope: args[2], encrypt: encrypt)
    try FileHandle.standardOutput.write(contentsOf: result)
    #endif
} catch { exit(1) }
