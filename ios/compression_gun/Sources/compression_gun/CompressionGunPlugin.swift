import Flutter
import UIKit

public class CompressionGunPlugin: NSObject, FlutterPlugin, CompressionGunPluginApi {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = CompressionGunPlugin()
    CompressionGunPluginApiSetup.setUp(binaryMessenger: registrar.messenger(), api: instance)
  }

  public func getPlatformVersion() throws -> String {
    return "iOS " + UIDevice.current.systemVersion
  }
}
