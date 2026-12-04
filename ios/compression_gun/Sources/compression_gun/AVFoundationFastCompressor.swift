//
//  AVFoundationFastCompressor.swift
//  compression_gun
//
//  Approach 4: AVFoundation (AVAssetReader + AVAssetWriter, hardware H.264, no FFmpeg).
//  HDR works like Approach 1's "GPU HDR->SDR" path: the reader converts HDR -> SDR BT.709 and
//  shrinks to 720p in one GPU step (same job as FFmpeg's scale_vt). The composition is only a fallback.
//
//  Differences from Approach 3 (AVFoundationCompressor):
//    1. SDR video skips AVVideoComposition and is read directly with AVAssetReaderTrackOutput:
//       no extra render pass per frame, colors passed through unchanged.
//       Rotation is kept as metadata on the output track (input.transform).
//    2. SDR above 30 fps (60 fps, slo-mo): extra frames are dropped manually (FrameLimiter)
//       before they reach the encoder.
//    3. HDR: the reader converts HDR → SDR and resizes (AVVideoColorPropertiesKey + output size).
//       AVVideoComposition is used only if that fails (fallback, 480p).
//    4. HDR 60 fps: frames no other frame needs are skipped before decoding (like ffmpeg
//       "-skip_frame noref"), so only ~30 fps are decoded and converted instead of 60.
//    5. H.264 High profile (Approach 3 uses Main 3.1): better quality at the same bitrate.
//  Bypass rules, bitrate rules, audio settings, fallback attempt and cancellation are unchanged.
//
//  Which path a video takes:
//    HDR ≥ 60 fps    → compressed frames → skip non-reference frames → VideoToolbox decodes,
//                      converts HDR → SDR and resizes (FrameDecoder) + FrameLimiter
//    HDR other       → track output, HDR → SDR + resize in the reader (+ FrameLimiter if > 30 fps)
//    HDR, retry      → composition (tone map + fps cap), 480p
//    SDR ≤ 30 fps    → track output
//    SDR > 30 fps    → track output + FrameLimiter
//

import AVFoundation
import Foundation
import VideoToolbox
import os

struct AVFoundationFastCompressor: Sendable {

    static let shared = AVFoundationFastCompressor()
    init() {}

    private static let logger = Logger(
        subsystem: "com.cavernlabs.compression.gun",
        category: "AVFoundationFastCompressor"
    )

    // MARK: - Constants (same values as Android `VideoCompressionObject`)

    private enum Config {
        static let targetVideoBitrateKbps = 2200
        static let targetAudioBitrateKbps = 128
        static let minAudioBitrateKbps = 64  // iOS AAC encoder rejects very low bitrates
        static let maxFps: Double = 30
        static let maxShortSide: CGFloat = 720
        static let hdrFallbackMaxShortSide: CGFloat = 480
        static let maxAudioSampleRate: Double = 48_000
        static let skipCompressionMaxBytes: Int64 = 3 * 1024 * 1024
        static let keyframeIntervalSeconds: Double = 2
    }

    // MARK: - Error

    private struct AVCompressionError: LocalizedError {
        let title: String
        var errorDescription: String? { title }
    }

    // MARK: - Public API (same shape as the other approaches)

    struct CompressionResult {
        let outputURL: URL
        /// Which path produced the file.
        let encoder: String
        /// True when the original file was copied instead of re-encoded.
        let usedOriginal: Bool
        let duration: TimeInterval
    }

    /// - Parameter onProgress: 0...100, called from a background queue (same as the other approaches).
    /// Supports Task cancellation (the partial output is deleted and `CancellationError` is thrown).
    func compressVideo(
        inputURL: URL,
        outputURL: URL,
        onProgress: (@Sendable (Float) -> Void)? = nil
    ) async throws -> CompressionResult {

        let started = Date()
        let reporter = ProgressReporter(
            queue: DispatchQueue(label: "avfoundation.fast.progress"),
            handler: { progress in onProgress?(Float(progress.completedUnitCount)) }
        )

        do {
            let outcome = try await compress(source: inputURL, destination: outputURL, reporter: reporter)
            return CompressionResult(
                outputURL: outputURL,
                encoder: outcome.label,
                usedOriginal: outcome.usedOriginal,
                duration: Date().timeIntervalSince(started)
            )
        } catch {
            removeFileIfExists(at: outputURL)
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    // MARK: - Main Flow

    private struct Outcome {
        let label: String
        let usedOriginal: Bool
    }

    private func compress(source: URL, destination: URL, reporter: ProgressReporter) async throws -> Outcome {
        try Task.checkCancellation()
        try validateSourceFile(source)
        let info = try await loadSourceInfo(from: source)
        removeFileIfExists(at: destination)

        // Already good enough → just copy it.
        if canBypassCompression(info) {
            try copyFile(from: source, to: destination)
            reporter.report(percent: 100)
            return Outcome(label: "Bypassed (original copied)", usedOriginal: true)
        }

        // Attempt 1: normal settings. Attempt 2: lighter settings (baseline profile, smaller HDR size).
        var label: String
        do {
            let skippedInDecoder = try await encode(
                info: info,
                destination: destination,
                isFallback: false,
                reporter: reporter
            )
            label = pathLabel(for: info, skippedInDecoder: skippedInDecoder)
        } catch is CancellationError {
            throw CancellationError()  // a cancel must not start the fallback attempt
        } catch {
            Self.logger.warning(
                "Primary compression failed (\(error.localizedDescription)), retrying with fallback settings..."
            )
            removeFileIfExists(at: destination)
            try await encode(info: info, destination: destination, isFallback: true, reporter: reporter)
            label = pathLabel(for: info, isFallback: true) + " • fallback (baseline profile)"
        }

        guard fileSize(at: destination) > 0 else {
            throw AVCompressionError(title: "Compression produced an empty file")
        }

        let reverted = revertIfOutputExpanded(source: source, destination: destination, isHdr: info.isHdr)
        reporter.report(percent: 100)
        return Outcome(
            label: reverted ? "Original kept (output was not smaller)" : label,
            usedOriginal: reverted
        )
    }

    /// Short description of the path used.
    private func pathLabel(
        for info: SourceVideoInfo,
        isFallback: Bool = false,
        skippedInDecoder: Bool = false
    ) -> String {
        if info.isHdr && isFallback { return "AVFoundation: HDR → composition (tone map, 480p)" }
        if skippedInDecoder { return "AVFoundation: HDR → SDR in decoder (GPU) + skip non-reference frames" }
        let skip = info.isHighFps ? " + frame skip" : ""
        if info.isHdr { return "AVFoundation: HDR → SDR in reader (GPU)" + skip }
        return "AVFoundation: SDR → track output" + skip
    }

    private func validateSourceFile(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path), fileSize(at: url) > 0 else {
            throw AVCompressionError(
                title: "Source video file does not exist or is empty: \(url.lastPathComponent)"
            )
        }
    }

    // MARK: - Bypass Rules

    private func canBypassCompression(_ info: SourceVideoInfo) -> Bool {
        if info.isHdr || info.isHighFps || !info.isH264 || !info.isStandardResolution {
            return false
        }
        // Skip files that are already small, or already within our target bitrate despite being larger.
        return info.isSmallFile || isAlreadyWithinTargetBitrate(info)
    }

    private func isAlreadyWithinTargetBitrate(_ info: SourceVideoInfo) -> Bool {
        let videoCeiling = targetBitrateCeilingKbps(width: info.width, height: info.height)
        let videoWithinTarget = (1...videoCeiling).contains(info.videoBitrateKbps)
        let audioWithinTarget =
            !info.hasAudio || (1...Config.targetAudioBitrateKbps).contains(info.audio.bitrateKbps)
        return videoWithinTarget && audioWithinTarget
    }

    // MARK: - Encoding

    /// Runs one full read → encode → write pass. Throws if anything fails.
    /// Returns true when non-reference frames were skipped before decoding (HDR 60 fps path).
    @discardableResult
    private func encode(
        info: SourceVideoInfo,
        destination: URL,
        isFallback: Bool,
        reporter: ProgressReporter
    ) async throws -> Bool {
        let settings = try makeEncodeSettings(for: info, isFallback: isFallback)
        let job = try await makeEncodeJob(info: info, destination: destination, settings: settings)
        try job.start()

        let duration = info.durationSeconds

        // SDR above 30 fps: keep at most 30 frames per second, drop the rest before encoding.
        let limiter = (info.isHighFps && !settings.useComposition) ? FrameLimiter(fps: Config.maxFps) : nil

        // Cancellation: `job.cancel()` only sets a flag; the pumps notice it, stop appending
        // and mark their inputs finished, and then `finish` cancels the reader and writer safely.
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                let group = DispatchGroup()

                pump(
                    job.video,
                    queue: DispatchQueue(label: "compress.fast.video"),
                    group: group,
                    shouldStop: { job.isCancelled },
                    shouldAppend: { sample in
                        limiter?.shouldKeep(CMSampleBufferGetPresentationTimeStamp(sample)) ?? true
                    },
                    onAppend: { sample in
                        reporter.report(
                            time: CMSampleBufferGetPresentationTimeStamp(sample),
                            duration: duration
                        )
                    }
                )
                if let audio = job.audio {
                    pump(
                        audio,
                        queue: DispatchQueue(label: "compress.fast.audio"),
                        group: group,
                        shouldStop: { job.isCancelled }
                    )
                }

                // Video and audio are both done → check for errors and finalize the file.
                group.notify(queue: .global(qos: .userInitiated)) {
                    job.finish { result in continuation.resume(with: result) }
                }
            }
        } onCancel: {
            job.cancel()
        }
        return job.video.decoder != nil
    }

    /// Copies samples from reader to writer until the source runs out, the writer refuses a sample,
    /// or the task is cancelled. `shouldAppend` can skip samples (used to drop frames).
    /// Errors are not handled here. `EncodeJob.finish` checks reader/writer status once both pumps end.
    private func pump(
        _ pipe: SamplePipe,
        queue: DispatchQueue,
        group: DispatchGroup,
        shouldStop: @escaping @Sendable () -> Bool,
        shouldAppend: @escaping @Sendable (CMSampleBuffer) -> Bool = { _ in true },
        onAppend: @escaping @Sendable (CMSampleBuffer) -> Void = { _ in }
    ) {
        group.enter()
        pipe.input.requestMediaDataWhenReady(on: queue) {
            while pipe.input.isReadyForMoreMediaData {
                // Cancelled, or end of source (or reader problem).
                guard !shouldStop(), let sample = pipe.nextSample() else {
                    pipe.input.markAsFinished()
                    group.leave()
                    return
                }

                // Dropped frame: never reaches the writer.
                guard shouldAppend(sample) else { continue }

                // Writer refused the sample (writer failed).
                guard pipe.input.append(sample) else {
                    pipe.input.markAsFinished()
                    group.leave()
                    return
                }
                onAppend(sample)
            }
        }
    }

    // MARK: - Encode Settings

    private struct EncodeSettings {
        let width: Int
        let height: Int
        let useComposition: Bool  // HDR fallback only: AVVideoComposition does tone map + rotation + fps
        let transform: CGAffineTransform  // rotation for the output track (identity when the composition rotates)
        let videoBitrate: Int  // bits per second
        let profileLevel: String
        let frameRate: Double
        let audioBitrate: Int  // bits per second
        let audioSampleRate: Double
        let audioChannels: Int
    }

    private func makeEncodeSettings(for info: SourceVideoInfo, isFallback: Bool) throws -> EncodeSettings {
        // On retry, shrink HDR further before tone mapping to reduce memory pressure (same as Android).
        let maxShortSide = (info.isHdr && isFallback) ? Config.hdrFallbackMaxShortSide : Config.maxShortSide

        guard let size = outputSize(width: info.width, height: info.height, maxShortSide: maxShortSide) else {
            throw AVCompressionError(title: "Invalid video size")
        }

        // Without the composition, frames stay unrotated, so the encoder needs the unrotated size
        // and the rotation is kept as a transform on the output track instead.
        // HDR first try: the reader tone maps (fast). HDR retry: the composition tone maps (slower, safer).
        let useComposition = info.isHdr && isFallback
        let isRotated = Int(info.naturalSize.width) != info.width
        let encodedSize = (!useComposition && isRotated) ? (width: size.height, height: size.width) : size

        return EncodeSettings(
            width: encodedSize.width,
            height: encodedSize.height,
            useComposition: useComposition,
            transform: useComposition
                ? .identity
                : outputTransform(
                    info.transform,
                    encodedWidth: encodedSize.width,
                    encodedHeight: encodedSize.height
                ),
            videoBitrate: resolveVideoBitrateKbps(info) * 1000,
            profileLevel: isFallback
                ? AVVideoProfileLevelH264BaselineAutoLevel : AVVideoProfileLevelH264HighAutoLevel,
            frameRate: outputFrameRate(for: info),
            audioBitrate: resolveAudioBitrateKbps(info.audio.bitrateKbps) * 1000,
            audioSampleRate: resolveAudioSampleRate(info.audio.sampleRate),
            audioChannels: min(max(info.audio.channels, 1), 2)
        )
    }

    // MARK: - Reader / Writer Setup

    private func makeEncodeJob(
        info: SourceVideoInfo,
        destination: URL,
        settings: EncodeSettings
    ) async throws -> EncodeJob {
        let reader = try AVAssetReader(asset: info.asset)
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType(for: destination))
        writer.shouldOptimizeForNetworkUse = true  // same as ffmpeg "-movflags +faststart"

        // Video is required.
        let videoSource = try await makeVideoSource(info: info, settings: settings)
        let videoPipe = SamplePipe(
            output: videoSource.output,
            input: makeVideoWriterInput(settings: settings),
            decoder: videoSource.decoder
        )
        guard attach(videoPipe, reader: reader, writer: writer) else {
            throw AVCompressionError(title: "Cannot set up video track for compression")
        }

        // Audio is optional. If it can't be set up, compress video only.
        var audioPipe: SamplePipe?
        if let audioTrack = info.audioTrack {
            let pipe = SamplePipe(
                output: makeAudioReaderOutput(track: audioTrack),
                input: makeAudioWriterInput(settings: settings)
            )
            if attach(pipe, reader: reader, writer: writer) {
                audioPipe = pipe
            } else {
                Self.logger.warning("Audio track could not be set up, compressing without audio.")
            }
        }

        return EncodeJob(reader: reader, writer: writer, video: videoPipe, audio: audioPipe)
    }

    /// Adds the reader output and writer input. Returns `false` if either side refuses.
    private func attach(_ pipe: SamplePipe, reader: AVAssetReader, writer: AVAssetWriter) -> Bool {
        guard reader.canAdd(pipe.output), writer.canAdd(pipe.input) else { return false }
        reader.add(pipe.output)
        writer.add(pipe.input)
        return true
    }

    /// SDR → frames read directly from the track (fps capped later by `FrameLimiter`).
    /// HDR ≥ 60 fps → compressed frames + `FrameDecoder` (skips non-reference frames, converts HDR → SDR, resizes).
    /// HDR → frames read from the track, converted to SDR and resized by the reader (fps capped by `FrameLimiter`).
    /// HDR retry → composition: rotates, converts HDR → SDR BT.709 (tone mapping) and caps the fps.
    private func makeVideoSource(
        info: SourceVideoInfo,
        settings: EncodeSettings
    ) async throws -> (output: AVAssetReaderOutput, decoder: FrameDecoder?) {
        if settings.useComposition {
            return (try await makeCompositionReaderOutput(info: info), nil)
        }
        // 60 fps or more: about every second frame can be skipped and 30 fps still remain.
        if info.isHdr && info.fps >= Config.maxFps * 2 - 1,
           let format = try await info.videoTrack.load(.formatDescriptions).first
        {
            do {
                let compressed = AVAssetReaderTrackOutput(track: info.videoTrack, outputSettings: nil)
                compressed.alwaysCopiesSampleData = false
                let decoder = try FrameDecoder(
                    source: compressed,
                    format: format,
                    width: settings.width,
                    height: settings.height,
                    maxFps: Config.maxFps
                )
                return (compressed, decoder)
            } catch {
                // The decoder could not be created: use the reader instead (decodes every frame).
                Self.logger.warning(
                    "Frame-skipping decoder unavailable (\(error.localizedDescription)), using reader HDR → SDR."
                )
            }
        }
        if info.isHdr {
            return (
                makeHDRToSDRReaderOutput(
                    track: info.videoTrack,
                    width: settings.width,
                    height: settings.height
                ), nil
            )
        }
        return (makeTrackReaderOutput(track: info.videoTrack, isFullRange: info.isFullRange), nil)
    }

    /// HDR → SDR the same way as Approach 1's "GPU HDR->SDR" path (FFmpeg scale_vt with BT.709 output):
    /// asking the reader for BT.709 colors makes VideoToolbox tone map HLG/PQ to SDR, and asking for the
    /// encode size makes it resize in the same GPU step. The writer then gets small 720p SDR frames,
    /// instead of full-size (e.g. 4K) frames that the composition would draw and the writer would shrink again.
    /// Frames stay unrotated (rotation is kept as `input.transform`), like the SDR path.
    private func makeHDRToSDRReaderOutput(
        track: AVAssetTrack,
        width: Int,
        height: Int
    ) -> AVAssetReaderOutput {
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
            ]
        )
        output.alwaysCopiesSampleData = false
        return output
    }

    /// Decoded frames go straight to the encoder: no extra render pass, colors passed through unchanged.
    /// Frames are read in the source's own range (full 0–255 or video 16–235), so no range conversion
    /// happens and the encoder writes the same range as the source, like ffmpeg does. Forcing video range
    /// on a full-range source lifts the blacks and dims the whites (washed-out colors and softer text).
    private func makeTrackReaderOutput(track: AVAssetTrack, isFullRange: Bool) -> AVAssetReaderOutput {
        let pixelFormat =
            isFullRange
            ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: pixelFormat
            ]
        )
        output.alwaysCopiesSampleData = false
        return output
    }

    /// HDR fallback only: the composition tone maps to SDR BT.709 and caps the fps.
    private func makeCompositionReaderOutput(info: SourceVideoInfo) async throws -> AVAssetReaderOutput {
        let composition: AVMutableVideoComposition
        if #available(iOS 16.0, *) {
            composition = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: info.asset)
        } else {
            composition = AVMutableVideoComposition(propertiesOf: info.asset)
        }
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        if info.isHighFps {
            composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(Config.maxFps))
            // Without this the composition follows the source track's timing and ignores frameDuration.
            composition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        }
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: [info.videoTrack],
            videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ]
        )
        output.videoComposition = composition
        output.alwaysCopiesSampleData = false
        return output
    }

    private func makeVideoWriterInput(settings: EncodeSettings) -> AVAssetWriterInput {
        let outputSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: settings.width,
            AVVideoHeightKey: settings.height,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: settings.videoBitrate,
                AVVideoProfileLevelKey: settings.profileLevel,
                AVVideoExpectedSourceFrameRateKey: Int(settings.frameRate.rounded()),
                AVVideoMaxKeyFrameIntervalKey: Int(settings.frameRate * Config.keyframeIntervalSeconds),
                // No B-frames, same as ffmpeg's h264_videotoolbox default (bf=0).
                // AVAssetWriter turns B-frames on by default, which leaves less detail for text at the same bitrate.
                AVVideoAllowFrameReorderingKey: false,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false
        input.transform = settings.transform  // keeps portrait videos portrait on the SDR path
        return input
    }

    private func makeAudioReaderOutput(track: AVAssetTrack) -> AVAssetReaderOutput {
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ]
        )
        output.alwaysCopiesSampleData = false
        return output
    }

    private func makeAudioWriterInput(settings: EncodeSettings) -> AVAssetWriterInput {
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: settings.audioSampleRate,
                AVNumberOfChannelsKey: settings.audioChannels,
                AVEncoderBitRateKey: settings.audioBitrate,
                // Hit the requested bitrate exactly, like ffmpeg's "-b:a". Apple's default (long-term average)
                // treats it as an upper target and spends ~20% less on quiet audio (100 kbps → ~81 kbps).
                AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Constant,
            ]
        )
        input.expectsMediaDataInRealTime = false
        return input
    }

    // MARK: - Source Info

    private struct AudioDetails {
        var bitrateKbps = 0
        var sampleRate: Double = 0
        var channels = 0
    }

    private struct SourceVideoInfo {
        let asset: AVURLAsset
        let videoTrack: AVAssetTrack
        let audioTrack: AVAssetTrack?
        let durationSeconds: Double
        let fileSize: Int64
        let width: Int  // after rotation
        let height: Int  // after rotation
        let naturalSize: CGSize  // before rotation
        let transform: CGAffineTransform  // rotation of the source video
        let isH264: Bool
        let videoBitrateKbps: Int
        let audio: AudioDetails
        let fps: Double
        let isHdr: Bool
        let isFullRange: Bool  // source pixels use 0–255 instead of 16–235

        var hasAudio: Bool { audioTrack != nil }
        var isStandardResolution: Bool {
            width > 0 && height > 0 && CGFloat(min(width, height)) <= Config.maxShortSide
        }
        var isHighFps: Bool { fps > Config.maxFps + 0.5 }
        var isSmallFile: Bool { (1...Config.skipCompressionMaxBytes).contains(fileSize) }
    }

    private func loadSourceInfo(from url: URL) async throws -> SourceVideoInfo {
        let asset = AVURLAsset(url: url)
        guard try await asset.load(.isReadable) else {
            throw AVCompressionError(title: "Source is not a readable video file")
        }
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw AVCompressionError(title: "Cannot find video track")
        }
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first

        let duration = try await asset.load(.duration).seconds
        let (naturalSize, transform, fps, dataRate, formats) = try await videoTrack.load(
            .naturalSize,
            .preferredTransform,
            .nominalFrameRate,
            .estimatedDataRate,
            .formatDescriptions
        )
        let videoFormat = formats.first
        let size = orientedSize(naturalSize, transform: transform)
        let audio = try await loadAudioDetails(audioTrack)
        let fileSize = fileSize(at: url)

        return SourceVideoInfo(
            asset: asset,
            videoTrack: videoTrack,
            audioTrack: audioTrack,
            durationSeconds: max(duration.isFinite ? duration : 0, 0.001),
            fileSize: fileSize,
            width: Int(size.width),
            height: Int(size.height),
            naturalSize: naturalSize,
            transform: transform,
            isH264: isH264(videoFormat),
            videoBitrateKbps: sourceVideoBitrateKbps(
                trackDataRate: dataRate,
                fileSize: fileSize,
                duration: duration,
                audioBitrateKbps: audio.bitrateKbps
            ),
            audio: audio,
            fps: Double(fps),
            isHdr: isHdr(videoFormat),
            isFullRange: isFullRange(videoFormat)
        )
    }

    private func loadAudioDetails(_ track: AVAssetTrack?) async throws -> AudioDetails {
        guard let track else { return AudioDetails() }
        let (dataRate, formats) = try await track.load(.estimatedDataRate, .formatDescriptions)
        let description = formats.first.flatMap {
            CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee
        }
        return AudioDetails(
            bitrateKbps: Int(dataRate / 1000),
            sampleRate: description?.mSampleRate ?? 0,
            channels: Int(description?.mChannelsPerFrame ?? 0)
        )
    }

    /// Uses the track's bitrate, or estimates it from file size when the track doesn't report one.
    private func sourceVideoBitrateKbps(
        trackDataRate: Float,
        fileSize: Int64,
        duration: Double,
        audioBitrateKbps: Int
    ) -> Int {
        if trackDataRate > 0 { return Int(trackDataRate / 1000) }
        guard duration > 0, fileSize > 0 else { return 0 }
        let totalKbps = Int(Double(fileSize * 8) / duration / 1000)
        return max(totalKbps - audioBitrateKbps, 0)
    }

    /// HDR = HLG (iPhone default) or PQ (HDR10 / Dolby Vision).
    private func isHdr(_ format: CMFormatDescription?) -> Bool {
        guard let format,
              let transfer = CMFormatDescriptionGetExtension(
                format,
                extensionKey: kCMFormatDescriptionExtension_TransferFunction
              ) as? String
        else { return false }
        let hdrTransfers = [
            kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String,
            kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String,
        ]
        return hdrTransfers.contains(transfer)
    }

    private func isFullRange(_ format: CMFormatDescription?) -> Bool {
        guard let format else { return false }
        let value = CMFormatDescriptionGetExtension(
            format,
            extensionKey: kCMFormatDescriptionExtension_FullRangeVideo
        )
        return (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? false
    }

    private func isH264(_ format: CMFormatDescription?) -> Bool {
        guard let format else { return false }
        return CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264
    }

    // MARK: - Calculations

    /// Max video bitrate based on the source's shorter side (same table as Android).
    private func targetBitrateCeilingKbps(width: Int, height: Int) -> Int {
        let shortSide = (width > 0 && height > 0) ? min(width, height) : Int(Config.maxShortSide)
        switch shortSide {
        case ...360: return 800
        case ...480: return 1200
        default: return Config.targetVideoBitrateKbps
        }
    }

    /// Never raise the bitrate above the source, never go above the ceiling.
    private func resolveVideoBitrateKbps(_ info: SourceVideoInfo) -> Int {
        let ceiling = targetBitrateCeilingKbps(width: info.width, height: info.height)
        return info.videoBitrateKbps > 0 ? min(info.videoBitrateKbps, ceiling) : ceiling
    }

    private func resolveAudioBitrateKbps(_ sourceKbps: Int) -> Int {
        let target = sourceKbps > 0 ? min(sourceKbps, Config.targetAudioBitrateKbps) : Config.targetAudioBitrateKbps
        return max(target, Config.minAudioBitrateKbps)
    }

    /// Keep the source sample rate, but cap at 48 kHz (same as Android "-ar 48000").
    private func resolveAudioSampleRate(_ sourceRate: Double) -> Double {
        guard sourceRate > 0 else { return 44_100 }
        return min(sourceRate, Config.maxAudioSampleRate)
    }

    private func outputFrameRate(for info: SourceVideoInfo) -> Double {
        (info.isHighFps || info.fps <= 0) ? Config.maxFps : info.fps
    }

    /// Shorter side limited to `maxShortSide` (never upscaled), with even dimensions as H.264 requires.
    private func outputSize(width: Int, height: Int, maxShortSide: CGFloat) -> (width: Int, height: Int)? {
        guard width > 0, height > 0 else { return nil }
        let scale = min(1.0, maxShortSide / CGFloat(min(width, height)))
        return (
            max(2, Int(CGFloat(width) * scale) / 2 * 2),
            max(2, Int(CGFloat(height) * scale) / 2 * 2)
        )
    }

    /// The source transform's translation (tx/ty) is in source pixels (e.g. 1080 for a 1920×1080 video),
    /// which is wrong once the video is scaled down. Keep only the rotation/mirroring part and recompute
    /// the translation so the rotated frame starts at (0, 0) for the encoded size.
    /// Example: 90° on 1280×720 puts the frame at x = −720…0, so tx becomes 720.
    /// Works for 0°, 90°, 180°, 270° and mirrored (front camera) videos.
    private func outputTransform(
        _ source: CGAffineTransform,
        encodedWidth: Int,
        encodedHeight: Int
    ) -> CGAffineTransform {
        var transform = CGAffineTransform(
            a: source.a,
            b: source.b,
            c: source.c,
            d: source.d,
            tx: 0,
            ty: 0
        )
        let rect = CGRect(x: 0, y: 0, width: encodedWidth, height: encodedHeight).applying(transform)
        transform.tx = -rect.minX
        transform.ty = -rect.minY
        return transform
    }

    /// Size as the video is displayed (portrait videos have width/height swapped by the transform).
    private func orientedSize(_ size: CGSize, transform: CGAffineTransform) -> CGSize {
        let rect = CGRect(origin: .zero, size: size).applying(transform)
        return CGSize(width: abs(rect.width), height: abs(rect.height))
    }

    // MARK: - File Helpers

    /// If the compressed file isn't smaller, keep the original (HDR is excluded since it was tone mapped).
    /// Returns true when the original was copied back, so the result can report it.
    private func revertIfOutputExpanded(source: URL, destination: URL, isHdr: Bool) -> Bool {
        guard !isHdr, fileSize(at: destination) >= fileSize(at: source) else { return false }
        Self.logger.info("Compressed file is larger than source, keeping original.")
        do {
            try copyFile(from: source, to: destination)
            return true
        } catch {
            return false
        }
    }

    private func copyFile(from source: URL, to destination: URL) throws {
        removeFileIfExists(at: destination)
        try FileManager.default.copyItem(at: source, to: destination)
    }

    private func removeFileIfExists(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private func fileSize(at url: URL) -> Int64 {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?
            .int64Value
        return size ?? 0
    }

    private func fileType(for url: URL) -> AVFileType {
        switch url.pathExtension.lowercased() {
        case "mp4": return .mp4
        case "m4v": return .m4v
        default: return .mov
        }
    }

    // MARK: - Helper Types

    /// Keeps at most `fps` frames per second (same logic as LightVideoCompressor).
    /// Works on timestamps, so variable frame rate and slo-mo video are handled too.
    private final class FrameLimiter: @unchecked Sendable {
        private let frameDuration: CMTime
        private let tolerance: CMTime
        private var nextOutputTime = CMTime.zero

        init(fps: Double) {
            frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
            // Half a frame of tolerance so timestamp jitter doesn't drop frames we want.
            tolerance = CMTime(value: 1, timescale: CMTimeScale(fps * 2))
        }

        /// Called only from the video queue, one frame at a time.
        func shouldKeep(_ presentationTime: CMTime) -> Bool {
            // Too early for the next output frame → drop.
            if presentationTime < nextOutputTime - tolerance { return false }

            // Keep it and move to the next slot; resync if the source had a gap.
            nextOutputTime = nextOutputTime + frameDuration
            if nextOutputTime < presentationTime {
                nextOutputTime = presentationTime + frameDuration
            }
            return true
        }
    }

    /// One reader output paired with the writer input it feeds.
    /// With a `decoder`, the reader output gives compressed frames and the decoder turns them into images.
    private final class SamplePipe: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        let decoder: FrameDecoder?

        init(output: AVAssetReaderOutput, input: AVAssetWriterInput, decoder: FrameDecoder? = nil) {
            self.output = output
            self.input = input
            self.decoder = decoder
        }

        /// Next frame for the writer, or nil at the end (or on an error, checked in `EncodeJob.finish`).
        func nextSample() -> CMSampleBuffer? {
            if let decoder { return decoder.next() }
            return output.copyNextSampleBuffer()
        }
    }

    /// HDR 60 fps: does the job of ffmpeg's "-skip_frame noref" + scale_vt.
    ///
    /// The reader gives compressed frames. A frame that no other frame depends on
    /// (`IsDependedOnByOthers == false`, every second frame in iPhone 60 fps video) is skipped
    /// without decoding, as long as enough frames are still decoded for 30 fps.
    /// VideoToolbox decodes the rest and, in the same GPU step, converts HDR → SDR BT.709 and
    /// resizes to the encode size. Decoded frames are put back in display order before the writer gets them.
    ///
    /// `next()` is called only from the video queue. Decoded frames arrive on a VideoToolbox thread,
    /// so shared state is protected by `condition`.
    private final class FrameDecoder: @unchecked Sendable {
        private struct Frame {
            let image: CVImageBuffer
            let time: CMTime
            let duration: CMTime
        }

        private let source: AVAssetReaderTrackOutput
        private let session: VTDecompressionSession
        private let maxFps: Double
        /// Frames held back for sorting. H.264/HEVC never reorder more than 16 frames.
        private let reorderWindow = 16

        // Used only on the video queue.
        private var firstTime: CMTime?
        private var framesSentToDecoder = 0
        private var lastTime = CMTime.negativeInfinity
        private var formatDescription: CMVideoFormatDescription?

        // Shared with the decoder thread (guarded by `condition`).
        private let condition = NSCondition()
        private var decoded: [Frame] = []
        private var inFlight = 0
        private var sourceEnded = false
        private var error: Error?

        init(
            source: AVAssetReaderTrackOutput,
            format: CMFormatDescription,
            width: Int,
            height: Int,
            maxFps: Double
        ) throws {
            self.source = source
            self.maxFps = maxFps

            let imageAttributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
            var session: VTDecompressionSession?
            let status = VTDecompressionSessionCreate(
                allocator: nil,
                formatDescription: format,
                decoderSpecification: nil,
                imageBufferAttributes: imageAttributes as CFDictionary,
                outputCallback: nil,
                decompressionSessionOut: &session
            )
            guard status == noErr, let session else {
                throw AVCompressionError(title: "Cannot create video decoder (\(status))")
            }
            // Output SDR BT.709: VideoToolbox tone maps HLG/PQ while it resizes (same as the reader path).
            let sdr: [String: Any] = [
                kVTPixelTransferPropertyKey_DestinationColorPrimaries as String:
                    kCVImageBufferColorPrimaries_ITU_R_709_2,
                kVTPixelTransferPropertyKey_DestinationTransferFunction as String:
                    kCVImageBufferTransferFunction_ITU_R_709_2,
                kVTPixelTransferPropertyKey_DestinationYCbCrMatrix as String:
                    kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            ]
            VTSessionSetProperty(
                session,
                key: kVTDecompressionPropertyKey_PixelTransferProperties,
                value: sdr as CFDictionary
            )
            self.session = session
        }

        deinit {
            VTDecompressionSessionInvalidate(session)
        }

        /// Set when decoding failed; `EncodeJob.finish` turns it into an error.
        var failure: Error? {
            condition.lock()
            defer { condition.unlock() }
            return error
        }

        /// Next decoded SDR frame in display order, or nil at the end or on an error.
        func next() -> CMSampleBuffer? {
            condition.lock()
            defer { condition.unlock() }
            while error == nil {
                let drained = sourceEnded && inFlight == 0
                // Hand out the earliest frame once enough later frames are decoded (or nothing else is coming).
                if !decoded.isEmpty && (decoded.count >= reorderWindow || drained) {
                    let index = decoded.indices.min { decoded[$0].time < decoded[$1].time }!
                    let frame = decoded.remove(at: index)
                    guard frame.time > lastTime else { continue }  // out of order: drop rather than break the writer
                    lastTime = frame.time
                    if let sample = makeSampleBuffer(frame) { return sample }
                    error = AVCompressionError(title: "Cannot wrap decoded frame")
                    return nil
                }
                if drained { return nil }
                if !sourceEnded && decoded.count + inFlight < reorderWindow * 2 {
                    // Reading/decoding without the lock: a decoded frame may arrive on another thread meanwhile.
                    condition.unlock()
                    sendNextFrameToDecoder()
                    condition.lock()
                } else {
                    condition.wait()  // wait for the decoder thread
                }
            }
            return nil
        }

        /// Reads compressed frames until one is sent to the decoder (skipped ones are not), or the source ends.
        private func sendNextFrameToDecoder() {
            while let sample = source.copyNextSampleBuffer() {
                guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
                if canSkip(sample) { continue }

                framesSentToDecoder += 1
                condition.lock()
                inFlight += 1
                condition.unlock()
                let status = VTDecompressionSessionDecodeFrame(
                    session,
                    sampleBuffer: sample,
                    flags: [._EnableAsynchronousDecompression, ._EnableTemporalProcessing],
                    infoFlagsOut: nil
                ) { [weak self] status, flags, image, time, duration in
                    self?.didDecode(
                        status: status,
                        flags: flags,
                        image: image,
                        time: time,
                        duration: duration
                    )
                }
                if status != noErr { fail("Decoding failed (\(status))") }
                return
            }
            // End of the source: flush the decoder (remaining frames still arrive in `didDecode`).
            VTDecompressionSessionFinishDelayedFrames(session)
            condition.lock()
            sourceEnded = true
            condition.broadcast()
            condition.unlock()
        }

        /// Skip a frame only if nothing depends on it AND enough frames were already decoded for `maxFps`.
        /// iPhone 60 fps (reference, skippable, reference, ...) → every skippable frame is skipped → 30 fps decoded.
        private func canSkip(_ sample: CMSampleBuffer) -> Bool {
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            let start = firstTime ?? time
            firstTime = start
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sample,
                createIfNecessary: false
            ) as? [[CFString: Any]],
                let isReference = attachments.first?[kCMSampleAttachmentKey_IsDependedOnByOthers] as? Bool,
                !isReference
            else { return false }  // a reference frame, or unknown → must decode
            let framesNeeded = (time - start).seconds * maxFps
            return Double(framesSentToDecoder) >= framesNeeded
        }

        /// Called on a VideoToolbox thread for every frame sent to the decoder.
        private func didDecode(
            status: OSStatus,
            flags: VTDecodeInfoFlags,
            image: CVImageBuffer?,
            time: CMTime,
            duration: CMTime
        ) {
            condition.lock()
            inFlight -= 1
            if status != noErr {
                if error == nil { error = AVCompressionError(title: "Decoding failed (\(status))") }
            } else if let image, !flags.contains(.frameDropped) {
                decoded.append(Frame(image: image, time: time, duration: duration))
            }
            condition.broadcast()
            condition.unlock()
        }

        private func fail(_ message: String) {
            condition.lock()
            if error == nil { error = AVCompressionError(title: message) }
            condition.broadcast()
            condition.unlock()
        }

        /// The writer takes CMSampleBuffers, so wrap the decoded image with its timestamp.
        private func makeSampleBuffer(_ frame: Frame) -> CMSampleBuffer? {
            if formatDescription.map({
                !CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: frame.image)
            }) ?? true {
                formatDescription = nil
                CMVideoFormatDescriptionCreateForImageBuffer(
                    allocator: nil,
                    imageBuffer: frame.image,
                    formatDescriptionOut: &formatDescription
                )
            }
            guard let formatDescription else { return nil }
            var timing = CMSampleTimingInfo(
                duration: frame.duration,
                presentationTimeStamp: frame.time,
                decodeTimeStamp: .invalid
            )
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(
                allocator: nil,
                imageBuffer: frame.image,
                formatDescription: formatDescription,
                sampleTiming: &timing,
                sampleBufferOut: &sample
            )
            return sample
        }
    }

    /// Owns the reader/writer for one encode attempt.
    private final class EncodeJob: @unchecked Sendable {
        let reader: AVAssetReader
        let writer: AVAssetWriter
        let video: SamplePipe
        let audio: SamplePipe?

        // Thread-safe cancel flag, set from the task cancellation handler.
        private let lock = NSLock()
        private var cancelled = false

        init(reader: AVAssetReader, writer: AVAssetWriter, video: SamplePipe, audio: SamplePipe?) {
            self.reader = reader
            self.writer = writer
            self.video = video
            self.audio = audio
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        func start() throws {
            guard writer.startWriting() else {
                throw AVCompressionError(title: writer.error?.localizedDescription ?? "Cannot start writer")
            }
            guard reader.startReading() else {
                writer.cancelWriting()
                throw AVCompressionError(title: reader.error?.localizedDescription ?? "Cannot start reader")
            }
            writer.startSession(atSourceTime: .zero)
        }

        /// Called after both pumps end: reports any error, otherwise finalizes the file.
        func finish(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
            // Cancelled runs stop here (both inputs are already marked finished).
            if isCancelled {
                reader.cancelReading()
                writer.cancelWriting()
                completion(.failure(CancellationError()))
                return
            }
            // The frame-skipping decoder stopped early: the file would be cut short.
            if let decoderError = video.decoder?.failure {
                reader.cancelReading()
                writer.cancelWriting()
                completion(.failure(decoderError))
                return
            }
            if reader.status == .failed {
                writer.cancelWriting()
                completion(
                    .failure(
                        AVCompressionError(title: reader.error?.localizedDescription ?? "Reading failed")
                    )
                )
                return
            }
            if writer.status == .failed {
                reader.cancelReading()
                completion(
                    .failure(
                        AVCompressionError(title: writer.error?.localizedDescription ?? "Writing failed")
                    )
                )
                return
            }
            writer.finishWriting { [self] in
                if writer.status == .completed {
                    completion(.success(()))
                } else {
                    completion(
                        .failure(
                            AVCompressionError(title: writer.error?.localizedDescription ?? "Writing failed")
                        )
                    )
                }
            }
        }
    }

    /// Sends 0–99% while encoding and 100% when finished. Skips repeated values.
    private final class ProgressReporter: @unchecked Sendable {
        private let progress = Progress(totalUnitCount: 100)
        private let queue: DispatchQueue
        private let handler: ((Progress) -> Void)?
        private var lastPercent: Int64 = -1

        init(queue: DispatchQueue, handler: ((Progress) -> Void)?) {
            self.queue = queue
            self.handler = handler
        }

        func report(time: CMTime, duration: Double) {
            let percent = time.seconds / duration * 100
            report(percent: Int64(min(max(percent, 0), 99)))
        }

        func report(percent: Int64) {
            guard let handler, percent != lastPercent else { return }
            lastPercent = percent
            progress.completedUnitCount = percent
            let progress = self.progress
            queue.async { handler(progress) }
        }
    }
}
