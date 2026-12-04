//
//  VideoCompressor.swift
//
//  FFmpeg-based video compressor for iOS.
//  Combines the Android (Kotlin) logic with the VideoToolbox pipeline:
//    - probe metadata (FFprobe first, AVFoundation as fallback)
//    - bypass compression when the file is already small / within target
//    - HDR -> SDR tonemapping
//    - ordered fallback attempts (GPU -> CPU scale -> software decode)
//    - progress + cancellation
//    - revert to original if the output grew
//

import AVFoundation
import CoreMedia
import Foundation

#if canImport(ffmpegkit)
import ffmpegkit

final class VideoCompressor: Sendable {

    static let shared = VideoCompressor()
    private init() {}

    /// Filter list of this ffmpeg-kit build (read once).
    private static let availableFilters: String = {
        FFmpegKit.execute("-hide_banner -filters")?.getOutput() ?? ""
    }()

    /// True when this build includes the scale_vt filter (needs a build targeting iOS 16+).
    /// Used for GPU scaling and GPU HDR -> SDR conversion.
    private static let hasScaleVT: Bool = availableFilters.contains(" scale_vt ")

    /// True when this build includes zscale (needs --enable-lib-zimg).
    /// Used for the CPU HDR -> SDR fallback.
    private static let hasZscale: Bool = availableFilters.contains(" zscale ")

    // MARK: - Constants (mirror the Android VideoCompressionObject)

    private enum Config {
        static let defaultVideoBitrate = 2_200_000  // bps
        static let defaultAudioBitrate = 128_000  // bps
        static let maxFps = 30.0
        static let maxFpsInt = 30
        static let maxDimension = 720  // shorter side
        static let hdrFallbackMaxDimension = 480
        static let skipCompressionMaxSize: Int64 = 3 * 1024 * 1024
        static let maxAudioSampleRate = 48_000

        static let targetBitrateFactor = 1.0
        static let progressInterval: TimeInterval = 0.15
    }

    // MARK: - Result / Errors

    struct CompressionResult {
        let outputURL: URL
        /// Human-readable description of which path produced the file.
        let encoder: String
        /// Video bitrate in bps (0 if the original was copied and bitrate is unknown).
        let bitrate: Int
        let duration: TimeInterval
        /// True when the original file was copied instead of re-encoded
        /// (already small / within target, or the re-encode came out bigger).
        let usedOriginal: Bool
    }

    enum CompressionError: LocalizedError {
        case invalidInput(String)
        case noVideoTrack
        case ffmpegKitUnavailable
        case sessionCreationFailed
        case encodingFailed(String)
        case outputFileMissing

        var errorDescription: String? {
            switch self {
            case .invalidInput(let details): return details
            case .noVideoTrack: return "No video track found in the input file."
            case .ffmpegKitUnavailable:
                return "ffmpegkit is not linked in this build."
            case .sessionCreationFailed: return "FFmpeg could not create a session."
            case .encodingFailed(let details): return details
            case .outputFileMissing: return "FFmpeg finished, but the output file was not found."
            }
        }
    }

    // MARK: - Public API

    /// Compresses a video to roughly 720p / 30fps / <= 2.2 Mbps.
    /// - Parameter onProgress: 0...100. Called from an FFmpeg thread, so
    ///   hop to the main actor before touching UI. Progress restarts if a
    ///   fallback attempt is needed. Calls are throttled (see Config.progressInterval).
    /// Supports Task cancellation (the running FFmpeg session is cancelled
    /// and the partial output is deleted).
    func compressVideo(
        inputURL: URL,
        outputURL: URL,
        onProgress: (@Sendable (Float) -> Void)? = nil
    ) async throws -> CompressionResult {

        let startTime = Date()
        let fm = FileManager.default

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
                bitrate: info.videoBitrate,
                duration: Date().timeIntervalSince(startTime),
                usedOriginal: true
            )
        }

        // 4. Try each attempt in order until one succeeds
        let attempts = buildAttempts(for: info)
        var lastError: Error?
        if attempts.isEmpty {
            throw CompressionError.encodingFailed(
                "HDR video needs scale_vt (GPU) or zscale (CPU), and this FFmpeg build has neither."
            )
        }
        log(
            "scale_vt available: \(Self.hasScaleVT), zscale available: \(Self.hasZscale), size: \(info.width)x\(info.height), high fps: \(info.isHighFps)"
        )
        log("Attempt order: \(attempts.map(\.label).joined(separator: " -> "))")

        for attempt in attempts {
            try Task.checkCancellation()
            try removeIfExists(outputURL)

            let bitrate = resolveVideoBitrate(info: info, attempt: attempt)
            let t0 = Date()
            do {
                try await execute(
                    attempt: attempt,
                    info: info,
                    bitrate: bitrate,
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

            // 5. If the output is not smaller (and not HDR, where the SDR
            //    conversion is the point), keep the original instead.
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
                bitrate: bitrate,
                duration: Date().timeIntervalSince(startTime),
                usedOriginal: usedOriginal
            )
        }

        try? removeIfExists(outputURL)
        throw lastError ?? CompressionError.encodingFailed("Compression failed.")
    }

    // MARK: - Source info

    private struct SourceInfo: CustomStringConvertible {
        let durationMs: Double
        let fileSize: Int64
        /// Stored (unrotated) frame size.
        let width: Int
        let height: Int
        let videoCodec: String
        let videoBitrate: Int  // bps, 0 = unknown
        let audioBitrate: Int  // bps, 0 = unknown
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

        // Primary: FFprobe. Fallback: AVFoundation (fills only missing values).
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
            ? Int(Double(size) * 8 * 1000 / durationMs)  // bytes*8 / ms*1000 = bps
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

    /// Keeps good values from `primary`, only fills the gaps from `fallback`.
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

    /// HDR10 / Dolby Vision (smpte2084) or HLG (arib-std-b67, iPhone default).
    private func isHDRColorTransfer(_ transfer: String?) -> Bool {
        guard let transfer else { return false }
        return transfer == "smpte2084" || transfer == "arib-std-b67"
    }

    // MARK: - Bypass / bitrate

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

    private func resolveVideoBitrate(info: SourceInfo, attempt: Attempt) -> Int {
        let outShort =
            info.shortSide > 0
            ? min(info.shortSide, attempt.maxDimension)
            : attempt.maxDimension
        let ceiling = bitrateCeiling(forShortSide: outShort)
        let target = Int(Double(ceiling) * Config.targetBitrateFactor)
        return info.videoBitrate > 0 ? min(info.videoBitrate, target) : target
    }

    private func resolveAudioBitrate(_ source: Int) -> Int {
        source > 0 ? min(source, Config.defaultAudioBitrate) : Config.defaultAudioBitrate
    }

    // MARK: - Attempts

    private struct Attempt {
        let label: String
        /// Use `-hwaccel videotoolbox` for decoding.
        let hardwareDecode: Bool
        /// Keep decoded frames in GPU memory (needs scale_vt, FFmpeg 6.1+).
        let keepFramesOnGPU: Bool
        /// Leave rotation as metadata instead of rotating pixels.
        let disableAutorotate: Bool
        /// Shorter-side cap for this attempt.
        let maxDimension: Int
        let useHDRTonemap: Bool
        /// Explicit target size, only used by the GPU (scale_vt) pipeline.
        let gpuTargetSize: (width: Int, height: Int)?
        /// Software decode, then upload frames to the GPU for scale_vt
        /// (used when the hardware decoder fails on an HDR video).
        var uploadToGPU = false
        /// HDR -> SDR on the GPU: scale_vt converts colors, then frames are
        /// downloaded as 8-bit nv12 (the H.264 encoder is 8-bit only).
        var hdrOnGPU = false
    }

    /// Ordered from fastest to most conservative (same idea as Android's 3 attempts).
    private func buildAttempts(for info: SourceInfo) -> [Attempt] {
        let cap = Config.maxDimension
        let hdrCap = Config.hdrFallbackMaxDimension

        if info.isHDR {
            var attempts: [Attempt] = []

            // 1-2. GPU: scale_vt with BT.709 output makes VideoToolbox convert HLG/PQ -> SDR.
            if Self.hasScaleVT, info.width > 0, info.height > 0 {
                let size = scaledSize(width: info.width, height: info.height)
                attempts.append(
                    Attempt(
                        label: "VideoToolbox (HW decode, GPU HDR->SDR)",
                        hardwareDecode: true,
                        keepFramesOnGPU: true,
                        disableAutorotate: true,
                        maxDimension: cap,
                        useHDRTonemap: false,
                        gpuTargetSize: size,
                        hdrOnGPU: true
                    )
                )
                attempts.append(
                    Attempt(
                        label: "VideoToolbox (SW decode, GPU HDR->SDR)",
                        hardwareDecode: false,
                        keepFramesOnGPU: false,
                        disableAutorotate: true,
                        maxDimension: cap,
                        useHDRTonemap: false,
                        gpuTargetSize: size,
                        uploadToGPU: true,
                        hdrOnGPU: true
                    )
                )
            }

            // 3-5. CPU safety net: zscale + hable tone mapping (needs libzimg).
            guard Self.hasZscale else { return attempts }
            return attempts + [
                Attempt(
                    label: "VideoToolbox (HW decode, CPU HDR->SDR tonemap)",
                    hardwareDecode: true,
                    keepFramesOnGPU: false,
                    disableAutorotate: false,
                    maxDimension: cap,
                    useHDRTonemap: true,
                    gpuTargetSize: nil
                ),
                Attempt(
                    label: "VideoToolbox (SW decode, CPU HDR->SDR tonemap)",
                    hardwareDecode: false,
                    keepFramesOnGPU: false,
                    disableAutorotate: false,
                    maxDimension: cap,
                    useHDRTonemap: true,
                    gpuTargetSize: nil
                ),
                Attempt(
                    label: "VideoToolbox (SW decode, CPU HDR->SDR tonemap, \(hdrCap)p)",
                    hardwareDecode: false,
                    keepFramesOnGPU: false,
                    disableAutorotate: false,
                    maxDimension: hdrCap,
                    useHDRTonemap: true,
                    gpuTargetSize: nil
                ),
            ]
        }

        var attempts: [Attempt] = []

        // GPU pipeline needs an explicit size, so only when we know the dimensions.
        if Self.hasScaleVT, info.width > 0, info.height > 0 {
            attempts.append(
                Attempt(
                    label: "VideoToolbox (GPU scaling)",
                    hardwareDecode: true,
                    keepFramesOnGPU: true,
                    disableAutorotate: true,
                    maxDimension: cap,
                    useHDRTonemap: false,
                    gpuTargetSize: scaledSize(width: info.width, height: info.height)
                )
            )
        }

        attempts.append(contentsOf: [
            Attempt(
                label: "VideoToolbox (HW decode, CPU scaling)",
                hardwareDecode: true,
                keepFramesOnGPU: false,
                disableAutorotate: false,
                maxDimension: cap,
                useHDRTonemap: false,
                gpuTargetSize: nil
            ),
            Attempt(
                label: "VideoToolbox (SW decode, CPU scaling)",
                hardwareDecode: false,
                keepFramesOnGPU: false,
                disableAutorotate: false,
                maxDimension: cap,
                useHDRTonemap: false,
                gpuTargetSize: nil
            ),
        ])
        return attempts
    }

    // MARK: - Filters

    /// Shorter side at most 720; both sides even. Based on the stored (unrotated) size.
    private func scaledSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let shortSide = CGFloat(min(width, height))
        let scale =
            shortSide > CGFloat(Config.maxDimension)
            ? CGFloat(Config.maxDimension) / shortSide
            : 1

        func even(_ value: Int) -> Int {
            max(2, Int((CGFloat(value) * scale / 2).rounded()) * 2)
        }
        return (even(width), even(height))
    }

    /// Expression-based scaling: shorter side <= maxDimension, never upscales,
    /// -2 keeps aspect ratio with an even size. `\,` escapes commas for FFmpeg.
    private func scaleExpression(maxDimension m: Int) -> String {
        "w=if(gt(iw\\,ih)\\,-2\\,min(\(m)\\,iw)):h=if(gt(iw\\,ih)\\,min(\(m)\\,ih)\\,-2)"
    }

    private func buildVideoFilter(info: SourceInfo, attempt: Attempt) -> String {
        var parts: [String] = []

        // fps first so only <= 30 frames/sec reach the (expensive) scaler / tonemapper.
        if info.isHighFps {
            parts.append("fps=\(Config.maxFpsInt)")
        }

        if let size = attempt.gpuTargetSize {
            // Software-decoded frames must be uploaded first. HDR (HLG/PQ) is always 10-bit -> p010le.
            if attempt.uploadToGPU {
                parts.append("format=p010le,hwupload")
            }
            parts.append(
                "scale_vt=w=\(size.width):h=\(size.height)"
                    + ":color_matrix=bt709:color_primaries=bt709:color_transfer=bt709"
            )
            // scale_vt keeps the 10-bit p010le storage; hwdownload must name that exact format,
            // then convert the (already SDR, 720p) frame to 8-bit nv12.
            if attempt.hdrOnGPU {
                parts.append("hwdownload,format=p010le,format=nv12")
            }
        } else if attempt.useHDRTonemap {
            // npl=203: HDR reference white (ITU-R BT.2408), same idea as Apple's conversion.
            // npl=100 made HLG about 2x too bright (hazy, washed-out look).
            parts.append(
                "zscale=\(scaleExpression(maxDimension: attempt.maxDimension)):t=linear:npl=203,"
                    + "format=gbrpf32le,zscale=p=bt709,"
                    + "tonemap=tonemap=hable:desat=0,"
                    + "zscale=t=bt709:m=bt709:r=tv,format=yuv420p"
            )
        } else {
            parts.append(
                "scale=\(scaleExpression(maxDimension: attempt.maxDimension)):flags=lanczos+accurate_rnd+full_chroma_int"
                    + ":in_color_matrix=bt709:out_color_matrix=bt709:in_range=tv:out_range=tv"
            )
        }

        return parts.joined(separator: ",")
    }

    // MARK: - Arguments

    private func buildArguments(
        attempt: Attempt,
        info: SourceInfo,
        bitrate: Int,
        inputURL: URL,
        outputURL: URL
    ) -> [String] {

        var args = ["-hide_banner", "-y"]

        if attempt.hardwareDecode {
            args += ["-hwaccel", "videotoolbox"]
        }
        if attempt.keepFramesOnGPU {
            args += ["-hwaccel_output_format", "videotoolbox_vld"]
        }
        if attempt.uploadToGPU {
            // GPU device for hwupload + scale_vt when decoding in software.
            args += ["-init_hw_device", "videotoolbox=vt", "-filter_hw_device", "vt"]
        }
        if attempt.disableAutorotate {
            args += ["-noautorotate"]
        }
        // FFmpeg's VideoToolbox decoder waits for each frame before sending
        // the next, so decoding dominates. High-fps iPhone recordings mark
        // some frames as non-reference; the fps filter drops half the frames
        // anyway, so skip decoding those. No effect if the file has none.
        if attempt.keepFramesOnGPU || attempt.uploadToGPU, info.isHighFps {
            args += ["-skip_frame", "noref"]
        }

        let threads = filterThreadCount()
        args += ["-filter_threads", "\(threads)", "-filter_complex_threads", "\(threads)"]
        args += ["-i", inputURL.path, "-map", "0:v:0"]
        if info.hasAudio {
            args += ["-map", "0:a:0?"]
        }

        args += ["-vf", buildVideoFilter(info: info, attempt: attempt)]

        args += [
            "-c:v", "h264_videotoolbox",
            "-b:v", "\(bitrate)",
            "-maxrate", "\(bitrate * 3 / 2)",
            "-bufsize", "\(bitrate * 2)",
            "-profile:v", "high",
            "-g", "60",
            "-prio_speed", "1",
        ]
        // nv12 is VideoToolbox's native format. Skip for GPU frames
        // (no CPU conversion possible) and HDR (filter already ends in yuv420p).
        if !attempt.keepFramesOnGPU && !attempt.useHDRTonemap {
            args += ["-pix_fmt", "nv12"]
        }

        // Tag output as standard SDR so players render colors correctly.
        args += [
            "-colorspace", "bt709",
            "-color_primaries", "bt709",
            "-color_trc", "bt709",
        ]

        if info.hasAudio {
            args += [
                "-c:a", "aac",
                "-b:a", "\(resolveAudioBitrate(info.audioBitrate))",
                "-ac", "2",
            ]
            if info.audioSampleRate > Config.maxAudioSampleRate {
                args += ["-ar", "\(Config.maxAudioSampleRate)"]
            }
        } else {
            args += ["-an"]
        }

        args += [
            "-max_muxing_queue_size", "1024",
            "-movflags", "+faststart",
            outputURL.path,
        ]
        return args
    }

    // MARK: - Execute FFmpeg

    private func execute(
        attempt: Attempt,
        info: SourceInfo,
        bitrate: Int,
        inputURL: URL,
        outputURL: URL,
        onProgress: (@Sendable (Float) -> Void)?
    ) async throws {

        let arguments = buildArguments(
            attempt: attempt,
            info: info,
            bitrate: bitrate,
            inputURL: inputURL,
            outputURL: outputURL
        )

        log("Running: \(attempt.label)")
        log("Target video bitrate: \(bitrate) bps")
        log("FFmpeg arguments: \(arguments.joined(separator: " "))")

        let durationMs = max(info.durationMs, 1)
        let box = SessionBox()
        let throttle = ProgressThrottle(interval: Config.progressInterval)
        let problems = LogCollector()

        let session: FFmpegSession? = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<FFmpegSession?, Never>) in
                let started = FFmpegKit.execute(
                    withArgumentsAsync: arguments,
                    withCompleteCallback: { completed in
                        cont.resume(returning: completed)
                    },
                    withLogCallback: { entry in
                        guard let entry, entry.getLevel() <= 24,
                              let message = entry.getMessage()?.trimmingCharacters(
                                in: .whitespacesAndNewlines
                              ),
                              !message.isEmpty
                        else { return }
                        let tag = entry.getLevel() <= 16 ? "ERROR" : "WARNING"
                        problems.append("\(tag): \(message)")
                        self.log("[FFmpeg \(tag)] \(message)")
                    },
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
            let code = session.getReturnCode()?.getValue() ?? -1
            log(
                """
                ========== FFmpeg FAILED: \(attempt.label) ==========
                Return code: \(code)\(ReturnCode.isCancel(session.getReturnCode()) ? " (cancelled)" : "")
                Warnings / errors (\(problems.count)):
                \(problems.text.isEmpty ? "(none reported by FFmpeg)" : problems.text)
                Fail stack trace: \(session.getFailStackTrace() ?? "(none)")
                =====================================================
                """
            )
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

    private final class LogCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []

        func append(_ line: String) {
            lock.lock()
            defer { lock.unlock() }
            if lines.count < 200 { lines.append(line) }
        }
        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return lines.count
        }
        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return lines.joined(separator: "\n")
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

    // MARK: - Thermal

    private func filterThreadCount() -> Int {
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: return 2
        default: return 4
        }
    }

    private func thermalStateName() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    // MARK: - File helpers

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
        print("[VideoCompressor] \(message)")
        #endif
    }
}

#else

final class VideoCompressor: Sendable {
    static let shared = VideoCompressor()
    private init() {}

    struct CompressionResult {
        let outputURL: URL
        let encoder: String
        let bitrate: Int
        let duration: TimeInterval
        let usedOriginal: Bool
    }

    enum CompressionError: LocalizedError {
        case ffmpegKitUnavailable

        var errorDescription: String? {
            "ffmpegkit is not linked in this build. Link ffmpegkit (e.g. via CocoaPods with ffmpeg-kit-ios-min-gpl) to use VideoCompressor."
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
