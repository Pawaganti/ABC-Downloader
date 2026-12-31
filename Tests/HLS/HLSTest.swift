import Foundation
import AVFoundation

@main struct HLSTest {
    static var base: URL { URL(string: CommandLine.arguments[1])! }
    static var root: URL { URL(fileURLWithPath: CommandLine.arguments[2]) }
    static let headers = ["X-Test":"yes"]
    static func address(_ path: String) -> URL { URL(string: path, relativeTo: base)!.absoluteURL }

    static func perform(_ path: String, _ dir: String, _ selection: String? = nil,
                        limit: Int64 = 0, cancel: Bool = false) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            var job: StreamTransfer?
            job = StreamTransfer(url: address(path), staging: root.appendingPathComponent(dir),
                                 variantID: selection, connections: 3, headers: headers,
                                 limit: { limit }, progress: { done,total,_,parts in
                precondition(parts.allSatisfy { $0 >= 0 && $0 <= 1 })
                if cancel && done > 50000 { job?.cancel() }
            }, completion: { result in
                job = nil
                cont.resume(with: result)
            })
            job?.start()
            job?.start()
        }
    }
    static func fixtures() async throws {
        let movie = root.appendingPathComponent("silent.mp4")
        let sound = root.appendingPathComponent("sound.m4a")
        let writer = try AVAssetWriter(outputURL:movie,fileType:.mp4)
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:128,AVVideoHeightKey:128])
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:128,kCVPixelBufferHeightKey as String:128])
        writer.add(input)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime:.zero)
        for index in 0..<12 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds:5_000_000) }
            var image: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil,adapter.pixelBufferPool!,&image)
            let frame = image!
            CVPixelBufferLockBaseAddress(frame,[])
            memset(CVPixelBufferGetBaseAddress(frame),Int32(index*10),CVPixelBufferGetBytesPerRow(frame)*128)
            CVPixelBufferUnlockBaseAddress(frame,[])
            precondition(adapter.append(frame,withPresentationTime:CMTime(value:Int64(index),timescale:12)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error=writer.error { throw error }
        do {
            let audio = try AVAudioFile(forWriting:sound,settings:[
                AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:44100.0,AVNumberOfChannelsKey:1,AVEncoderBitRateKey:64000])
            let buffer = AVAudioPCMBuffer(pcmFormat:audio.processingFormat,frameCapacity:44100)!
            buffer.frameLength=44100
            for i in 0..<44100 { buffer.floatChannelData![0][i] = 0.1*sin(Float(i)*0.1) }
            try audio.write(from: buffer)
        }
        for (key,path) in [("zh",sound),("video",movie)] {
            let bytes=try Data(contentsOf:path)
            try bytes.prefix(32).write(to:root.appendingPathComponent(key+".mp4"))
            try bytes.dropFirst(32).write(to:root.appendingPathComponent(key+".m4s"))
        }
    }
    static func main() async throws {
        let list = try await StreamTransfer.variants(url: address("redirect"), headers: headers)
        precondition(list.count == 2 && list.first!.height == 1080 && list.last!.height == 480)
        let audio = try await StreamTransfer.variants(url: address("audio/master.m3u8"), headers: headers)
        precondition(audio.count == 2 && audio.first!.title.contains("中文"))
        print("PASS redirected master list, quality and audio language choices")
        try await fixtures()
        let merged=try await perform("audio/master.m3u8","merged")
        let asset=AVURLAsset(url:merged)
        let videoTracks=try await asset.loadTracks(withMediaType:.video)
        let audioTracks=try await asset.loadTracks(withMediaType:.audio)
        precondition(videoTracks.count == 1 && audioTracks.count == 1)
        print("PASS native AVFoundation mux of separate synthetic H.264 + AAC streams")
        do { _ = try await perform("redirect", "high", limit: 210000, cancel:true); fatalError() }
        catch { precondition((error as? URLError)?.code == .cancelled) }
        let cache = root.appendingPathComponent("high/hls-v1")
        let parts = try FileManager.default.contentsOfDirectory(atPath:cache.path)
        precondition(!parts.isEmpty && parts.count < 16 && !parts.contains(where: { $0.hasSuffix("partial") }))
        let start = Date()
        let high = try await perform("redirect","high",limit: 512000)
        let duration = Date().timeIntervalSince(start)
        let bytes = try Data(contentsOf:high)
        let expected = (1...16).reduce(into:Data()) { $0 += Data(repeating:UInt8($1),count:32768) }
        precondition(bytes == expected && high.pathExtension == "ts" && duration > 0.55)
        print("PASS cancellation, resume, parallel ordered assembly, bandwidth cap, HTTP retry")
        let low = try await perform("redirect","low",list.last!.id)
        let lowBytes = try Data(contentsOf: low)
        precondition(lowBytes == Data("low-quality".utf8))
        let variableFile = try await perform("params.m3u8?a=l%6Fw","substitutions")
        let variableBytes = try Data(contentsOf:variableFile)
        precondition(variableBytes == lowBytes)
        print("PASS HLS variables, query decoding and explicit imports")
        let bytesFile = try await perform("bytes.m3u8","range")
        let mp4Bytes = try Data(contentsOf: bytesFile)
        precondition(mp4Bytes == Data("abcdefghijklmnopqrst".utf8) && bytesFile.pathExtension == "mp4")
        print("PASS explicit quality, fMP4 map + explicit and implicit byte ranges")
        let live = try await perform("live.m3u8","live")
        let liveBytes = try Data(contentsOf: live)
        precondition(liveBytes == lowBytes)
        for name in ["invalid","bad","encrypted","fake","params"] {
            do { _ = try await perform(name+".m3u8",name); fatalError(name) }
            catch { print("PASS rejecting", name, error.localizedDescription) }
        }
    }
}
