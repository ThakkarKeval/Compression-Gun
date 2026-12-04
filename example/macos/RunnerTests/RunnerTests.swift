import Cocoa
import CoreGraphics
import FlutterMacOS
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
}
