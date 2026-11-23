import Cocoa
import FlutterMacOS

public class CompressionGunPlugin: NSObject, FlutterPlugin, CompressionGunPluginApi {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = CompressionGunPlugin()
    CompressionGunPluginApiSetup.setUp(binaryMessenger: registrar.messenger, api: instance)
  }

  public func compressImage(config: CompressionConfig) async throws -> String? {
    // TODO: Perform actual image compression
    return config.path
  }
}
