//
//  VideoCompressorX264.swift
//
//  iOS port of the ANDROID VideoCompressor (libx264 + capped CRF), written so you can
//  compare it side by side with the VideoToolbox-based `VideoCompressor` on the same videos.
//
//  REQUIREMENT: this needs an ffmpeg-kit build that includes libx264 (a GPL variant,
//  e.g. min-gpl / https-gpl / full-gpl). With a non-GPL build the class throws
//  `.x264Unavailable` instead of failing inside FFmpeg. GPL has licensing implications
//  for closed-source apps, so check that before shipping.
//

import AVFoundation
import CoreMedia
import Foundation

#if canImport(ffmpegkit)
import ffmpegkit

final class VideoCompressorX264: Sendable {

    static let shared = VideoCompressorX264()
    private init() {}

    /// True when this ffmpeg-kit build includes the libx264 encoder.
    private static let hasLibx264: Bool = {
        let session = FFmpegKit.execute("-hide_banner -encoders")
        return session?.getOutput()?.contains("libx264") ?? false
    }()

    /// Filter list of this ffmpeg-kit build (read once).
    private static let availableFilters: String = {
        FFmpegKit.execute("-hide_banner -filters")?.getOutput() ?? ""
    }()
    /// GPU HDR -> SDR (VideoToolbox). Needs a build targeting iOS 16+.
    private static let hasScaleVT: Bool = availableFilters.contains(" scale_vt ")
    /// CPU HDR -> SDR fallback. Needs --enable-lib-zimg.
    private static let hasZscale: Bool = availableFilters.contains(" zscale ")

    // MARK: - Constants (same values as Android's VideoCompressionObject)

    private enum Config {
        static let defaultVideoBitrate = 2_200_000  // bps (Android: 2200 kbps)
        static let defaultAudioBitrate = 128_000  // bps (Android: 128 kbps)
        static let maxFps = 30.0
        static let maxFpsInt = 30
        static let maxDimension = 720  // shorter side
        static let hdrFallbackMaxDimension = 480
        static let skipCompressionMaxSize: Int64 = 3 * 1024 * 1024
        static let maxAudioSampleRate = 48_000

        static let crfPrimary = "23"
        static let crfFallback = "26"
        static let progressInterval: TimeInterval = 0.15
    }

    // MARK: - Result / Errors

    struct CompressionResult {
        let outputURL: URL
        /// Which path produced the file.
        let encoder: String
        /// Bitrate cap (maxrate) in bps passed to x264. With CRF this is a ceiling, not the actual bitrate.
        let bitrateCap: Int
        let duration: TimeInterval
        /// True when the original file was copied instead of re-encoded.
        let usedOriginal: Bool
    }

    enum CompressionError: LocalizedError {
        case invalidInput(String)
        case noVideoTrack
        case ffmpegKitUnavailable
        case x264Unavailable
        case sessionCreationFailed
        case encodingFailed(String)
        case outputFileMissing

        var errorDescription: String? {
            switch self {
            case .invalidInput(let details): return details
            case .noVideoTrack: return "No video track found in the input file."
            case .ffmpegKitUnavailable:
                return "ffmpegkit is not linked in this build."
            case .x264Unavailable:
                return
                    "This ffmpeg-kit build does not include libx264. Use a GPL variant (min-gpl / https-gpl / full-gpl)."
            case .sessionCreationFailed: return "FFmpeg could not create a session."
            case .encodingFailed(let details): return details
            case .outputFileMissing: return "FFmpeg finished, but the output file was not found."
            }
        }
    }

    // MARK: - Public API

    /// Compresses a video the same way the Android app does (libx264, CRF 23 capped by bitrate).
    /// - Parameter onProgress: 0...100, called from an FFmpeg thread and throttled.
    ///   Progress restarts if a fallback attempt is needed.
    func compressVideo(
        inputURL: URL,
        outputURL: URL,
        onProgress: (@Sendable (Float) -> Void)? = nil
    ) async throws -> CompressionResult {

        let startTime = Date()
        let fm = FileManager.default

        guard Self.hasLibx264 else { throw CompressionError.x264Unavailable }

        log("Thermal state at start: \(thermalStateName())")

        // 1. Validate source
        guard fileSize(at: inputURL) > 0 else {
            throw CompressionError.invalidInput(
                "Source video file does not exist or is empty: \(inputURL.path)"
            )
        }

        // 2. Probe metadata
        let info = try await extractSourceInfo(from: inputURL)
        log("Source: \(info)")

        try removeIfExists(outputURL)

        // 3. Bypass if already good enough
        if canBypassCompression(info) {
            try fm.copyItem(at: inputURL, to: outputURL)
            onProgress?(100)
            return CompressionResult(
                outputURL: outputURL,
                encoder: "Bypassed (original copied)",
                bitrateCap: info.videoBitrate,
                duration: Date().timeIntervalSince(startTime),
                usedOriginal: true
            )
        }

        // 4. Same three attempts as Android (HDR: GPU tone mapping first, then Android's zscale attempts)
        let attempts = buildAttempts(for: info)
        if attempts.isEmpty {
            throw CompressionError.encodingFailed(
                "HDR video needs scale_vt (GPU) or zscale (CPU), and this FFmpeg build has neither."
            )
        }
        log("scale_vt available: \(Self.hasScaleVT), zscale available: \(Self.hasZscale)")
        log("Attempt order: \(attempts.map(\.label).joined(separator: " -> "))")
        let bitrateCap = resolveVideoBitrate(info: info)
        var lastError: Error?

        for attempt in attempts {
            try Task.checkCancellation()
            try removeIfExists(outputURL)

            let t0 = Date()
            do {
                try await execute(
                    attempt: attempt,
                    info: info,
                    bitrateCap: bitrateCap,
                    inputURL: inputURL,
                    outputURL: outputURL,
                    onProgress: onProgress
                )
                log(
                    "[\(attempt.label)] SUCCEEDED in \(String(format: "%.1f", Date().timeIntervalSince(t0)))s"
                )
            } catch is CancellationError {
                try? removeIfExists(outputURL)
                throw CancellationError()
            } catch {
                log(
                    "[\(attempt.label)] FAILED after \(String(format: "%.1f", Date().timeIntervalSince(t0)))s: \(error.localizedDescription)"
                )
                lastError = error
                continue
            }

            // 5. Revert to the original if the output is not smaller (not for HDR)
            var usedOriginal = false
            if !info.isHDR, fileSize(at: outputURL) >= info.fileSize {
                do {
                    try removeIfExists(outputURL)
                    try fm.copyItem(at: inputURL, to: outputURL)
                    usedOriginal = true
                } catch {
                    log("Could not revert to original: \(error.localizedDescription)")
                }
            }

            log("Thermal state at end: \(thermalStateName())")

            onProgress?(100)
            return CompressionResult(
                outputURL: outputURL,
                encoder: usedOriginal ? "Original kept (output was not smaller)" : attempt.label,
                bitrateCap: bitrateCap,
                duration: Date().timeIntervalSince(startTime),
                usedOriginal: usedOriginal
            )
        }

        try? removeIfExists(outputURL)
        throw lastError ?? CompressionError.encodingFailed("Compression failed.")
    }

    // MARK: - Attempts (mirror Android's three attempts)

    private struct Attempt {
        let label: String
        /// Android: -hwaccel mediacodec. iOS equivalent: -hwaccel videotoolbox.
        let hardwareDecode: Bool
        /// Android's `isFallback`: ultrafast, CRF 26, baseline, HDR cap 480.
        let isFallback: Bool
        /// HDR only: tone map on the GPU with scale_vt (frames uploaded first when
        /// `hardwareDecode` is false), then download 8-bit frames for libx264.
        var hdrOnGPU = false
    }

    private func buildAttempts(for info: SourceInfo) -> [Attempt] {
        var attempts: [Attempt] = []

        if info.isHDR, Self.hasScaleVT, info.width > 0, info.height > 0 {
            attempts += [
                Attempt(
                    label: "x264 (HW decode, GPU HDR->SDR, CRF \(Config.crfPrimary), veryfast)",
                    hardwareDecode: true,
                    isFallback: false,
                    hdrOnGPU: true
                ),
                Attempt(
                    label: "x264 (SW decode, GPU HDR->SDR, CRF \(Config.crfPrimary), veryfast)",
                    hardwareDecode: false,
                    isFallback: false,
                    hdrOnGPU: true
                ),
            ]
        }

        if info.isHDR, !Self.hasZscale { return attempts }

        return attempts + [
            Attempt(
                label: "x264 (HW decode, CRF \(Config.crfPrimary), veryfast)",
                hardwareDecode: true,
                isFallback: false
            ),
            Attempt(
                label: "x264 (SW decode, CRF \(Config.crfPrimary), veryfast)",
                hardwareDecode: false,
                isFallback: false
            ),
            Attempt(
                label:
                    "x264 fallback (SW decode, CRF \(Config.crfFallback), ultrafast, baseline)",
                hardwareDecode: false,
                isFallback: true
            ),
        ]
    }

    // MARK: - Filters (same order as Android)

    private func scaleExpression(maxDimension m: Int) -> String {
        "w=if(gt(iw\\,ih)\\,-2\\,min(\(m)\\,iw)):h=if(gt(iw\\,ih)\\,min(\(m)\\,ih)\\,-2)"
    }

    private func buildVideoFilter(info: SourceInfo, attempt: Attempt) -> String {
        if attempt.hdrOnGPU {
            return gpuHDRFilter(info: info, uploadFirst: !attempt.hardwareDecode)
        }
        let isFallback = attempt.isFallback
        var filter: String
        if info.isHDR {
            let maxDimension = isFallback ? Config.hdrFallbackMaxDimension : Config.maxDimension
            filter =
                "zscale=\(scaleExpression(maxDimension: maxDimension)):t=linear:npl=203,"
                + "format=gbrpf32le,zscale=p=bt709,"
                + "tonemap=tonemap=hable:desat=0,"
                + "zscale=t=bt709:m=bt709:r=tv,format=yuv420p"
        } else {
            filter = "scale=\(scaleExpression(maxDimension: Config.maxDimension))"
        }

        if info.isHighFps {
            filter += ",fps=\(Config.maxFpsInt)"
        }
        filter += ",setpts=PTS-STARTPTS"
        return filter
    }

    private func gpuHDRFilter(info: SourceInfo, uploadFirst: Bool) -> String {
        let size = scaledSize(width: info.width, height: info.height)
        var parts: [String] = []
        if info.isHighFps {
            parts.append("fps=\(Config.maxFpsInt)")
        }
        if uploadFirst {
            parts.append("format=p010le,hwupload")
        }
        parts.append(
            "scale_vt=w=\(size.width):h=\(size.height):color_matrix=bt709:color_primaries=bt709:color_transfer=bt709"
        )
        parts.append("hwdownload,format=p010le,format=yuv420p")
        parts.append("setpts=PTS-STARTPTS")
        return parts.joined(separator: ",")
    }

    private func scaledSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let shortSide = CGFloat(min(width, height))
        let scale =
            shortSide > CGFloat(Config.maxDimension) ? CGFloat(Config.maxDimension) / shortSide : 1
        func even(_ value: Int) -> Int { max(2, Int((CGFloat(value) * scale / 2).rounded()) * 2) }
        return (even(width), even(height))
    }

    // MARK: - Arguments (same as Android's buildCompressionArgs)

    private func buildArguments(
        attempt: Attempt,
        info: SourceInfo,
        bitrateCap: Int,
        inputURL: URL,
        outputURL: URL
    ) -> [String] {

        let capKbps = max(bitrateCap / 1000, 1)
        var args: [String] = []

        if attempt.hardwareDecode {
            args += ["-hwaccel", "videotoolbox"]
        }
        if attempt.hdrOnGPU {
            if attempt.hardwareDecode {
                args += ["-hwaccel_output_format", "videotoolbox_vld"]
            } else {
                args += ["-init_hw_device", "videotoolbox=vt", "-filter_hw_device", "vt"]
            }
            args += ["-noautorotate"]
            if info.isHighFps {
                args += ["-skip_frame", "noref"]
            }
        }

        args += ["-threads", "0"]
        args += ["-i", inputURL.path]
        args += ["-vf", buildVideoFilter(info: info, attempt: attempt)]

        args += [
            "-c:v", "libx264",
            "-preset", attempt.isFallback ? "ultrafast" : "veryfast",
            "-crf", attempt.isFallback ? Config.crfFallback : Config.crfPrimary,
            "-maxrate", "\(capKbps)k",
            "-bufsize", "\(capKbps * 2)k",
            "-profile:v", attempt.isFallback ? "baseline" : "main",
            "-level", "3.1",
            "-pix_fmt", "yuv420p",
            "-colorspace", "bt709",
            "-color_primaries", "bt709",
            "-color_trc", "bt709",
        ]

        if info.hasAudio {
            args += ["-c:a", "aac", "-b:a", "\(resolveAudioBitrate(info.audioBitrate) / 1000)k"]
            if info.audioSampleRate > Config.maxAudioSampleRate {
                args += ["-ar", "\(Config.maxAudioSampleRate)"]
            }
        } else {
            args += ["-an"]
        }

        args += [
            "-max_muxing_queue_size", "1024",
            "-movflags", "+faststart",
            "-y",
            outputURL.path,
        ]
        return args
    }

    // MARK: - Execute FFmpeg

    private func execute(
        attempt: Attempt,
        info: SourceInfo,
        bitrateCap: Int,
        inputURL: URL,
        outputURL: URL,
        onProgress: (@Sendable (Float) -> Void)?
    ) async throws {

        let arguments = buildArguments(
            attempt: attempt,
            info: info,
            bitrateCap: bitrateCap,
            inputURL: inputURL,
            outputURL: outputURL
        )

        log("Running: \(attempt.label)")
        log("Bitrate cap: \(bitrateCap) bps")
        log("FFmpeg arguments: \(arguments.joined(separator: " "))")

        let durationMs = max(info.durationMs, 1)
        let box = SessionBox()
        let throttle = ProgressThrottle(interval: Config.progressInterval)

        let session: FFmpegSession? = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<FFmpegSession?, Never>) in
                let started = FFmpegKit.execute(
                    withArgumentsAsync: arguments,
                    withCompleteCallback: { completed in
                        cont.resume(returning: completed)
                    },
                    withLogCallback: nil,
                    withStatisticsCallback: { stats in
                        guard let stats, let onProgress else { return }
                        let pct = min(max(Double(stats.getTime()) * 100 / durationMs, 0), 99)
                        if throttle.shouldReport(percent: Int(pct)) {
                            onProgress(Float(pct))
                        }
                    }
                )
                box.set(started)
            }
        } onCancel: {
            box.cancel()
        }

        try Task.checkCancellation()

        guard let session else {
            throw CompressionError.sessionCreationFailed
        }

        guard ReturnCode.isSuccess(session.getReturnCode()) else {
            let trace = session.getFailStackTrace() ?? ""
            let output = session.getOutput() ?? ""
            let details =
                !trace.isEmpty
                ? trace
                : (!output.isEmpty ? output : "Unknown FFmpeg error")
            throw CompressionError.encodingFailed(
                "\(attempt.label) failed:\n\(String(details.suffix(2000)))"
            )
        }

        guard fileSize(at: outputURL) > 0 else {
            throw CompressionError.outputFileMissing
        }

        log("\(attempt.label) completed. Output size: \(fileSize(at: outputURL)) bytes")
    }

    private final class SessionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var session: FFmpegSession?
        private var cancelled = false

        func set(_ newSession: FFmpegSession?) {
            lock.lock()
            session = newSession
            let shouldCancel = cancelled
            lock.unlock()
            if shouldCancel, let newSession {
                FFmpegKit.cancel(newSession.getId())
            }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let current = session
            lock.unlock()
            if let current {
                FFmpegKit.cancel(current.getId())
            }
        }
    }

    private final class ProgressThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private let interval: TimeInterval
        private var lastTime = Date.distantPast
        private var lastPercent = -1

        init(interval: TimeInterval) {
            self.interval = interval
        }

        func shouldReport(percent: Int) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            let now = Date()
            guard percent != lastPercent,
                  now.timeIntervalSince(lastTime) >= interval
            else { return false }
            lastPercent = percent
            lastTime = now
            return true
        }
    }

    // MARK: - Bypass / bitrate (same rules as Android)

    private func canBypassCompression(_ info: SourceInfo) -> Bool {
        if info.isHDR || info.isHighFps || !info.isStandardCodec || !info.isStandardResolution {
            return false
        }
        return info.isSmallFile || isAlreadyWithinTargetBitrate(info)
    }

    private func isAlreadyWithinTargetBitrate(_ info: SourceInfo) -> Bool {
        let ceiling = bitrateCeiling(forShortSide: info.shortSide)
        let videoOK = info.videoBitrate > 0 && info.videoBitrate <= ceiling
        let audioOK =
            !info.hasAudio
            || (info.audioBitrate > 0 && info.audioBitrate <= Config.defaultAudioBitrate)
        return videoOK && audioOK
    }

    private func bitrateCeiling(forShortSide shortSide: Int) -> Int {
        let side = shortSide > 0 ? shortSide : Config.maxDimension
        switch side {
        case ...360: return 800_000
        case ...480: return 1_200_000
        default: return Config.defaultVideoBitrate
        }
    }

    private func resolveVideoBitrate(info: SourceInfo) -> Int {
        let ceiling = bitrateCeiling(forShortSide: info.shortSide)
        return info.videoBitrate > 0 ? min(info.videoBitrate, ceiling) : ceiling
    }

    private func resolveAudioBitrate(_ source: Int) -> Int {
        source > 0 ? min(source, Config.defaultAudioBitrate) : Config.defaultAudioBitrate
    }

    // MARK: - Source info

    private struct SourceInfo: CustomStringConvertible {
        let durationMs: Double
        let fileSize: Int64
        let width: Int
        let height: Int
        let videoCodec: String
        let videoBitrate: Int
        let audioBitrate: Int
        let audioSampleRate: Int
        let fps: Double?
        let isHDR: Bool
        let hasAudio: Bool

        var shortSide: Int { (width > 0 && height > 0) ? min(width, height) : 0 }

        var isStandardResolution: Bool {
            width > 0 && height > 0 && shortSide <= Config.maxDimension
        }
        var isStandardCodec: Bool { ["h264", "avc", "avc1"].contains(videoCodec) }
        var isHighFps: Bool {
            if let fps { return fps > Config.maxFps + 0.5 }
            return false
        }
        var isSmallFile: Bool {
            fileSize > 0 && fileSize <= Config.skipCompressionMaxSize
        }

        var description: String {
            "\(width)x\(height) codec=\(videoCodec) vBitrate=\(videoBitrate) aBitrate=\(audioBitrate) "
                + "sr=\(audioSampleRate) fps=\(fps ?? 0) hdr=\(isHDR) audio=\(hasAudio) "
                + "dur=\(Int(durationMs))ms size=\(fileSize)"
        }
    }

    private struct ProbedMetadata {
        var durationMs: Double = 0
        var containerBitrate = 0
        var width = 0
        var height = 0
        var videoCodec = ""
        var videoBitrate = 0
        var audioBitrate = 0
        var audioSampleRate = 0
        var fps: Double?
        var isHDR = false
        var hasAudio = false
        var hasVideo = false
    }

    private func extractSourceInfo(from url: URL) async throws -> SourceInfo {
        let size = fileSize(at: url)

        let ffprobe = probeWithFFprobe(path: url.path)
        let needsFallback =
            !ffprobe.hasVideo
            || ffprobe.durationMs <= 0
            || ffprobe.width <= 0 || ffprobe.height <= 0
            || (ffprobe.videoBitrate <= 0 && ffprobe.containerBitrate <= 0)

        var m = ffprobe
        if needsFallback {
            let av = await probeWithAVFoundation(url: url)
            m = merge(primary: ffprobe, fallback: av)
        }

        guard m.hasVideo else { throw CompressionError.noVideoTrack }

        let durationMs = max(m.durationMs, 1)
        let calculatedBitrate =
            (durationMs > 0 && size > 0)
            ? Int(Double(size) * 8 * 1000 / durationMs)
            : 0

        let videoBitrate: Int
        if m.videoBitrate > 0 {
            videoBitrate = m.videoBitrate
        } else if m.containerBitrate > 0 {
            videoBitrate = max(m.containerBitrate - m.audioBitrate, 0)
        } else if calculatedBitrate > 0 {
            videoBitrate = max(calculatedBitrate - m.audioBitrate, 0)
        } else {
            videoBitrate = 0
        }

        return SourceInfo(
            durationMs: durationMs,
            fileSize: size,
            width: m.width,
            height: m.height,
            videoCodec: m.videoCodec,
            videoBitrate: videoBitrate,
            audioBitrate: m.audioBitrate,
            audioSampleRate: m.audioSampleRate,
            fps: m.fps,
            isHDR: m.isHDR,
            hasAudio: m.hasAudio
        )
    }

    private func probeWithFFprobe(path: String) -> ProbedMetadata {
        var meta = ProbedMetadata()
        guard let session = FFprobeKit.getMediaInformation(path),
              let info = session.getMediaInformation()
        else {
            return meta
        }

        let streams = (info.getStreams() as? [StreamInformation]) ?? []
        let video = streams.first { $0.getType() == "video" }
        let audio = streams.first { $0.getType() == "audio" }

        meta.hasVideo = video != nil
        meta.durationMs = (Double(info.getDuration() ?? "") ?? 0) * 1000
        meta.containerBitrate = Int(info.getBitrate() ?? "") ?? 0
        meta.width = video?.getWidth()?.intValue ?? 0
        meta.height = video?.getHeight()?.intValue ?? 0
        meta.videoCodec = (video?.getCodec() ?? "").lowercased()
        meta.videoBitrate = Int(video?.getBitrate() ?? "") ?? 0
        meta.audioBitrate = Int(audio?.getBitrate() ?? "") ?? 0
        meta.audioSampleRate = Int(audio?.getSampleRate() ?? "") ?? 0
        meta.fps = parseFps(video?.getAverageFrameRate()) ?? parseFps(video?.getRealFrameRate())
        meta.isHDR = isHDRColorTransfer(video?.getStringProperty("color_transfer"))
        meta.hasAudio = audio != nil
        return meta
    }

    private func probeWithAVFoundation(url: URL) async -> ProbedMetadata {
        var meta = ProbedMetadata()
        let asset = AVURLAsset(url: url)

        if let duration = try? await asset.load(.duration), duration.isNumeric {
            meta.durationMs = CMTimeGetSeconds(duration) * 1000
        }

        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let loaded = try? await track.load(
                .estimatedDataRate,
                .naturalSize,
                .nominalFrameRate,
                .mediaCharacteristics,
                .formatDescriptions
           )
        {
            let (rate, size, fps, characteristics, formats) = loaded
            meta.hasVideo = true
            meta.videoBitrate = (rate.isFinite && rate > 0) ? Int(rate) : 0
            meta.width = Int(size.width)
            meta.height = Int(size.height)
            meta.fps = fps > 0 ? Double(fps) : nil
            if #available(iOS 14.0, *) {
                meta.isHDR = characteristics.contains(.containsHDRVideo)
            }
            if let format = formats.first {
                switch CMFormatDescriptionGetMediaSubType(format) {
                case kCMVideoCodecType_H264: meta.videoCodec = "h264"
                case kCMVideoCodecType_HEVC: meta.videoCodec = "hevc"
                default: break
                }
            }
        }

        if let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first {
            meta.hasAudio = true
            if let loaded = try? await audioTrack.load(.estimatedDataRate, .formatDescriptions) {
                let (rate, formats) = loaded
                meta.audioBitrate = (rate.isFinite && rate > 0) ? Int(rate) : 0
                if let format = formats.first,
                   let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)
                {
                    meta.audioSampleRate = Int(asbd.pointee.mSampleRate)
                }
            }
        }
        return meta
    }

    private func merge(primary p: ProbedMetadata, fallback f: ProbedMetadata) -> ProbedMetadata {
        var m = p
        if m.durationMs <= 0 { m.durationMs = f.durationMs }
        if m.width <= 0 { m.width = f.width }
        if m.height <= 0 { m.height = f.height }
        if m.videoCodec.isEmpty { m.videoCodec = f.videoCodec }
        if m.videoBitrate <= 0 { m.videoBitrate = f.videoBitrate }
        if m.audioBitrate <= 0 { m.audioBitrate = f.audioBitrate }
        if m.audioSampleRate <= 0 { m.audioSampleRate = f.audioSampleRate }
        if m.fps == nil { m.fps = f.fps }
        m.isHDR = m.isHDR || f.isHDR
        m.hasAudio = m.hasAudio || f.hasAudio
        m.hasVideo = m.hasVideo || f.hasVideo
        return m
    }

    private func parseFps(_ s: String?) -> Double? {
        guard let s, !s.isEmpty, s != "0/0", s != "0" else { return nil }
        if s.contains("/") {
            let parts = s.split(separator: "/")
            guard parts.count == 2,
                  let num = Double(parts[0]),
                  let den = Double(parts[1]),
                  den > 0
            else { return nil }
            return num / den
        }
        return Double(s)
    }

    private func isHDRColorTransfer(_ transfer: String?) -> Bool {
        guard let transfer else { return false }
        return transfer == "smpte2084" || transfer == "arib-std-b67"
    }

    // MARK: - Thermal / file helpers

    private func thermalStateName() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    private func fileSize(at url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func removeIfExists(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func log(_ message: String) {
        #if DEBUG
        print("[VideoCompressorX264] \(message)")
        #endif
    }
}

#else

final class VideoCompressorX264: Sendable {
    static let shared = VideoCompressorX264()
    private init() {}

    struct CompressionResult {
        let outputURL: URL
        let encoder: String
        let bitrateCap: Int
        let duration: TimeInterval
        let usedOriginal: Bool
    }

    enum CompressionError: LocalizedError {
        case ffmpegKitUnavailable
        case x264Unavailable

        var errorDescription: String? {
            switch self {
            case .ffmpegKitUnavailable:
                return "ffmpegkit is not linked in this build. Link a GPL variant of ffmpegkit (e.g. ffmpeg-kit-ios-min-gpl) to use VideoCompressorX264."
            case .x264Unavailable:
                return "This ffmpeg-kit build does not include libx264. Use a GPL variant (min-gpl / https-gpl / full-gpl)."
            }
        }
    }

    func compressVideo(
        inputURL: URL,
        outputURL: URL,
        onProgress: (@Sendable (Float) -> Void)? = nil
    ) async throws -> CompressionResult {
        throw CompressionError.ffmpegKitUnavailable
    }
}

#endif
