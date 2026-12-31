import Foundation
import CryptoKit

@main struct SignRelease {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 4 else { fatalError("SignRelease keyfile version stagedir") }
        let keyPath = URL(fileURLWithPath: args[1])
        let pub = URL(fileURLWithPath: "Resources/update.pub")
        let key: Curve25519.Signing.PrivateKey
        if !FileManager.default.fileExists(atPath: pub.path) && !FileManager.default.fileExists(atPath: keyPath.path) {
            key = Curve25519.Signing.PrivateKey()
            try key.rawRepresentation.write(to: keyPath, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions:0o600], ofItemAtPath: keyPath.path)
            try key.publicKey.rawRepresentation.write(to: pub, options: .withoutOverwriting)
        } else {
            key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf:keyPath))
            let pin = try Data(contentsOf:pub)
            guard key.publicKey.rawRepresentation == pin else { throw MacRelease.Problem.invalid }
        }
        if args[2] == "init" { return }
        let version = args[2], dir = URL(fileURLWithPath:args[3])
        let file = dir.appendingPathComponent("ABC下载-\(version)-AppleSilicon.dmg")
        let info = try FileManager.default.attributesOfItem(atPath: file.path)
        let release = MacRelease(version: version, sha256: try MacRelease.digest(file),
            size: (info[.size] as? NSNumber)?.int64Value ?? 0)
        let payload = try JSONEncoder().encode(release)
        let json = try JSONEncoder().encode(MacRelease.Envelope(payload:payload, signature:key.signature(for:payload)))
        try MacRelease.read(json, publicKey:key.publicKey.rawRepresentation).verify(file)
        try json.write(to:dir.appendingPathComponent("update.json"),options:.atomic)
        print("Verified", release.version, release.size, release.sha256)
    }
}
