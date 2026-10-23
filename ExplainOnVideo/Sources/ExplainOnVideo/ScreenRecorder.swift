import AVFoundation
import CoreMedia
import ScreenCaptureKit

enum RecorderError: LocalizedError {
    case noFrames
    case writerFailed(String)

    var errorDescription: String? {
        switch self {
        case .noFrames:
            return "No frames were captured. Check the Screen Recording permission."
        case .writerFailed(let detail):
            return "Could not write the video: \(detail)"
        }
    }
}

/// Captura pantalla (y opcionalmente micrófono) con ScreenCaptureKit y lo escribe
/// en un archivo .mov (H.264 + AAC). Pausar descarta muestras y desplaza las marcas
/// de tiempo posteriores para que el vídeo final no tenga huecos.
final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Options {
        var filter: SCContentFilter
        var sourceRect: CGRect?          // en puntos, relativo a la pantalla
        var pixelSize: CGSize
        var videoBitrate: Int
        var microphoneID: String?        // nil = sin audio
        var outputURL: URL
        /// When set (and the microphone is on), the audio is also written to this .m4a file.
        var separateAudioURL: URL? = nil
    }

    struct Result {
        var videoURL: URL
        var audioURL: URL?
        /// Set when the separate audio file could not be written; the video is still fine.
        var audioError: String?
        /// Video frames skipped because the encoder input was not ready.
        var droppedVideoFrames: Int = 0
    }

    /// Set by the caller before `start(_:)`. It is copied into queue-owned state at start, and
    /// that copy is what gets called (on `queue`), at most once per recording, for capture
    /// stops or writer failures.
    var onStreamError: ((Error) -> Void)?

    private let queue = DispatchQueue(label: "explainonvideo.captura")
    /// Touched only by the caller of `start(_:)` / `stop()` (the main actor), never from `queue`.
    private var stream: SCStream?

    // Estado accedido solo desde `queue` (start/stop lo asignan con `queue.sync`).
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var audioWriter: AVAssetWriter?
    private var separateAudioInput: AVAssetWriterInput?
    private var errorHandler: ((Error) -> Void)?
    private var failed = false                 // fatal error already reported; ignore further samples
    private var separateAudioFailed = false    // stop feeding the .m4a; the video keeps recording
    private var droppedVideoFrames = 0
    // Audio waiting for its input to become ready, in order. Bounded so a stalled input can't grow it.
    private var pendingAudio: [CMSampleBuffer] = []
    private var pendingSeparateAudio: [CMSampleBuffer] = []
    private static let maxPendingAudio = 64
    private var sessionStarted = false
    private var paused = false
    private var pauseBeganAt: CMTime = .invalid
    private var pausedTotal: CMTime = .zero
    private var lastVideoPTS: CMTime = .negativeInfinity
    private var lastAudioPTS: CMTime = .negativeInfinity
    private var sessionStartPTS: CMTime = .invalid
    private var separateAudioStarted = false

    func start(_ options: Options) async throws {
        let width = Int(options.pixelSize.width)
        let height = Int(options.pixelSize.height)

        let writer = try AVAssetWriter(outputURL: options.outputURL, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: options.videoBitrate,
                AVVideoExpectedSourceFrameRateKey: VideoResolution.frameRate,
                AVVideoMaxKeyFrameIntervalKey: 60,
            ],
            // Matches the 709 matrix requested from SCStream below (sRGB shares 709 primaries).
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        video.expectsMediaDataInRealTime = true
        writer.add(video)

        func makeAudioInput() -> AVAssetWriterInput {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: VideoResolution.audioBitrate,
            ])
            input.expectsMediaDataInRealTime = true
            return input
        }

        var audio: AVAssetWriterInput?
        if options.microphoneID != nil {
            let input = makeAudioInput()
            writer.add(input)
            audio = input
        }
        guard writer.startWriting() else {
            throw RecorderError.writerFailed(writer.error?.localizedDescription ?? "unknown")
        }

        // From here on the .mov exists: any failure cancels both writers, detaches the stream
        // and deletes the files this call created before rethrowing.
        var audioWriter: AVAssetWriter?
        var stream: SCStream?
        do {
            // Separate audio-only file, fed with the same samples as the video's audio track.
            var separateAudio: AVAssetWriterInput?
            if options.microphoneID != nil, let audioURL = options.separateAudioURL {
                let fileWriter = try AVAssetWriter(outputURL: audioURL, fileType: .m4a)
                let input = makeAudioInput()
                fileWriter.add(input)
                guard fileWriter.startWriting() else {
                    throw RecorderError.writerFailed(fileWriter.error?.localizedDescription ?? "unknown")
                }
                audioWriter = fileWriter
                separateAudio = input
            }

            let config = SCStreamConfiguration()
            config.width = width
            config.height = height
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(VideoResolution.frameRate))
            // 4:2:0 video range is what H.264 encodes natively: ~1/2.7 the memory of BGRA per
            // frame and no per-frame RGB->YUV conversion in the encoder.
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            config.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
            config.colorSpaceName = CGColorSpace.sRGB
            config.showsCursor = true
            config.queueDepth = 4
            if let rect = options.sourceRect { config.sourceRect = rect }
            if let mic = options.microphoneID {
                config.captureMicrophone = true
                config.microphoneCaptureDeviceID = mic
            }

            let newStream = SCStream(filter: options.filter, configuration: config, delegate: self)
            stream = newStream
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if audio != nil {
                try newStream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
            }

            let errorHandler = onStreamError
            queue.sync {
                self.writer = writer
                self.videoInput = video
                self.audioInput = audio
                self.audioWriter = audioWriter
                self.separateAudioInput = separateAudio
                self.errorHandler = errorHandler
                self.failed = false
                self.separateAudioFailed = false
                self.droppedVideoFrames = 0
                self.pendingAudio = []
                self.pendingSeparateAudio = []
                self.sessionStarted = false
                self.paused = false
                self.pausedTotal = .zero
                self.lastVideoPTS = .negativeInfinity
                self.lastAudioPTS = .negativeInfinity
                self.sessionStartPTS = .invalid
                self.separateAudioStarted = false
            }
            self.stream = newStream
            try await newStream.startCapture()
        } catch {
            writer.cancelWriting()
            audioWriter?.cancelWriting()
            if let stream {
                try? stream.removeStreamOutput(self, type: .screen)
                try? stream.removeStreamOutput(self, type: .microphone)
            }
            self.stream = nil
            queue.sync {
                self.writer = nil
                self.videoInput = nil
                self.audioInput = nil
                self.audioWriter = nil
                self.separateAudioInput = nil
                self.errorHandler = nil
                self.pendingAudio = []
                self.pendingSeparateAudio = []
            }
            // Only the files this call started writing (an existing file makes startWriting fail).
            try? FileManager.default.removeItem(at: options.outputURL)
            if let audioWriter { try? FileManager.default.removeItem(at: audioWriter.outputURL) }
            throw error
        }
    }

    func pause() {
        queue.async {
            guard !self.paused else { return }
            self.paused = true
            self.pauseBeganAt = CMClockGetTime(CMClockGetHostTimeClock())
        }
    }

    func resume() {
        queue.async {
            guard self.paused else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if self.pauseBeganAt.isValid {
                self.pausedTotal = self.pausedTotal + (now - self.pauseBeganAt)
            }
            self.paused = false
        }
    }

    /// Stops capture and finishes the files.
    func stop() async throws -> Result {
        if let stream {
            try? await stream.stopCapture()
        }
        stream = nil

        let (writer, audioWriter, started, dropped): (AVAssetWriter?, AVAssetWriter?, Bool, Int) = queue.sync {
            self.errorHandler = nil   // nothing to report once we are stopping
            // Best effort: flush queued audio the inputs can still take, then finish.
            if !self.failed, self.writer?.status == .writing, let input = self.audioInput {
                _ = Self.drain(&self.pendingAudio, into: input)
            }
            if !self.separateAudioFailed, self.audioWriter?.status == .writing, let input = self.separateAudioInput {
                _ = Self.drain(&self.pendingSeparateAudio, into: input)
            }
            self.pendingAudio = []
            self.pendingSeparateAudio = []
            self.videoInput?.markAsFinished()
            self.audioInput?.markAsFinished()
            self.separateAudioInput?.markAsFinished()
            return (self.writer, self.audioWriter, self.sessionStarted, self.droppedVideoFrames)
        }
        guard let writer else { throw RecorderError.writerFailed("no writer") }
        guard started else {
            writer.cancelWriting()
            audioWriter?.cancelWriting()
            throw RecorderError.noFrames
        }
        await writer.finishWriting()
        if writer.status != .completed {
            audioWriter?.cancelWriting()
            throw RecorderError.writerFailed(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
        }

        var result = Result(videoURL: writer.outputURL, droppedVideoFrames: dropped)
        if let audioWriter {
            await audioWriter.finishWriting()
            if audioWriter.status == .completed {
                result.audioURL = audioWriter.outputURL
            } else {
                result.audioError = audioWriter.error?.localizedDescription ?? "status \(audioWriter.status.rawValue)"
            }
        }
        return result
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !failed, !paused, sampleBuffer.isValid, let writer else { return }
        if writer.status == .failed {
            reportWriterFailure(writer)
            return
        }
        guard writer.status == .writing else { return }

        switch type {
        case .screen:
            guard isCompleteFrame(sampleBuffer), let input = videoInput else { return }
            guard let buffer = shifted(sampleBuffer) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
            guard pts > lastVideoPTS else { return }
            if !sessionStarted {
                // Both files start at the first video frame, so they line up exactly.
                writer.startSession(atSourceTime: pts)
                if audioWriter?.status == .writing { audioWriter?.startSession(atSourceTime: pts) }
                sessionStartPTS = pts
                sessionStarted = true
            }
            guard input.isReadyForMoreMediaData else {
                droppedVideoFrames += 1
                return
            }
            if input.append(buffer) {
                lastVideoPTS = pts
            } else if writer.status == .failed {
                reportWriterFailure(writer)
            }
        case .microphone:
            guard sessionStarted, let input = audioInput else { return }
            guard let buffer = shifted(sampleBuffer) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
            guard pts > lastAudioPTS else { return }
            // Each sample is queued once, in PTS order; the queues are drained in order while
            // their input is ready, so nothing is appended out of order.
            lastAudioPTS = pts
            if let separate = separateAudioInput, let audioWriter, !separateAudioFailed {
                if audioWriter.status == .writing {
                    // An audio-only file starts at its first sample, so pad the gap between the
                    // first video frame and the first audio sample with silence to stay in sync.
                    if !separateAudioStarted {
                        separateAudioStarted = true
                        if sessionStartPTS.isValid, pts > sessionStartPTS,
                           let silence = silenceBuffer(like: buffer, from: sessionStartPTS, to: pts) {
                            Self.enqueue(silence, into: &pendingSeparateAudio)
                        }
                    }
                    Self.enqueue(buffer, into: &pendingSeparateAudio)
                    if !Self.drain(&pendingSeparateAudio, into: separate) { failSeparateAudio() }
                } else if audioWriter.status == .failed {
                    failSeparateAudio()
                }
            }
            Self.enqueue(buffer, into: &pendingAudio)
            if !Self.drain(&pendingAudio, into: input), writer.status == .failed {
                reportWriterFailure(writer)
            }
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.reportFailure(error) }
    }

    // MARK: - Utilidades

    /// Reports a fatal error once (on `queue`) and stops processing further samples.
    private func reportFailure(_ error: Error) {
        guard !failed else { return }
        failed = true
        pendingAudio = []
        pendingSeparateAudio = []
        errorHandler?(error)
    }

    private func reportWriterFailure(_ writer: AVAssetWriter) {
        reportFailure(RecorderError.writerFailed(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)"))
    }

    /// The separate .m4a failed: stop feeding it. The recording goes on; stop() reports audioError.
    private func failSeparateAudio() {
        separateAudioFailed = true
        pendingSeparateAudio = []
    }

    private static func enqueue(_ buffer: CMSampleBuffer, into pending: inout [CMSampleBuffer]) {
        // When full, drop the newest sample rather than reorder or drop the head (which may be
        // the leading silence that keeps the .m4a in sync).
        if pending.count < maxPendingAudio { pending.append(buffer) }
    }

    /// Appends queued buffers in order while `input` accepts them. Returns false if an append failed.
    private static func drain(_ pending: inout [CMSampleBuffer], into input: AVAssetWriterInput) -> Bool {
        var appended = 0
        defer { pending.removeFirst(appended) }
        while appended < pending.count, input.isReadyForMoreMediaData {
            guard input.append(pending[appended]) else {
                appended += 1   // never retry a rejected buffer
                return false
            }
            appended += 1
        }
        return true
    }

    private static let frameStatusKey = SCStreamFrameInfo.status.rawValue as CFString

    /// Reads the frame status with CF calls, avoiding a Swift dictionary bridge per frame.
    private func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false),
            CFArrayGetCount(attachments) > 0,
            let first = CFArrayGetValueAtIndex(attachments, 0)
        else { return false }
        let info = unsafeBitCast(first, to: CFDictionary.self)
        guard let value = CFDictionaryGetValue(info, Unmanaged.passUnretained(Self.frameStatusKey).toOpaque()) else {
            return false
        }
        let number = unsafeBitCast(value, to: CFNumber.self)
        guard CFGetTypeID(number) == CFNumberGetTypeID() else { return false }
        var raw = 0
        guard CFNumberGetValue(number, .nsIntegerType, &raw),
              let status = SCFrameStatus(rawValue: raw)
        else { return false }
        return status == .complete
    }

    /// Silent LPCM buffer in the same format as `template`, covering `start..<end`.
    private func silenceBuffer(like template: CMSampleBuffer, from start: CMTime, to end: CMTime) -> CMSampleBuffer? {
        guard let format = CMSampleBufferGetFormatDescription(template),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM, asbd.mSampleRate > 0, asbd.mBytesPerFrame > 0
        else { return nil }
        let frames = Int((end - start).seconds * asbd.mSampleRate)
        guard frames > 0 else { return nil }
        let nonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let channels = nonInterleaved ? Int(asbd.mChannelsPerFrame) : 1
        let length = frames * Int(asbd.mBytesPerFrame) * channels

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block) == noErr, let block,
            CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: length) == noErr
        else { return nil }

        var output: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: frames, presentationTimeStamp: start, packetDescriptions: nil,
            sampleBufferOut: &output) == noErr
        else { return nil }
        return output
    }

    /// Resta el tiempo total en pausa a las marcas de tiempo de la muestra.
    private func shifted(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer? {
        guard pausedTotal > .zero else { return sampleBuffer }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
        for i in timing.indices {
            timing[i].presentationTimeStamp = timing[i].presentationTimeStamp - pausedTotal
            if timing[i].decodeTimeStamp.isValid {
                timing[i].decodeTimeStamp = timing[i].decodeTimeStamp - pausedTotal
            }
        }
        var output: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timing,
            sampleBufferOut: &output
        )
        return output
    }
}
