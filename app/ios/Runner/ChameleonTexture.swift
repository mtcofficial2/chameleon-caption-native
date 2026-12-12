import CoreVideo
import Flutter

/// Zero-copy preview on iOS: the C++ core renders into an IOSurface-backed, Metal-compatible
/// CVPixelBuffer that Flutter (Impeller) samples directly. Hardware encode/decode uses
/// VideoToolbox through the core's FFmpeg h264_videotoolbox path.
final class ChameleonTexture: NSObject, FlutterTexture {
  private var buffer: CVPixelBuffer?
  let width: Int
  let height: Int

  init(width: Int, height: Int) {
    self.width = width
    self.height = height
    super.init()
    let attrs: [String: Any] = [kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
    CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
  }

  func render(renderer: UnsafeMutableRawPointer?, document: UnsafeMutableRawPointer?) -> Int32 {
    guard let buffer else { return -1 }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self)
    return ChameleonBridge.renderPreview(renderer, document: document, into: base, width: Int32(width), height: Int32(height),
                                         stride: Int32(CVPixelBufferGetBytesPerRow(buffer)))
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    guard let buffer else { return nil }
    return Unmanaged.passRetained(buffer)
  }
}

final class ChameleonTexturePlugin: NSObject, FlutterPlugin {
  private let registry: FlutterTextureRegistry
  private var textures: [Int64: ChameleonTexture] = [:]
  init(registry: FlutterTextureRegistry) { self.registry = registry }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "chameleon/texture", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(ChameleonTexturePlugin(registry: registrar.textures()), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let id = (args["textureId"] as? NSNumber)?.int64Value ?? -1
    switch call.method {
    case "create":
      let t = ChameleonTexture(width: args["width"] as? Int ?? 540, height: args["height"] as? Int ?? 960)
      let newId = registry.register(t)
      textures[newId] = t
      result(newId)
    case "render":
      guard let t = textures[id] else { return result(FlutterError(code: "no_texture", message: nil, details: nil)) }
      let r = UnsafeMutableRawPointer(bitPattern: (args["renderer"] as? NSNumber)?.intValue ?? 0)
      let d = UnsafeMutableRawPointer(bitPattern: (args["document"] as? NSNumber)?.intValue ?? 0)
      let rc = t.render(renderer: r, document: d)
      registry.textureFrameAvailable(id)
      result(rc)
    case "dispose":
      registry.unregisterTexture(id)
      textures[id] = nil
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
