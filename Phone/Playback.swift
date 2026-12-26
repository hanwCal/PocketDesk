import UIKit
import VideoToolbox
import AVFoundation

/// A playback instance belongs to a single authenticated connection.
@MainActor
final class DeskPlayback {
    private let image: (UIImage) -> Void
    private let needKeyframe: () -> Void
    private let videoQueue = DispatchQueue(label: "PocketDesk.decode", qos: .userInteractive)
    private let decoder = AVCCDecoder()
    private let sound = AudioSink()
    private var queued = 0
    private var stopped = false
    private var recovering = false
    private var requestScheduled = false
    private var lastRequest: TimeInterval = -.infinity

    init(image: @escaping (UIImage) -> Void, needKeyframe: @escaping () -> Void) {
        self.image = image
        self.needKeyframe = needKeyframe
    }

    func video(_ data: Data) {
        guard !stopped else { return }
        // A dropped P frame invalidates the following deltas. Keep the decode
        // queue short, then resume from the next complete SPS/PPS/IDR unit.
        let sync = data.count > 4 && (data[data.startIndex + 4] & 31) == 7
        if queued >= 5 || (recovering && !sync) {
            recover()
            return
        }
        if sync { recovering = false }
        queued += 1
        videoQueue.async { [weak self, decoder] in
            let frame = autoreleasepool { decoder.decode(data) }
            DispatchQueue.main.async {
                guard let self, !self.stopped else { return }
                self.queued -= 1
                if let frame {
                    self.image(UIImage(cgImage: frame))
                } else {
                    self.recover()
                }
            }
        }
    }

    private func recover() {
        recovering = true
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastRequest > 0.45 {
            lastRequest = now
            needKeyframe()
        } else if !requestScheduled {
            // A static desktop may stop sending immediately after congestion.
            // Retry even if no more packets arrive.
            requestScheduled = true
            let request = lastRequest
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.requestScheduled = false
                guard !self.stopped, self.recovering, self.lastRequest == request else { return }
                self.recover()
            }
        }
    }

    func audio(_ data: Data) {
        if !stopped { sound.play(data) }
    }

    func stopAudio() { sound.stop() }

    func stop() {
        stopped = true
        sound.stop()
        videoQueue.async { [decoder] in decoder.reset() }
    }
}

/// Input contains one H.264 AVCC access unit per message. The host places
/// length-prefixed SPS and PPS before each independently decodable frame.
private final class AVCCDecoder: @unchecked Sendable {
    private var decoder: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameters = Data()

    func reset() {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        format = nil
        parameters.removeAll()
    }

    func decode(_ data: Data) -> CGImage? {
        var offset = 0
        var sps: Range<Int>?, pps: Range<Int>?
        var start = 0
        var hasPicture = false
        while offset < data.count {
            guard data.count - offset >= 5 else { return nil }
            let i = data.startIndex + offset
            let count = data[i..<(i + 4)].reduce(0) { ($0 << 8) | Int($1) }
            guard count > 0, count <= data.count - offset - 4 else { return nil }
            let range = i + 4 ..< i + 4 + count
            offset += 4 + count
            switch data[range.lowerBound] & 31 {
            case 7: sps = range; start = offset
            case 8: pps = range; start = offset
            case 1, 5: hasPicture = true
            default: break
            }
        }
        guard hasPicture, start < data.count else { return nil }
        if start > 0 {
            guard let sps, let pps else { return nil }
            let config = data.prefix(start)
            if config != parameters || decoder == nil {
                reset()
                guard setup(data, sps: sps, pps: pps) else { return nil }
                parameters = Data(config)
            }
        }
        guard let decoder, let format else { return nil }
        let count = data.count - start
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: count, flags: 0, blockBufferOut: &block
        ) == noErr, let block else { return nil }
        let copy = data.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!.advanced(by: start),
                                          blockBuffer: block, offsetIntoDestination: 0, dataLength: count)
        }
        guard copy == noErr else { return nil }
        var sample: CMSampleBuffer?, size = count
        guard CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }
        // With no asynchronous or temporal processing flags VideoToolbox
        // invokes the callback before returning. No frame reorder queue.
        var rendered: CGImage?
        let result = VTDecompressionSessionDecodeFrame(
            decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil
        ) { status, _, pixel, _, _ in
            if status == noErr, let pixel {
                VTCreateCGImageFromCVPixelBuffer(pixel, options: nil, imageOut: &rendered)
            }
        }
        if result != noErr || rendered == nil { reset() }
        return rendered
    }

    private func setup(_ data: Data, sps: Range<Int>, pps: Range<Int>) -> Bool {
        let result = data.withUnsafeBytes { raw -> OSStatus in
            let bytes = raw.bindMemory(to: UInt8.self).baseAddress!
            let sets = [bytes + (sps.lowerBound - data.startIndex), bytes + (pps.lowerBound - data.startIndex)]
            return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: nil, parameterSetCount: 2, parameterSetPointers: sets,
                parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4,
                formatDescriptionOut: &format
            )
        }
        guard result == noErr, let format else { return false }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        guard (1...4096).contains(size.width), (1...4096).contains(size.height) else { return false }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferCGImageCompatibilityKey: true
        ]
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
                                            decoderSpecification: nil, imageBufferAttributes: attributes as CFDictionary,
                                            outputCallback: nil, decompressionSessionOut: &decoder) == noErr,
              let decoder else { return false }
        VTSessionSetProperty(decoder, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        return true
    }
}

/// Output only. Avoid opening the audio session until audio is requested.
private final class AudioSink: @unchecked Sendable {
    private let queue = DispatchQueue(label: "PocketDesk.audio", qos: .userInitiated)
    private let slots = DispatchSemaphore(value: 10)
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var buffered = 0

    func play(_ data: Data) {
        guard !data.isEmpty, data.count % 4 == 0, data.count <= 48_000,
              slots.wait(timeout: .now()) == .success else { return }
        queue.async {
            defer { self.slots.signal() }
            self.enqueue(data)
        }
    }

    private func enqueue(_ data: Data) {
        let count = data.count / 4
        guard buffered + count <= 9_600 else { return } // At most 200 ms of playback.
        if engine?.isRunning != true {
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            do {
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: .mixWithOthers)
                try engine.start()
            } catch { return }
            self.engine = engine
            self.player = player
            buffered = 0
        }
        guard let player,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let channels = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        data.withUnsafeBytes { bytes in
            for i in 0..<count {
                channels[0][i] = Float(bytes.loadUnaligned(fromByteOffset: 4*i, as: Int16.self)) / 32768
                channels[1][i] = Float(bytes.loadUnaligned(fromByteOffset: 4*i+2, as: Int16.self)) / 32768
            }
        }
        buffered += count
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self, weak player] _ in
            guard let self, let player else { return }
            self.queue.async {
                if self.player === player { self.buffered -= count }
            }
        }
        if !player.isPlaying { player.play() }
    }

    func stop() {
        queue.async {
            self.player?.stop()
            self.engine?.stop()
            self.player = nil
            self.engine = nil
            self.buffered = 0
        }
    }
}
