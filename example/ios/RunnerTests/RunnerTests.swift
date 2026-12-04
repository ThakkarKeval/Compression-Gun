import AVFoundation
import CoreGraphics
import CoreVideo
import Flutter
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import compression_gun

struct RunnerTests {
  @Test func calculateTargetSizePreservesAspectRatio() {
    let landscape = CompressionGunPlugin.calculateTargetSize(
      srcWidth: 2000,
      srcHeight: 1000,
      maxWidth: 800,
      maxHeight: 600
    )
    #expect(landscape.width == 800)
    #expect(landscape.height == 400)

    let square = CompressionGunPlugin.calculateTargetSize(
      srcWidth: 1000,
      srcHeight: 1000,
      maxWidth: 800,
      maxHeight: 400
    )
    #expect(square.width == 400)
    #expect(square.height == 400)

    let noUpscale = CompressionGunPlugin.calculateTargetSize(
      srcWidth: 400,
      srcHeight: 300,
      maxWidth: 1000,
      maxHeight: 1000
    )
    #expect(noUpscale.width == 400)
    #expect(noUpscale.height == 300)
  }

  @Test func compressImageProducesResizedJpeg() async throws {
    let inputURL = try createTestPNG(width: 200, height: 100)
    defer { try? FileManager.default.removeItem(at: inputURL) }

    let plugin = CompressionGunPlugin()
    let outputPath = try await plugin.compressImage(
      config: CompressionConfig(path: inputURL.path, quality: 75, maxWidth: 100, maxHeight: 100)
    )

    let resolvedPath = try #require(outputPath)
    defer { try? FileManager.default.removeItem(atPath: resolvedPath) }
    #expect(FileManager.default.fileExists(atPath: resolvedPath))

    let source = try #require(CGImageSourceCreateWithURL(URL(fileURLWithPath: resolvedPath) as CFURL, nil))
    let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect((props[kCGImagePropertyPixelWidth] as? Int) == 100)
    #expect((props[kCGImagePropertyPixelHeight] as? Int) == 50)
  }

  @Test func compressVideoRejectsMissingFile() async {
    let plugin = CompressionGunPlugin()
    do {
      _ = try await plugin.compressVideo(
        config: VideoCompressionConfig(
          path: "/tmp/definitely_missing_\(UUID().uuidString).mp4",
          outputPath: nil,
          engine: .avFoundationFast,
          taskId: nil
        )
      )
      Issue.record("Expected FILE_NOT_FOUND PigeonError")
    } catch let error as PigeonError {
      #expect(error.code == "FILE_NOT_FOUND")
    } catch {
      Issue.record("Unexpected error type: \(error)")
    }
  }

  @Test func compressVideoWithAVFoundationFast() async throws {
    let inputURL = try await createTestMP4(width: 320, height: 240, frameCount: 15)
    defer { try? FileManager.default.removeItem(at: inputURL) }

    let plugin = CompressionGunPlugin()
    let result = try await plugin.compressVideo(
      config: VideoCompressionConfig(
        path: inputURL.path,
        outputPath: nil,
        engine: .avFoundationFast,
        taskId: nil
      )
    )
    defer { try? FileManager.default.removeItem(atPath: result.outputPath) }

    #expect(FileManager.default.fileExists(atPath: result.outputPath))
    #expect(!result.encoder.isEmpty)
    #expect(result.durationSeconds >= 0)
  }

  private func createTestPNG(width: Int, height: Int) throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("test_\(UUID().uuidString).png")
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = try #require(
      CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    )
    context.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let destination = try #require(
      CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    )
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return url
  }

  private func createTestMP4(width: Int, height: Int, frameCount: Int) async throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("test_video_\(UUID().uuidString).mp4")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
      ]
    )
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
      ]
    )
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)

    for frame in 0..<frameCount {
      while !input.isReadyForMoreMediaData {
        try await Task.sleep(nanoseconds: 5_000_000)
      }
      var pixelBuffer: CVPixelBuffer?
      CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
      let buffer = try #require(pixelBuffer)
      adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
    }

    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
    return url
  }
}
