import Foundation

// Integration probe, invoked by test_http.py for one transfer per process.
let args = CommandLine.arguments
let directory = URL(fileURLWithPath: args[2], isDirectory: true)
let rate = Int64(args[4])!
let pauseAt = Int64(args[5])!
let wait = DispatchSemaphore(value: 0)
let started = ProcessInfo.processInfo.systemUptime
var initial: Int64 = -1
var finalName = ""
var mime = ""
var total: Int64 = -1
var pieces = 0
var result = ""
var count = 0
var transfer: HTTPTransfer!
transfer = HTTPTransfer(url: URL(string: args[1])!, staging: directory, connections: Int(args[3])!,
                        headers: ["Authorization":"Bearer synthetic-test-value", "X-Private":"example",
                                  "Cookie":"session=local-test"],
                        limit: {
    if rate < 0 { return ProcessInfo.processInfo.systemUptime - started < 0.32 ? 1024 : 0 }
    return rate
}, progress: { bytes, length, name, blocks in
    if initial == -1 { initial = bytes }
    pieces = max(pieces, blocks.count)
    total = length
    finalName = name ?? ""
    if pauseAt > 0 && bytes >= pauseAt { transfer.cancel() }
}, completion: { answer in
    count += 1
    switch answer {
    case .success(let local):
        result = local.lastPathComponent
    case .failure(let e):
        if (e as? URLError)?.code == .cancelled { result = "paused" }
        else { result = "error " + e.localizedDescription }
    }
    wait.signal()
})
transfer.onMetadata = { mime = $0 }
if pauseAt < 0 { transfer.cancel() }
transfer.start()
transfer.start()
if wait.wait(timeout: .now() + 25) != .success { fatalError("download hung") }
transfer.cancel()
usleep(40_000)
let summary: [String: Any] = [
    "name": finalName, "mime": mime, "initial": initial, "total": total, "slices": pieces,
    "result": result, "calls": count, "elapsed": ProcessInfo.processInfo.systemUptime - started
]
let data = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
print(String(decoding: data, as: UTF8.self))
