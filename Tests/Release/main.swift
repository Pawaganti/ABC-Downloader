import AppKit
import CryptoKit

let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: d) }
let payloadFile = d.appendingPathComponent("fixture.dmg")
try Data("fixture".utf8).write(to: payloadFile)
let key = Curve25519.Signing.PrivateKey()
let sample = MacRelease(version:"1.10.1",sha256:try MacRelease.digest(payloadFile),size:7)
let raw = try JSONEncoder().encode(sample)
let data = try JSONEncoder().encode(MacRelease.Envelope(payload:raw,signature:key.signature(for:raw)))
let release = try MacRelease.read(data, publicKey:key.publicKey.rawRepresentation)
precondition(release.newer(than:"1.9.9") && !release.newer(than:"1.10.1"))
try release.verify(payloadFile)
try Data("changed".utf8).write(to: payloadFile)
do { try release.verify(payloadFile); fatalError() } catch MacRelease.Problem.package {}
do { _ = try MacRelease.read(data,publicKey:Curve25519.Signing.PrivateKey().publicKey.rawRepresentation); fatalError() }
catch MacRelease.Problem.invalid {}
print("PASS valid signed release, version comparison, rejected incorrect signer and modified package")
precondition(ParseShortcut.links(in:"text https://example.invalid/ http://a:b@example.invalid/ file:///local https://example.invalid/")=="https://example.invalid/")
let shortcut=ParseShortcut()
NSApplication.shared.setActivationPolicy(.prohibited)
precondition(shortcut.set(true) {})
shortcut.stop()
precondition(shortcut.set(true) {})
shortcut.stop()
print("PASS hotkey registration and release, explicit link filtering")
