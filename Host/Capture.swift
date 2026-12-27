import Foundation
import ScreenCaptureKit
import VideoToolbox
import CoreAudio

/// One instance per authenticated viewer. All mutable state and outbound
/// callbacks are serialized on queue, including VideoToolbox completions.
final class DeskCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let video: (Data) -> Void
    private let audio: (Data) -> Void
    private let failure: (String) -> Void
    /// Configure before starting. Called on the same serial queue as video.
    var onSuspended: ((Bool) -> Void)?
    private let queue = DispatchQueue(label: "PocketDesk.capture", qos: .userInteractive)
    private var source: SCStream?
    private var selectedDisplay: CGDirectDisplayID?
    private var encoder: VTCompressionSession?
    private var stopped = false
    private var ready = false
    private var suspended = false
    private var encodingPaused = false
    private var sentVideo = false
    private var generation: UInt64 = 0
    private var width = 0, height = 0
    private var wantsAudio = false, hasAudio = false, updatingAudio = false
    private var bitrate = 4_000_000
    private var latest: CVPixelBuffer?
    private var pending = false, forceKeyframe = true
    private var inFlight = 0
    private var lastKeyframe: TimeInterval = 0

    init(video: @escaping (Data) -> Void, audio: @escaping (Data) -> Void,
         failure: @escaping (String) -> Void) {
        self.video = video
        self.audio = audio
        self.failure = failure
    }

    func start(displayID: CGDirectDisplayID = CGMainDisplayID()) async throws {
        // Cover both shareable-content discovery and an apparently successful
        // startCapture that never yields its first decodable screen sample.
        queue.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, !self.stopped, !self.sentVideo, !self.suspended, !self.encodingPaused else { return }
            if CGDisplayIsAsleep(displayID) != 0 {
                self.suspendDisplay()
            } else {
                self.failure("No frames arrived from the selected display. Try another display or reconnect.")
            }
        }
        var opening: SCStream?
        do {
            let stream = try await prepare(displayID: displayID)
            opening = stream
            try await stream.startCapture()
            try queue.sync {
                guard !stopped, !Task.isCancelled else { throw CancellationError() }
                ready = true
                applyAudio()
            }
        } catch {
            // A disconnect can race startCapture before SCK is stoppable.
            // Ensure a late successful start is stopped, and suppress the watchdog.
            queue.sync { tearDown() }
            if let opening { Task { try? await opening.stopCapture() } }
            throw error
        }
    }

    private func prepare(displayID: CGDirectDisplayID) async throws -> SCStream {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw Self.error("The selected display is unavailable.")
        }
        let ownProcess = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownProcess, exceptingWindows: [])
        return try queue.sync { () throws -> SCStream in
            guard !stopped, encoder == nil, !Task.isCancelled else { throw CancellationError() }
            // The display frame is already rotated in global desktop coordinates.
            // Let SCK choose the full display source rect, even for negative origins.
            (width, height) = try Self.captureSize(display.frame.size, scale: CGFloat(filter.pointPixelScale))
            selectedDisplay = displayID
            let stream = SCStream(filter: filter, configuration: configuration(audio: false), delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            encoder = try Self.makeEncoder(width: width, height: height, bitrate: bitrate)
            source = stream
            return stream
        }
    }

    private static func captureSize(_ size: CGSize, scale: CGFloat) throws -> (Int, Int) {
        let w = size.width, h = size.height
        guard w.isFinite, h.isFinite, w >= 2, h >= 2 else { throw error("Invalid display size.") }
        let ratio = min(1920 / max(w, h), 1440 / min(w, h), max(1, scale))
        // H.264 4:2:0 needs even dimensions.
        return (max(2, Int((w * ratio / 2).rounded()) * 2), max(2, Int((h * ratio / 2).rounded()) * 2))
    }

    // Practice uses the same encoder without creating a ScreenCaptureKit stream.
    func startPractice(width: Int, height: Int) throws {
        try queue.sync {
            guard !stopped, encoder == nil else { throw CancellationError() }
            encoder = try Self.makeEncoder(width: width, height: height, bitrate: bitrate)
        }
    }

    func submitPractice(_ pixels: CVPixelBuffer) {
        queue.sync {
            guard !stopped, source == nil, encoder != nil else { return }
            latest = pixels
            sendLatest()
        }
    }

    func stop() async {
        let stream = queue.sync { () -> SCStream? in
            let running = source
            tearDown()
            return running
        }
        try? await stream?.stopCapture()
    }

    private func tearDown() {
        stopped = true
        ready = false
        source = nil
        selectedDisplay = nil
        pending = false
        latest = nil
        onSuspended = nil
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
    }

    /// Keep the latest sample available for an instant return from Terminal.
    /// Skip H.264 and PCM work while the client is looking at its shell.
    func pauseEncoding(_ paused: Bool) {
        queue.async { self.encodingPaused = paused }
    }

    func requestKeyframe() {
        queue.async {
            guard !self.stopped else { return }
            if let id = self.selectedDisplay, CGDisplayIsAsleep(id) != 0 || CGDisplayIsOnline(id) == 0 {
                self.suspendDisplay()
                return
            }
            self.forceKeyframe = true
            self.sendLatest() // Idle desktops do not generate new samples.
        }
    }

    private func suspendDisplay() {
        // Discard cached pixels and invalidate frames already inside VideoToolbox.
        // The next complete sample after wake is always independently decodable.
        latest = nil
        pending = false
        forceKeyframe = true
        generation &+= 1
        if !suspended {
            suspended = true
            onSuspended?(true)
        }
    }

    func setBitrate(_ bitsPerSecond: Int) {
        queue.async {
            self.bitrate = max(400_000, min(12_000_000, bitsPerSecond))
            if let encoder = self.encoder {
                VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AverageBitRate,
                                     value: self.bitrate as CFNumber)
            }
        }
    }

    func setAudio(_ enabled: Bool) {
        queue.async {
            self.wantsAudio = enabled
            self.applyAudio()
        }
    }

    private func configuration(audio: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.preservesAspectRatio = true
        config.scalesToFit = true
        config.showsCursor = true
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.queueDepth = 5
        config.capturesAudio = audio
        config.captureMicrophone = false
        config.sampleRate = 48_000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        return config
    }

    private func applyAudio() {
        guard ready, let source, !updatingAudio, wantsAudio != hasAudio else { return }
        updatingAudio = true
        let enable = wantsAudio
        source.updateConfiguration(configuration(audio: enable)) { [weak self] error in
            guard let self else { return }
            self.queue.async {
                guard !self.stopped else { return }
                self.updatingAudio = false
                if let error {
                    self.failure("System audio could not be changed. " + error.localizedDescription)
                    return
                }
                self.hasAudio = enable
                self.applyAudio()
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async {
            guard !self.stopped else { return }
            self.tearDown()
            self.failure(error.localizedDescription)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard !stopped, source === stream else { return }
        if type == .audio {
            if sample.isValid && !suspended && !encodingPaused && wantsAudio && hasAudio,
               let pcm = Self.stereoPCM(sample) { audio(pcm) }
            return
        }
        guard type == .screen else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]], let status = attachments.first?[.status] as? Int,
           let state = SCFrameStatus(rawValue: status) {
            if state == .blank || state == .suspended || state == .stopped {
                suspendDisplay()
                return
            }
            if state == .idle { return }
        }
        guard sample.isValid, sample.dataReadiness == .ready, let image = sample.imageBuffer else { return }
        latest = image
        sendLatest()
    }

    private func sendLatest() {
        guard !encodingPaused, let encoder, let latest else { return }
        // Drop before encoding, never in the middle of a chain of P frames.
        // Coalesce stalled updates into the newest complete framebuffer.
        if inFlight >= 2 { pending = true; return }
        pending = false
        inFlight += 1
        let submittedGeneration = generation
        let now = ProcessInfo.processInfo.systemUptime
        var options: CFDictionary?
        if forceKeyframe || now - lastKeyframe >= 3 {
            options = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            forceKeyframe = false
            lastKeyframe = now
        }
        let pts = CMTime(seconds: now, preferredTimescale: 1_000_000_000)
        let status = VTCompressionSessionEncodeFrame(
            encoder, imageBuffer: latest, presentationTimeStamp: pts,
            duration: CMTime(value: 1, timescale: 30), frameProperties: options,
            infoFlagsOut: nil
        ) { [weak self] result, flags, sample in
            guard let self else { return }
            let packet = sample.flatMap(Self.avcc)
            self.queue.async {
                guard !self.stopped else { return }
                self.inFlight -= 1
                defer { if self.pending { self.sendLatest() } }
                guard submittedGeneration == self.generation else { return }
                if result != noErr {
                    self.forceKeyframe = true
                    self.failure("H.264 encoding failed (\(result)).")
                } else if let packet {
                    if self.suspended || !self.sentVideo {
                        guard packet.count > 4, packet[4] & 31 == 7 else {
                            self.forceKeyframe = true
                            return
                        }
                        self.sentVideo = true
                        if self.suspended {
                            self.suspended = false
                            self.onSuspended?(false)
                        }
                    }
                    self.video(packet)
                } else if !flags.contains(.frameDropped) {
                    self.failure("No H.264 payload was available.")
                } else {
                    self.forceKeyframe = true
                }
            }
        }
        if status != noErr {
            inFlight -= 1
            forceKeyframe = true
            failure("Could not submit the frame (\(status)).")
        }
    }

    private static func makeEncoder(width: Int, height: Int, bitrate: Int) throws -> VTCompressionSession {
        var session: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary
        func make(_ specification: CFDictionary?) -> OSStatus {
            VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                       codecType: kCMVideoCodecType_H264, encoderSpecification: specification,
                                       imageBufferAttributes: nil, compressedDataAllocator: nil,
                                       outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        }
        let useFallback = make(spec) != noErr
        if useFallback { _ = make(nil) }
        guard let session else { throw error("The H.264 encoder is unavailable.") }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        if useFallback {
            // An idle desktop may supply a single sample and no further deltas.
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: 30 as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        let status = VTCompressionSessionPrepareToEncodeFrames(session)
        if status != noErr {
            VTCompressionSessionInvalidate(session)
            throw error("The H.264 encoder could not start (\(status)).")
        }
        return session
    }

    // AVCC access unit. Prepend length-prefixed SPS and PPS to each keyframe
    // so a decoder can start or recover without a separate metadata channel.
    private static func avcc(_ sample: CMSampleBuffer) -> Data? {
        guard let block = sample.dataBuffer, let description = sample.formatDescription else { return nil }
        let count = CMBlockBufferGetDataLength(block)
        guard count > 0 else { return nil }
        var data = Data(capacity: count + 128)
        let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        if info?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true {
            for index in 0...1 {
                var pointer: UnsafePointer<UInt8>?
                var size = 0, header: Int32 = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    description, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: &header
                ) == noErr, let pointer, header == 4 else { return nil }
                var length = UInt32(size).bigEndian
                withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
                data.append(pointer, count: size)
            }
        }
        let offset = data.count
        data.count += count
        let status = data.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count,
                                       destination: raw.baseAddress!.advanced(by: offset))
        }
        return status == noErr ? data : nil
    }

    private static func stereoPCM(_ sample: CMSampleBuffer) -> Data? {
        guard let format = sample.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM, asbd.mSampleRate == 48_000,
              asbd.mChannelsPerFrame == 2, asbd.mBitsPerChannel == 32,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return nil }
        let frames = sample.numSamples
        guard frames > 0 else { return nil }
        return try? sample.withAudioBufferList { list, _ -> Data? in
            let planar = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
            let stride = planar ? 1 : 2
            let bytes = frames * stride * MemoryLayout<Float>.size
            guard list.count == (planar ? 2 : 1),
                  list.allSatisfy({ $0.mData != nil && $0.mDataByteSize >= bytes }) else { return nil }
            let left = list[0].mData!.assumingMemoryBound(to: Float.self)
            let right = planar ? list[1].mData!.assumingMemoryBound(to: Float.self) : left + 1
            var pcm = Data(count: frames * 4)
            pcm.withUnsafeMutableBytes { dest in
                let samples = dest.bindMemory(to: Int16.self)
                for i in 0..<frames {
                    samples[i * 2] = Int16(max(-1, min(1, left[i * stride])) * 32767).littleEndian
                    samples[i * 2 + 1] = Int16(max(-1, min(1, right[i * stride])) * 32767).littleEndian
                }
            }
            return pcm
        }
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "PocketDesk.Capture", code: 1, userInfo: [NSLocalizedDescriptionKey:message])
    }
}
