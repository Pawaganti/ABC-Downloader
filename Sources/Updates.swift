import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

// A manifest contains a signed payload. Never use an untrusted filename or
// install a package over a running app. The user opens the verified DMG.
struct MacRelease: Codable {
    let version: String
    let sha256: String
    let size: Int64
    var filename: String { "ABC下载-\(version)-AppleSilicon.dmg" }

    enum Problem: LocalizedError {
        case invalid, package, network
        var errorDescription: String? {
            switch self {
            case .invalid: return "更新清单格式或签名无效。请检查来源。"
            case .package: return "安装包大小或校验值不符，已停止打开。"
            case .network: return "无法读取更新文件，请检查链接或文件位置。"
            }
        }
    }
    struct Envelope: Codable {
        let payload: Data
        let signature: Data
    }
    static func read(_ data: Data, publicKey: Data) throws -> Self {
        guard data.count <= 16384,
            let signed = try? JSONDecoder().decode(Envelope.self, from: data),
            let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
            key.isValidSignature(signed.signature, for: signed.payload),
            let release = try? JSONDecoder().decode(Self.self, from: signed.payload),
            release.version.range(of: #"^[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}$"#, options: .regularExpression) != nil,
            release.sha256.count == 64, (1...2_000_000_000).contains(release.size)
        else { throw Problem.invalid }
        return release
    }
    func newer(than current: String) -> Bool { version.compare(current, options: .numeric) == .orderedDescending }
    static func digest(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1<<20), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }
    func verify(_ file: URL) throws {
        let a = try FileManager.default.attributesOfItem(atPath: file.path)
        guard a[.type] as? FileAttributeType == .typeRegular, (a[.size] as? NSNumber)?.int64Value == size,
            try Self.digest(file) == sha256 else { throw Problem.package }
    }
    static func check(_ source: URL) async throws -> Self {
        guard let resource = Bundle.main.url(forResource: "update", withExtension: "pub") else { throw Problem.invalid }
        let data: Data
        if source.isFileURL {
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            data = try handle.read(upToCount: 16385) ?? Data()
        } else {
            let (bytes, response) = try await URLSession(configuration: .ephemeral).bytes(from: source)
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https"
            else { throw Problem.network }
            var buffer = Data()
            for try await byte in bytes {
                guard buffer.count < 16384 else { throw Problem.invalid }
                buffer.append(byte)
            }
            data = buffer
        }
        return try read(data, publicKey: Data(contentsOf: resource))
    }
    func prepare(beside source: URL) async throws -> URL {
        let file = source.deletingLastPathComponent().appendingPathComponent(filename)
        if file.isFileURL { try verify(file); return file }
        let (tmp, response) = try await URLSession(configuration: .ephemeral).download(from: file)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https"
        else { throw Problem.network }
        try verify(tmp)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let dest = dir.appendingPathComponent(filename)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }
}

struct UpdatePanel: View {
    @State private var address = ""
    @State private var status = "选择签名更新清单，或输入发布方提供的 HTTPS 清单地址。"
    @State private var available: (MacRelease, URL)?
    @State private var task: Task<Void,Never>?

    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Button("选择本地清单…") {
                    let chooser = NSOpenPanel()
                    chooser.allowedContentTypes = [.json]
                    if chooser.runModal() == .OK, let url = chooser.url { check(url) }
                }
                TextField("https://…/update.json", text: $address).textFieldStyle(.roundedBorder).frame(width: 196)
                Button("检查更新") {
                    guard let u = URL(string: address), u.scheme == "https", u.host != nil,
                        u.user == nil, u.password == nil, u.query == nil, u.fragment == nil
                    else { status = "请输入不含账号和参数的 HTTPS 地址。"; return }
                    check(u)
                }.disabled(address.isEmpty)
            }.disabled(task != nil)
            Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            if let task {
                HStack { ProgressView().controlSize(.small); Button("取消操作") { task.cancel() } }
            } else if let (release, source) = available {
                Button(source.isFileURL ? "核对并打开安装包" : "下载并核对安装包") {
                    status = "正在获取并核对 ABC下载 \(release.version)…"
                    task = Task { @MainActor in
                        defer { task = nil }
                        do {
                            let file = try await release.prepare(beside: source)
                            try Task.checkCancellation()
                            status = NSWorkspace.shared.open(file) ?
                                "核对通过。等任务完成后退出两个窗口的程序，再拖到「应用程序」。" : "未能打开磁盘映像。"
                        } catch { status = Task.isCancelled ? "已取消" : error.localizedDescription }
                    }
                }
            }
        }.onDisappear { task?.cancel() }
    }

    private func check(_ url: URL) {
        available = nil
        status = "正在检查更新…"
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let release = try await MacRelease.check(url)
                try Task.checkCancellation()
                let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
                if release.newer(than: current) {
                    available = (release, url)
                    status = "发现新版本 \(release.version) · \(release.size / 1000000) MB"
                } else { status = "这份清单中没有比当前版本更新的安装包。" }
            } catch { status = Task.isCancelled ? "已取消" : error.localizedDescription }
        }
    }
}
