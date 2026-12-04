import CoreGraphics
import Flutter
import Foundation
import ImageIO
import UniformTypeIdentifiers

public class CompressionGunPlugin: NSObject, FlutterPlugin, CompressionGunPluginApi, @unchecked Sendable {
  private var flutterApi: CompressionGunFlutterApi?
  private let taskRegistry = VideoTaskRegistry()

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = CompressionGunPlugin(binaryMessenger: registrar.messenger())
    CompressionGunPluginApiSetup.setUp(binaryMessenger: registrar.messenger(), api: instance)
  }

  init(binaryMessenger: FlutterBinaryMessenger? = nil) {
    if let binaryMessenger {
      self.flutterApi = CompressionGunFlutterApi(binaryMessenger: binaryMessenger)
    } else {
      self.flutterApi = nil
    }
    super.init()
  }

  func compressImage(config: CompressionConfig) async throws -> String? {
    let rawPath = config.path.trimmingCharacters(in: .whitespacesAndNewlines)
    let quality = config.quality
    let maxWidth = config.maxWidth
    let maxHeight = config.maxHeight

    return try await Task.detached(priority: .userInitiated) {
      try Self.compressImageSync(
        rawPath: rawPath,
        quality: quality,
        maxWidth: maxWidth,
        maxHeight: maxHeight
      )
    }.value
  }

  func compressVideo(config: VideoCompressionConfig) async throws -> VideoCompressionResult {
    let rawPath = config.path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !rawPath.isEmpty else {
      throw PigeonError(
        code: "INVALID_ARGUMENT",
        message: "Input video path must not be empty.",
        details: nil
      )
    }

    let resolvedInputPath = Self.resolveFilePath(rawPath)
    guard FileManager.default.fileExists(atPath: resolvedInputPath) else {
      throw PigeonError(
        code: "FILE_NOT_FOUND",
        message: "Input video file does not exist: \(resolvedInputPath)",
        details: nil
      )
    }

    let outputURL: URL
    if let rawOutputPath = config.outputPath?.trimmingCharacters(in: .whitespacesAndNewlines) {
      guard !rawOutputPath.isEmpty else {
        throw PigeonError(
          code: "INVALID_ARGUMENT",
          message: "outputPath must not be empty when provided.",
          details: nil
        )
      }
      let resolvedOutputPath = Self.resolveFilePath(rawOutputPath)
      outputURL = URL(fileURLWithPath: resolvedOutputPath)
      try FileManager.default.createDirectory(
        at: outputURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
    } else {
      let outputDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("compression_gun", isDirectory: true)
      try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
      outputURL = outputDir.appendingPathComponent("compressed_\(UUID().uuidString).mp4")
    }

    let inputURL = URL(fileURLWithPath: resolvedInputPath)
    let engine = config.engine
    let taskId = config.taskId?.trimmingCharacters(in: .whitespacesAndNewlines)
    let flutterApi = self.flutterApi

    let progressHandler: (@Sendable (Float) -> Void)?
    if let taskId, !taskId.isEmpty, let flutterApi {
      let apiBox = UncheckedSendableBox(flutterApi)
      progressHandler = { progress in
        Task { @MainActor in
          try? await apiBox.value.onVideoProgress(taskId: taskId, progress: Double(progress))
        }
      }
    } else {
      progressHandler = nil
    }

    let task = Task.detached(priority: .userInitiated) {
      try await Self.runVideoCompression(
        engine: engine,
        inputURL: inputURL,
        outputURL: outputURL,
        onProgress: progressHandler
      )
    }

    if let taskId, !taskId.isEmpty {
      taskRegistry.insert(task, for: taskId)
    }

    defer {
      if let taskId, !taskId.isEmpty {
        taskRegistry.remove(taskId)
      }
    }

    do {
      return try await task.value
    } catch is CancellationError {
      throw PigeonError(
        code: "CANCELLED",
        message: "Video compression was cancelled.",
        details: nil
      )
    } catch let pigeonError as PigeonError {
      throw pigeonError
    } catch {
      throw Self.mapVideoError(error)
    }
  }

  func cancelVideoCompression(taskId: String) throws {
    let trimmed = taskId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw PigeonError(
        code: "INVALID_ARGUMENT",
        message: "taskId must not be empty.",
        details: nil
      )
    }
    taskRegistry.cancel(trimmed)
  }

  private static func runVideoCompression(
    engine: IosVideoCompressorEngine,
    inputURL: URL,
    outputURL: URL,
    onProgress: (@Sendable (Float) -> Void)?
  ) async throws -> VideoCompressionResult {
    switch engine {
    case .avFoundationFast:
      let result = try await AVFoundationFastCompressor.shared.compressVideo(
        inputURL: inputURL,
        outputURL: outputURL,
        onProgress: onProgress
      )
      return VideoCompressionResult(
        outputPath: result.outputURL.path,
        encoder: result.encoder,
        bitrate: nil,
        durationSeconds: result.duration,
        usedOriginal: result.usedOriginal
      )

    case .ffmpegVideoToolbox:
      let result = try await VideoCompressor.shared.compressVideo(
        inputURL: inputURL,
        outputURL: outputURL,
        onProgress: onProgress
      )
      return VideoCompressionResult(
        outputPath: result.outputURL.path,
        encoder: result.encoder,
        bitrate: Int64(result.bitrate),
        durationSeconds: result.duration,
        usedOriginal: result.usedOriginal
      )

    case .ffmpegX264:
      let result = try await VideoCompressorX264.shared.compressVideo(
        inputURL: inputURL,
        outputURL: outputURL,
        onProgress: onProgress
      )
      return VideoCompressionResult(
        outputPath: result.outputURL.path,
        encoder: result.encoder,
        bitrate: Int64(result.bitrateCap),
        durationSeconds: result.duration,
        usedOriginal: result.usedOriginal
      )
    }
  }

  private static func mapVideoError(_ error: Error) -> PigeonError {
    if let vcError = error as? VideoCompressor.CompressionError {
      if case .ffmpegKitUnavailable = vcError {
        return PigeonError(
          code: "FFMPEG_KIT_UNAVAILABLE",
          message: vcError.localizedDescription,
          details: nil
        )
      }
    }
    if let x264Error = error as? VideoCompressorX264.CompressionError {
      switch x264Error {
      case .ffmpegKitUnavailable:
        return PigeonError(
          code: "FFMPEG_KIT_UNAVAILABLE",
          message: x264Error.localizedDescription,
          details: nil
        )
      case .x264Unavailable:
        return PigeonError(
          code: "X264_UNAVAILABLE",
          message: x264Error.localizedDescription,
          details: nil
        )
      default:
        break
      }
    }
    return PigeonError(
      code: "VIDEO_COMPRESSION_ERROR",
      message: error.localizedDescription,
      details: nil
    )
  }

  private static func compressImageSync(
    rawPath: String,
    quality: Int64,
    maxWidth: Int64?,
    maxHeight: Int64?
  ) throws -> String {
    guard !rawPath.isEmpty else {
      throw PigeonError(
        code: "INVALID_ARGUMENT",
        message: "Input image path must not be empty.",
        details: nil
      )
    }

    guard (0...100).contains(quality) else {
      throw PigeonError(
        code: "INVALID_ARGUMENT",
        message: "Compression quality must be between 0 and 100, got \(quality).",
        details: nil
      )
    }

    if let maxWidth, maxWidth <= 0 {
      throw PigeonError(
        code: "INVALID_ARGUMENT",
        message: "maxWidth must be positive, got \(maxWidth).",
        details: nil
      )
    }

    if let maxHeight, maxHeight <= 0 {
      throw PigeonError(
        code: "INVALID_ARGUMENT",
        message: "maxHeight must be positive, got \(maxHeight).",
        details: nil
      )
    }

    let resolvedPath = resolveFilePath(rawPath)
    guard FileManager.default.fileExists(atPath: resolvedPath) else {
      throw PigeonError(
        code: "FILE_NOT_FOUND",
        message: "Input file does not exist: \(resolvedPath)",
        details: nil
      )
    }

    let inputURL = URL(fileURLWithPath: resolvedPath)
    guard let imageSource = CGImageSourceCreateWithURL(inputURL as CFURL, nil) else {
      throw PigeonError(
        code: "DECODE_ERROR",
        message: "Failed to open image source: \(resolvedPath)",
        details: nil
      )
    }

    guard
      let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
      let pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int,
      let pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int,
      pixelWidth > 0,
      pixelHeight > 0
    else {
      throw PigeonError(
        code: "DECODE_ERROR",
        message: "Failed to read image dimensions for: \(resolvedPath)",
        details: nil
      )
    }

    let orientation = (properties[kCGImagePropertyOrientation] as? UInt32) ?? 1
    let swapsAxes = (5...8).contains(orientation)
    let orientedWidth = swapsAxes ? pixelHeight : pixelWidth
    let orientedHeight = swapsAxes ? pixelWidth : pixelHeight

    let targetSize = calculateTargetSize(
      srcWidth: orientedWidth,
      srcHeight: orientedHeight,
      maxWidth: maxWidth.map(Int.init),
      maxHeight: maxHeight.map(Int.init)
    )

    let thumbnailOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(targetSize.width, targetSize.height),
    ]

    guard
      var cgImage = CGImageSourceCreateThumbnailAtIndex(
        imageSource,
        0,
        thumbnailOptions as CFDictionary
      )
    else {
      throw PigeonError(
        code: "DECODE_ERROR",
        message: "Failed to decode image: \(resolvedPath)",
        details: nil
      )
    }

    let hasAlpha =
      cgImage.alphaInfo != .none
      && cgImage.alphaInfo != .noneSkipFirst
      && cgImage.alphaInfo != .noneSkipLast

    if cgImage.width != targetSize.width || cgImage.height != targetSize.height || hasAlpha {
      guard let normalizedImage = renderOpaqueRGB(cgImage, size: targetSize) else {
        throw PigeonError(
          code: "COMPRESSION_ERROR",
          message: "Failed to resize image: \(resolvedPath)",
          details: nil
        )
      }
      cgImage = normalizedImage
    }

    let outputDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("compression_gun", isDirectory: true)
    try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    let outputURL = outputDir.appendingPathComponent("compressed_\(UUID().uuidString).jpg")

    guard
      let destination = CGImageDestinationCreateWithURL(
        outputURL as CFURL,
        UTType.jpeg.identifier as CFString,
        1,
        nil
      )
    else {
      throw PigeonError(
        code: "COMPRESSION_ERROR",
        message: "Failed to create JPEG destination at: \(outputURL.path)",
        details: nil
      )
    }

    let destinationOptions: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: Double(quality) / 100.0
    ]
    CGImageDestinationAddImage(destination, cgImage, destinationOptions as CFDictionary)

    guard CGImageDestinationFinalize(destination) else {
      throw PigeonError(
        code: "COMPRESSION_ERROR",
        message: "Failed to write compressed JPEG to: \(outputURL.path)",
        details: nil
      )
    }

    return outputURL.path
  }

  private static func resolveFilePath(_ path: String) -> String {
    if path.hasPrefix("file://"), let url = URL(string: path) {
      return url.path
    }
    return path
  }

  private static func renderOpaqueRGB(
    _ image: CGImage,
    size: (width: Int, height: Int)
  ) -> CGImage? {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard
      let context = CGContext(
        data: nil,
        width: size.width,
        height: size.height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      )
    else {
      return nil
    }

    context.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
    return context.makeImage()
  }

  static func calculateTargetSize(
    srcWidth: Int,
    srcHeight: Int,
    maxWidth: Int?,
    maxHeight: Int?
  ) -> (width: Int, height: Int) {
    guard srcWidth > 0, srcHeight > 0 else {
      return (srcWidth, srcHeight)
    }

    var scale = 1.0
    if let maxWidth, srcWidth > maxWidth {
      scale = min(scale, Double(maxWidth) / Double(srcWidth))
    }
    if let maxHeight, srcHeight > maxHeight {
      scale = min(scale, Double(maxHeight) / Double(srcHeight))
    }

    guard scale < 1.0 else {
      return (srcWidth, srcHeight)
    }

    let targetWidth = max(1, Int((Double(srcWidth) * scale).rounded()))
    let targetHeight = max(1, Int((Double(srcHeight) * scale).rounded()))
    return (targetWidth, targetHeight)
  }

  private final class VideoTaskRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [String: Task<VideoCompressionResult, Error>] = [:]

    func insert(_ task: Task<VideoCompressionResult, Error>, for taskId: String) {
      lock.lock()
      tasks[taskId] = task
      lock.unlock()
    }

    func remove(_ taskId: String) {
      lock.lock()
      tasks.removeValue(forKey: taskId)
      lock.unlock()
    }

    func cancel(_ taskId: String) {
      lock.lock()
      let task = tasks[taskId]
      lock.unlock()
      task?.cancel()
    }
  }

  private final class UncheckedSendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) {
      self.value = value
    }
  }
}
