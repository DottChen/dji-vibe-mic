import Foundation
import ImageIO
import Metal

/// Matches the eight floats in Transmitter.metal. Angles are in radians.
nonisolated struct MicPose: Hashable, Sendable {
  var yaw: Float = -0.69
  var pitch: Float = 0.22
  var roll: Float = -0.24
  var link: Float = 0
  var power: Float = 0
  var connected: Float = 0
  var span: Float = 3.12
  var samples: Float = 2
}

/// The on-screen view uses one background actor. Stale drag positions are dropped
/// before encoding. A stationary, hidden or closed window needs no display link.
actor MicFrames {
  static let shared = MicFrames()
  private lazy var renderer = try? TransmitterRenderer()

  func frame(_ pose: MicPose, side: Int) -> CGImage? {
    guard !Task.isCancelled, let renderer, !Task.isCancelled else { return nil }
    return renderer.render(pose, side: side)
  }
}

nonisolated final class TransmitterRenderer {
  enum Failure: Error { case missingResources, unavailable }

  private let queue: MTLCommandQueue
  private let pipeline: MTLComputePipelineState
  private let emblem: MTLTexture
  private var canvas: MTLTexture?

  init(resources: URL? = Bundle.main.resourceURL) throws {
    guard let resources else { throw Failure.missingResources }
    let file = resources.appendingPathComponent("Transmitter.metal")
    let metal = try String(contentsOf: file, encoding: .utf8)
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
      let kernel = try device.makeLibrary(source: metal, options: nil)
        .makeFunction(name: "transmitter")
    else { throw Failure.unavailable }
    pipeline = try device.makeComputePipelineState(function: kernel)
    self.queue = queue

    let url = resources.appendingPathComponent("Inlay.png")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let mask = CGImageSourceCreateImageAtIndex(source, 0, nil),
      mask.width == 1024, mask.height == 640, mask.bitsPerPixel == 8,
      let data = mask.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
      CFDataGetLength(data) >= mask.bytesPerRow * mask.height
    else { throw Failure.missingResources }
    let desc = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .r8Unorm, width: mask.width, height: mask.height, mipmapped: false)
    desc.storageMode = .shared
    desc.usage = .shaderRead
    guard let emblem = device.makeTexture(descriptor: desc) else { throw Failure.unavailable }
    emblem.replace(
      region: MTLRegionMake2D(0, 0, mask.width, mask.height), mipmapLevel: 0,
      withBytes: bytes, bytesPerRow: mask.bytesPerRow)
    self.emblem = emblem
  }

  /// Call serially, off the main thread. Offscreen tests can also use this without a window.
  func render(_ pose: MicPose, side: Int) -> CGImage? {
    guard (1...2048).contains(side), (1...4).contains(pose.samples) else { return nil }
    if canvas?.width != side {
      let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba8Unorm, width: side, height: side, mipmapped: false)
      desc.storageMode = .shared
      desc.usage = .shaderWrite
      canvas = queue.device.makeTexture(descriptor: desc)
    }
    guard let canvas, let command = queue.makeCommandBuffer(),
      let encoder = command.makeComputeCommandEncoder()
    else { return nil }
    var uniforms = pose
    encoder.setComputePipelineState(pipeline)
    encoder.setBytes(&uniforms, length: MemoryLayout<MicPose>.stride, index: 0)
    encoder.setTexture(canvas, index: 0)
    encoder.setTexture(emblem, index: 1)
    let width = pipeline.threadExecutionWidth
    let height = min(4, pipeline.maxTotalThreadsPerThreadgroup / width)
    encoder.dispatchThreads(
      MTLSize(width: side, height: side, depth: 1),
      threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
    encoder.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { return nil }
    let stride = side * 4
    var rgba = Data(count: stride * side)
    rgba.withUnsafeMutableBytes { buffer in
      canvas.getBytes(
        buffer.baseAddress!, bytesPerRow: stride, from: MTLRegionMake2D(0, 0, side, side),
        mipmapLevel: 0)
    }
    guard let provider = CGDataProvider(data: rgba as CFData),
      let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { return nil }
    return CGImage(
      width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: stride, space: space,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
  }
}
