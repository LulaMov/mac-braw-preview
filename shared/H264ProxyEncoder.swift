import Accelerate
import AudioToolbox
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

public enum H264ProxyEncoderError: Error, Equatable, Sendable, LocalizedError {
    case invalidDimensions
    case invalidFrameRate
    case invalidFrameCount
    case invalidPixelBufferSize
    case writerSetupFailed(String)
    case encodingFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidDimensions:
            return "Invalid video dimensions for H.264 proxy encoding."
        case .invalidFrameRate:
            return "Invalid frame rate for H.264 proxy encoding."
        case .invalidFrameCount:
            return "Invalid frame count for H.264 proxy encoding."
        case .invalidPixelBufferSize:
            return "RGBA frame buffer size does not match width * height * 4."
        case .writerSetupFailed(let detail):
            return "Failed to configure AVAssetWriter: \(detail)"
        case .encodingFailed(let detail):
            return "Failed while encoding H.264 proxy: \(detail)"
        case .cancelled:
            return "H.264 proxy encoding was cancelled."
        }
    }
}

public struct ProxyAudioSource {
    public let sampleRate: Int
    public let totalSampleFrames: Int64
    /// Reads up to `maxSampleFrames` starting at `startSampleFrame` and returns interleaved stereo Int16 LE PCM (`frames * 4` bytes).
    public let readStereoInt16Frames: (_ startSampleFrame: Int64, _ maxSampleFrames: Int) throws -> Data

    public init(
        sampleRate: Int,
        totalSampleFrames: Int64,
        readStereoInt16Frames: @escaping (_ startSampleFrame: Int64, _ maxSampleFrames: Int) throws -> Data
    ) {
        self.sampleRate = sampleRate
        self.totalSampleFrames = totalSampleFrames
        self.readStereoInt16Frames = readStereoInt16Frames
    }
}

private final class BoundedFrameQueue: @unchecked Sendable {
    struct Item {
        let index: Int64
        let buffer: CVPixelBuffer
    }

    private let lock = NSLock()
    private let emptySlots: DispatchSemaphore
    private let filledSlots: DispatchSemaphore
    private var items: [Item] = []
    private var producerError: Error?
    private var closed = false

    init(capacity: Int) {
        self.emptySlots = DispatchSemaphore(value: max(1, capacity))
        self.filledSlots = DispatchSemaphore(value: 0)
    }

    func push(_ item: Item, isCancelled: () -> Bool) -> Bool {
        while emptySlots.wait(timeout: .now() + .milliseconds(20)) == .timedOut {
            if isCancelled() || isClosed {
                return false
            }
        }
        lock.lock()
        if closed {
            lock.unlock()
            emptySlots.signal()
            return false
        }
        items.append(item)
        lock.unlock()
        filledSlots.signal()
        return true
    }

    func finish(error: Error? = nil) {
        lock.lock()
        if let error, producerError == nil {
            producerError = error
        }
        closed = true
        lock.unlock()
        filledSlots.signal()
    }

    func abort() {
        lock.lock()
        closed = true
        items.removeAll()
        lock.unlock()
        emptySlots.signal()
        filledSlots.signal()
    }

    func pop() throws -> Item? {
        while true {
            filledSlots.wait()
            lock.lock()
            if !items.isEmpty {
                let item = items.removeFirst()
                lock.unlock()
                emptySlots.signal()
                return item
            }
            if closed {
                let err = producerError
                lock.unlock()
                if let err { throw err }
                return nil
            }
            lock.unlock()
        }
    }

    private var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }
}

private final class UncheckedStreamClosure: @unchecked Sendable {
    let run: (Int64, (UnsafeRawBufferPointer) throws -> Void) throws -> Void
    init(_ run: @escaping (Int64, (UnsafeRawBufferPointer) throws -> Void) throws -> Void) {
        self.run = run
    }
}

private final class UncheckedPixelBufferPoolBox: @unchecked Sendable {
    let pool: CVPixelBufferPool
    init(_ pool: CVPixelBufferPool) {
        self.pool = pool
    }
}

public enum H264ProxyEncoder {
    public static let scrubbingLoopFrameRate: Double = 6.0

    /// Converts tightly packed 8-bit RGBA pixels to 8-bit BGRA pixels using hardware-accelerated vImage.
    public static func convertRGBAToBGRA(
        rgba: UnsafeRawBufferPointer,
        bgra: UnsafeMutableRawBufferPointer,
        width: Int,
        height: Int,
        bgraBytesPerRow: Int
    ) throws {
        guard width > 0, height > 0 else {
            throw H264ProxyEncoderError.invalidDimensions
        }
        let srcBytesPerRow = width * 4
        guard rgba.count >= srcBytesPerRow * height,
              bgraBytesPerRow >= srcBytesPerRow,
              bgra.count >= bgraBytesPerRow * height,
              let srcBase = rgba.baseAddress,
              let dstBase = bgra.baseAddress else {
            throw H264ProxyEncoderError.invalidPixelBufferSize
        }

        var srcBuf = vImage_Buffer(
            data: UnsafeMutableRawPointer(mutating: srcBase),
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: srcBytesPerRow
        )
        var dstBuf = vImage_Buffer(
            data: dstBase,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: bgraBytesPerRow
        )
        let permuteMap: [UInt8] = [2, 1, 0, 3]
        let err = vImagePermuteChannels_ARGB8888(&srcBuf, &dstBuf, permuteMap, vImage_Flags(kvImageNoFlags))
        guard err == kvImageNoError else {
            throw H264ProxyEncoderError.encodingFailed("vImagePermuteChannels failed with code \(err)")
        }
    }

    public static func encodeMP4(
        outputURL: URL,
        width: Int,
        height: Int,
        frameRate: Double,
        frameCount: Int64,
        provideRGBAFrame: (Int64) throws -> Data
    ) throws {
        try encodeMP4FromRawBuffers(
            outputURL: outputURL,
            width: width,
            height: height,
            frameRate: frameRate,
            frameCount: frameCount
        ) { frameIndex, consume in
            let data = try provideRGBAFrame(frameIndex)
            try data.withUnsafeBytes { raw in
                try consume(raw)
            }
        }
    }

    public static func encodeMP4FromRawBuffers(
        outputURL: URL,
        width: Int,
        height: Int,
        frameRate: Double,
        frameCount: Int64,
        maxKeyFrameInterval: Int? = nil,
        streamFrame: (Int64, (UnsafeRawBufferPointer) throws -> Void) throws -> Void
    ) throws {
        try encodeTwoStageMP4FromRawBuffers(
            fullOutputURL: outputURL,
            quickOutputURL: nil,
            quickFrameCount: nil,
            width: width,
            height: height,
            frameRate: frameRate,
            frameCount: frameCount,
            audioSource: nil,
            maxKeyFrameInterval: maxKeyFrameInterval,
            onQuickReady: {},
            onProgress: { _, _ in },
            isCancelled: { false },
            streamFrame: streamFrame
        )
    }

    /// Single-pass pipelined H.264 (+ optional stereo AAC) encoder supporting two-stage atomic fast-start output.
    public static func encodeTwoStageMP4FromRawBuffers(
        fullOutputURL: URL,
        quickOutputURL: URL?,
        quickFrameCount: Int64?,
        width: Int,
        height: Int,
        frameRate: Double,
        frameCount: Int64,
        audioSource: ProxyAudioSource? = nil,
        maxKeyFrameInterval: Int? = nil,
        onQuickReady: () throws -> Void,
        onProgress: (Int64, Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool,
        streamFrame: (Int64, (UnsafeRawBufferPointer) throws -> Void) throws -> Void
    ) throws {
        guard width >= 2, height >= 2, width % 2 == 0, height % 2 == 0 else {
            throw H264ProxyEncoderError.invalidDimensions
        }
        guard frameRate.isFinite, frameRate > 0 else {
            throw H264ProxyEncoderError.invalidFrameRate
        }
        guard frameCount > 0 else {
            throw H264ProxyEncoderError.invalidFrameCount
        }

        let validAudioSource: ProxyAudioSource?
        if let audioSource, audioSource.sampleRate > 0, audioSource.totalSampleFrames > 0 {
            validAudioSource = audioSource
        } else {
            validAudioSource = nil
        }

        let effectiveQuickCount: Int64?
        if let quickOutputURL, let qCount = quickFrameCount, qCount > 0, qCount < frameCount {
            _ = quickOutputURL
            effectiveQuickCount = qCount
        } else {
            effectiveQuickCount = nil
        }

        let fullPipeline = try makeWriterPipeline(
            outputURL: fullOutputURL,
            width: width,
            height: height,
            frameRate: frameRate,
            audioSampleRate: validAudioSource?.sampleRate,
            maxKeyFrameInterval: maxKeyFrameInterval
        )
        let quickPipeline: WriterPipeline?
        if let quickOutputURL, effectiveQuickCount != nil {
            quickPipeline = try makeWriterPipeline(
                outputURL: quickOutputURL,
                width: width,
                height: height,
                frameRate: frameRate,
                audioSampleRate: validAudioSource?.sampleRate,
                maxKeyFrameInterval: maxKeyFrameInterval
            )
        } else {
            quickPipeline = nil
        }

        guard let pool = fullPipeline.adaptor.pixelBufferPool else {
            fullPipeline.writer.cancelWriting()
            quickPipeline?.writer.cancelWriting()
            throw H264ProxyEncoderError.encodingFailed("Pixel buffer pool unavailable.")
        }

        let timescale = CMTimeScale(max(1, Int32((frameRate * 1000.0).rounded())))
        let queue = BoundedFrameQueue(capacity: 3)
        let poolBox = UncheckedPixelBufferPoolBox(pool)

        let fullMaxAudioSamples: Int64
        let quickMaxAudioSamples: Int64
        if let validAudioSource {
            let sr = Double(validAudioSource.sampleRate)
            fullMaxAudioSamples = min(
                validAudioSource.totalSampleFrames,
                max(1, Int64((Double(frameCount) / frameRate * sr).rounded()))
            )
            if let qCount = effectiveQuickCount {
                quickMaxAudioSamples = min(
                    fullMaxAudioSamples,
                    max(1, Int64((Double(qCount) / frameRate * sr).rounded()))
                )
            } else {
                quickMaxAudioSamples = 0
            }
        } else {
            fullMaxAudioSamples = 0
            quickMaxAudioSamples = 0
        }

        var quickAudioCursor: Int64 = 0
        var fullAudioCursor: Int64 = 0
        var quickAudioFinished = (validAudioSource == nil)
        var fullAudioFinished = (validAudioSource == nil)
        var quickFinalized = false

        func pumpReadyAudio(
            pipeline: WriterPipeline,
            cursor: inout Int64,
            audioFinished: inout Bool,
            capSamples: Int64,
            totalMaxSamples: Int64
        ) throws {
            guard !audioFinished,
                  let audio = validAudioSource,
                  let audioInput = pipeline.audioInput,
                  let fmt = pipeline.audioFormatDescription else {
                return
            }
            if cursor >= totalMaxSamples {
                audioInput.markAsFinished()
                audioFinished = true
                return
            }
            let effectiveCap = min(capSamples, totalMaxSamples)
            while cursor < effectiveCap && audioInput.isReadyForMoreMediaData {
                if isCancelled() {
                    throw H264ProxyEncoderError.cancelled
                }
                if pipeline.writer.status == .failed || pipeline.writer.status == .cancelled {
                    throw H264ProxyEncoderError.encodingFailed(pipeline.writer.error?.localizedDescription ?? "writer aborted")
                }
                let wantFrames = min(4096, Int(effectiveCap - cursor))
                guard wantFrames > 0 else { break }
                let stereoPCM = try audio.readStereoInt16Frames(cursor, wantFrames)
                let actualFrames = stereoPCM.count / 4
                guard actualFrames > 0 else {
                    cursor = totalMaxSamples
                    audioInput.markAsFinished()
                    audioFinished = true
                    return
                }
                let sampleBuf = try makeAudioSampleBuffer(
                    stereoInt16Data: stereoPCM,
                    sampleFrameCount: actualFrames,
                    presentationSampleOffset: cursor,
                    sampleRate: audio.sampleRate,
                    formatDescription: fmt
                )
                guard audioInput.append(sampleBuf) else {
                    throw H264ProxyEncoderError.encodingFailed(
                        pipeline.writer.error?.localizedDescription ?? "append audio sampleBuffer failed"
                    )
                }
                cursor += Int64(actualFrames)
            }
            if cursor >= totalMaxSamples && !audioFinished {
                audioInput.markAsFinished()
                audioFinished = true
            }
        }

        func drainRemainingAudioAndFinish(
            pipeline: WriterPipeline,
            cursor: inout Int64,
            audioFinished: inout Bool,
            totalMaxSamples: Int64,
            endTime: CMTime
        ) throws {
            // Mark video finished FIRST so AVAssetWriter's interleaver never holds back remaining audio packets.
            pipeline.input.markAsFinished()

            if !audioFinished, let audioInput = pipeline.audioInput {
                while !audioFinished && cursor < totalMaxSamples {
                    if isCancelled() {
                        throw H264ProxyEncoderError.cancelled
                    }
                    if pipeline.writer.status == .failed || pipeline.writer.status == .cancelled {
                        throw H264ProxyEncoderError.encodingFailed(pipeline.writer.error?.localizedDescription ?? "writer aborted")
                    }
                    if audioInput.isReadyForMoreMediaData {
                        try pumpReadyAudio(
                            pipeline: pipeline,
                            cursor: &cursor,
                            audioFinished: &audioFinished,
                            capSamples: totalMaxSamples,
                            totalMaxSamples: totalMaxSamples
                        )
                    } else {
                        Thread.sleep(forTimeInterval: 0.001)
                    }
                }
                if !audioFinished {
                    audioInput.markAsFinished()
                    audioFinished = true
                }
            }

            pipeline.writer.endSession(atSourceTime: endTime)
            let semaphore = DispatchSemaphore(value: 0)
            pipeline.writer.finishWriting {
                semaphore.signal()
            }
            semaphore.wait()

            guard pipeline.writer.status == .completed else {
                let reason = pipeline.writer.error?.localizedDescription ?? "writer finished with status \(pipeline.writer.status.rawValue)"
                throw H264ProxyEncoderError.encodingFailed(reason)
            }
        }

        let callerQoS = DispatchQoS.QoSClass(rawValue: qos_class_self()) ?? .userInitiated
        let producerQoS: DispatchQoS.QoSClass = (callerQoS == .unspecified) ? .userInitiated : callerQoS

        try withoutActuallyEscaping(streamFrame) { escapingStream in
            let streamBox = UncheckedStreamClosure(escapingStream)
            let producerDone = DispatchSemaphore(value: 0)

            // Producer thread matches caller QoS (.userInitiated in foreground, .utility in prewarm) to avoid priority inversion.
            DispatchQueue.global(qos: producerQoS).async {
                defer { producerDone.signal() }
                do {
                    for frameIndex in 0..<frameCount {
                        if isCancelled() {
                            queue.finish(error: H264ProxyEncoderError.cancelled)
                            return
                        }
                        var pixelBufferOut: CVPixelBuffer?
                        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, poolBox.pool, &pixelBufferOut)
                        guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOut else {
                            throw H264ProxyEncoderError.encodingFailed("CVPixelBufferPoolCreatePixelBuffer failed (\(status)).")
                        }
                        try streamBox.run(frameIndex) { rgbaRaw in
                            CVPixelBufferLockBaseAddress(pixelBuffer, [])
                            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
                            guard let dstBase = CVPixelBufferGetBaseAddress(pixelBuffer) else {
                                throw H264ProxyEncoderError.encodingFailed("CVPixelBuffer base address is nil.")
                            }
                            let dstBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
                            let dstBuffer = UnsafeMutableRawBufferPointer(start: dstBase, count: dstBytesPerRow * height)
                            try convertRGBAToBGRA(
                                rgba: rgbaRaw,
                                bgra: dstBuffer,
                                width: width,
                                height: height,
                                bgraBytesPerRow: dstBytesPerRow
                            )
                        }
                        if !queue.push(.init(index: frameIndex, buffer: pixelBuffer), isCancelled: isCancelled) {
                            queue.finish(error: H264ProxyEncoderError.cancelled)
                            return
                        }
                    }
                    queue.finish()
                } catch {
                    queue.finish(error: error)
                }
            }

            do {
                while let item = try queue.pop() {
                    if isCancelled() {
                        throw H264ProxyEncoderError.cancelled
                    }
                    let pts = CMTime(value: item.index * 1000, timescale: timescale)

                    // Keep audio ~0.5s ahead of video PTS whenever audioInput is ready, and pump audio while waiting on videoInput.
                    let audioLeadTarget: Int64
                    if let audio = validAudioSource {
                        audioLeadTarget = Int64(((Double(item.index) / frameRate + 0.5) * Double(audio.sampleRate)).rounded())
                    } else {
                        audioLeadTarget = 0
                    }

                    if let qp = quickPipeline, let qCount = effectiveQuickCount, item.index < qCount {
                        let qCap = min(quickMaxAudioSamples, audioLeadTarget)
                        try pumpReadyAudio(
                            pipeline: qp,
                            cursor: &quickAudioCursor,
                            audioFinished: &quickAudioFinished,
                            capSamples: qCap,
                            totalMaxSamples: quickMaxAudioSamples
                        )
                        try appendPixelBuffer(
                            item.buffer,
                            pts: pts,
                            pipeline: qp,
                            frameIndex: item.index,
                            isCancelled: isCancelled,
                            whileWaitingForVideo: {
                                try pumpReadyAudio(
                                    pipeline: qp,
                                    cursor: &quickAudioCursor,
                                    audioFinished: &quickAudioFinished,
                                    capSamples: quickMaxAudioSamples,
                                    totalMaxSamples: quickMaxAudioSamples
                                )
                            }
                        )
                    }

                    let fCap = min(fullMaxAudioSamples, audioLeadTarget)
                    try pumpReadyAudio(
                        pipeline: fullPipeline,
                        cursor: &fullAudioCursor,
                        audioFinished: &fullAudioFinished,
                        capSamples: fCap,
                        totalMaxSamples: fullMaxAudioSamples
                    )
                    try appendPixelBuffer(
                        item.buffer,
                        pts: pts,
                        pipeline: fullPipeline,
                        frameIndex: item.index,
                        isCancelled: isCancelled,
                        whileWaitingForVideo: {
                            try pumpReadyAudio(
                                pipeline: fullPipeline,
                                cursor: &fullAudioCursor,
                                audioFinished: &fullAudioFinished,
                                capSamples: fullMaxAudioSamples,
                                totalMaxSamples: fullMaxAudioSamples
                            )
                        }
                    )

                    if let qp = quickPipeline, let qCount = effectiveQuickCount, item.index == qCount - 1 {
                        let quickEnd = CMTime(value: qCount * 1000, timescale: timescale)
                        try drainRemainingAudioAndFinish(
                            pipeline: qp,
                            cursor: &quickAudioCursor,
                            audioFinished: &quickAudioFinished,
                            totalMaxSamples: quickMaxAudioSamples,
                            endTime: quickEnd
                        )
                        quickFinalized = true
                        try onQuickReady()
                    }

                    onProgress(item.index + 1, frameCount)
                }
                producerDone.wait()
            } catch {
                queue.abort()
                producerDone.wait()
                if !quickFinalized {
                    quickPipeline?.writer.cancelWriting()
                }
                fullPipeline.writer.cancelWriting()
                throw error
            }
        }

        let fullEnd = CMTime(value: frameCount * 1000, timescale: timescale)
        try drainRemainingAudioAndFinish(
            pipeline: fullPipeline,
            cursor: &fullAudioCursor,
            audioFinished: &fullAudioFinished,
            totalMaxSamples: fullMaxAudioSamples,
            endTime: fullEnd
        )
    }

    // MARK: - Private helpers

    private struct WriterPipeline {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let audioInput: AVAssetWriterInput?
        let audioFormatDescription: CMAudioFormatDescription?
    }

    private static func makeWriterPipeline(
        outputURL: URL,
        width: Int,
        height: Int,
        frameRate: Double,
        audioSampleRate: Int?,
        maxKeyFrameInterval: Int? = nil
    ) throws -> WriterPipeline {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        } catch {
            throw H264ProxyEncoderError.writerSetupFailed(error.localizedDescription)
        }
        writer.shouldOptimizeForNetworkUse = true

        let pixels = Double(width * height)
        let targetBitrate = Int(min(16_000_000.0, max(2_000_000.0, (pixels / (1280.0 * 720.0)) * 6_000_000.0)))

        var compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: targetBitrate,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoAllowFrameReorderingKey: false,
            AVVideoExpectedSourceFrameRateKey: frameRate,
        ]
        if let interval = maxKeyFrameInterval, interval > 0 {
            compressionProps[AVVideoMaxKeyFrameIntervalKey] = interval
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compressionProps,
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false

        let pixelBufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelBufferAttrs
        )

        guard writer.canAdd(input) else {
            throw H264ProxyEncoderError.writerSetupFailed("AVAssetWriter cannot add H.264 video input.")
        }
        writer.add(input)

        var createdAudioInput: AVAssetWriterInput?
        var createdAudioFmt: CMAudioFormatDescription?
        if let sampleRate = audioSampleRate, sampleRate > 0 {
            var asbd = AudioStreamBasicDescription(
                mSampleRate: Float64(sampleRate),
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 4,
                mFramesPerPacket: 1,
                mBytesPerFrame: 4,
                mChannelsPerFrame: 2,
                mBitsPerChannel: 16,
                mReserved: 0
            )
            var fmt: CMAudioFormatDescription?
            let fmtStatus = CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &fmt
            )
            guard fmtStatus == noErr, let validFmt = fmt else {
                throw H264ProxyEncoderError.writerSetupFailed("CMAudioFormatDescriptionCreate failed (\(fmtStatus)).")
            }

            var stereoLayout = AudioChannelLayout()
            stereoLayout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
            let layoutData = Data(bytes: &stereoLayout, count: MemoryLayout<AudioChannelLayout>.size)
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 2,
                AVChannelLayoutKey: layoutData,
                AVEncoderBitRateKey: 192_000,
            ]
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings, sourceFormatHint: validFmt)
            aInput.expectsMediaDataInRealTime = false
            guard writer.canAdd(aInput) else {
                throw H264ProxyEncoderError.writerSetupFailed("AVAssetWriter cannot add stereo AAC audio input.")
            }
            writer.add(aInput)
            createdAudioInput = aInput
            createdAudioFmt = validFmt
        }

        guard writer.startWriting() else {
            let reason = writer.error?.localizedDescription ?? "unknown startWriting failure"
            throw H264ProxyEncoderError.writerSetupFailed(reason)
        }
        writer.startSession(atSourceTime: .zero)
        return WriterPipeline(
            writer: writer,
            input: input,
            adaptor: adaptor,
            audioInput: createdAudioInput,
            audioFormatDescription: createdAudioFmt
        )
    }

    private static func makeAudioSampleBuffer(
        stereoInt16Data: Data,
        sampleFrameCount: Int,
        presentationSampleOffset: Int64,
        sampleRate: Int,
        formatDescription: CMAudioFormatDescription
    ) throws -> CMSampleBuffer {
        let byteLen = sampleFrameCount * 4
        var blockBufferOut: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteLen,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteLen,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBufferOut
        )
        guard status == kCMBlockBufferNoErr, let blockBuffer = blockBufferOut else {
            throw H264ProxyEncoderError.encodingFailed("CMBlockBufferCreateWithMemoryBlock failed (\(status)).")
        }

        status = stereoInt16Data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteLen
            )
        }
        guard status == kCMBlockBufferNoErr else {
            throw H264ProxyEncoderError.encodingFailed("CMBlockBufferReplaceDataBytes failed (\(status)).")
        }

        var sampleBufferOut: CMSampleBuffer?
        let pts = CMTime(value: presentationSampleOffset, timescale: CMTimeScale(sampleRate))
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: CMItemCount(sampleFrameCount),
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBufferOut
        )
        guard status == noErr, let sampleBuffer = sampleBufferOut else {
            throw H264ProxyEncoderError.encodingFailed("CMAudioSampleBufferCreateReadyWithPacketDescriptions failed (\(status)).")
        }
        return sampleBuffer
    }

    private static func appendPixelBuffer(
        _ pixelBuffer: CVPixelBuffer,
        pts: CMTime,
        pipeline: WriterPipeline,
        frameIndex: Int64,
        isCancelled: () -> Bool,
        whileWaitingForVideo: () throws -> Void = {}
    ) throws {
        while !pipeline.input.isReadyForMoreMediaData {
            if isCancelled() {
                throw H264ProxyEncoderError.cancelled
            }
            if pipeline.writer.status == .failed || pipeline.writer.status == .cancelled {
                throw H264ProxyEncoderError.encodingFailed(pipeline.writer.error?.localizedDescription ?? "writer aborted")
            }
            try whileWaitingForVideo()
            if !pipeline.input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.001)
            }
        }
        guard pipeline.adaptor.append(pixelBuffer, withPresentationTime: pts) else {
            throw H264ProxyEncoderError.encodingFailed(
                pipeline.writer.error?.localizedDescription ?? "append pixelBuffer failed at frame \(frameIndex)"
            )
        }
    }
}
