import CoreGraphics
import FlutterMacOS
import Foundation
import ImageIO
import UniformTypeIdentifiers

public class CompressionGunPlugin: NSObject, FlutterPlugin, CompressionGunPluginApi {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = CompressionGunPlugin()
    CompressionGunPluginApiSetup.setUp(binaryMessenger: registrar.messenger, api: instance)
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
    throw PigeonError(
      code: "UNIMPLEMENTED",
      message: "Video compression is currently only supported on iOS.",
      details: nil
    )
  }

  func cancelVideoCompression(taskId: String) throws {
    throw PigeonError(
      code: "UNIMPLEMENTED",
      message: "Video compression is currently only supported on iOS.",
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
}
