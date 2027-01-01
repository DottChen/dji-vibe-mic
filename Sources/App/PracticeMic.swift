// Adapted from Misakago/dji-vibe-mic's 6-model Cycles/Metal Practice renderer (MIT, © 2026 Misakago).
import AppKit
import MetalKit
import RemoteCore
import SwiftUI

/// Reference positions of the Cycles lighting samples along the orbit for all 6 DJI models.
nonisolated struct PracticePose: Equatable, Hashable, Sendable {
  static let stops: [Float] = [0, 8, 12, 15, 18, 21, 24, 27, 35]
  static let textures = stops.dropLast().map { "Turn\(Int($0))" } + ["Rest", "Down"]

  let first: Int
  let blend: Float
  let camera: SIMD4<Float>
  let pulse: Float

  init(turn: Double, pressure: Double, reduced: Bool = false) {
    pulse = Float(max(0, min(1, pressure)))
    let press: Float = reduced ? 0 : pulse
    let time = Float(max(0, min(1, turn))) * 35
    func progress(_ frame: Float) -> Float {
      let u = Double(frame) / 35
      return Float(u * u * u * (10 + u * (-15 + 6 * u)))
    }
    if let next = Self.stops.firstIndex(where: { $0 > time }) {
      first = next - 1
      let lo = progress(Self.stops[first])
      let hi = progress(Self.stops[next])
      let angle = progress(time)
      camera = SIMD4(angle, lo, hi, press)
      blend = max(0, min(1, (angle - lo) / (hi - lo)))
    } else {
      first = Self.stops.count - 1
      camera = SIMD4(1, 1, 1, press)
      blend = press
    }
  }
}

/// Offscreen Metal renderer for all 6 DJI microphone models (`Resources/Models/<Model>/`).
/// Rendering to `CGImage` guarantees zero CAMetalLayer compositing glitches and exact offscreen snapshot capture.
nonisolated final class MultiModelMetalRenderer {
  private struct LoadedModel {
    let vertices: MTLBuffer
    let vertexCount: Int
    let maps: [MTLTexture]
    let rig: SIMD2<Float>
  }

  private let device: MTLDevice
  private let queue: MTLCommandQueue
  private let pipeline: MTLRenderPipelineState
  private let depthState: MTLDepthStencilState
  private let baseURL: URL
  private var loaded: [MicModel: LoadedModel] = [:]

  init(modelsDirectory: URL? = nil) throws {
    guard
      let gpu = MTLCreateSystemDefaultDevice(),
      let queue = gpu.makeCommandQueue(),
      let base = modelsDirectory
        ?? Bundle.main.resourceURL?.appendingPathComponent("Models", isDirectory: true)
    else { throw CocoaError(.fileReadCorruptFile) }
    self.device = gpu
    self.queue = queue
    self.baseURL = base

    let z = MTLDepthStencilDescriptor()
    z.depthCompareFunction = .less
    z.isDepthWriteEnabled = true
    guard let depth = gpu.makeDepthStencilState(descriptor: z) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.depthState = depth

    let library = try gpu.makeLibrary(source: Self.shaderSource, options: nil)
    let desc = MTLRenderPipelineDescriptor()
    desc.vertexFunction = library.makeFunction(name: "pose")
    desc.fragmentFunction = library.makeFunction(name: "light")
    desc.colorAttachments[0].pixelFormat = .bgra8Unorm
    desc.depthAttachmentPixelFormat = .depth32Float
    desc.rasterSampleCount = 4
    self.pipeline = try gpu.makeRenderPipelineState(descriptor: desc)
  }

  private func assets(for model: MicModel) throws -> LoadedModel {
    if let existing = loaded[model] { return existing }
    let folder = model.assets(in: baseURL)
    let data = try Data(contentsOf: folder.appendingPathComponent("Transmitter.mesh"))
    guard !data.isEmpty, data.count <= 512 * 1024, data.count.isMultiple(of: 24),
      let buffer = data.withUnsafeBytes({ ptr in
        ptr.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: ptr.count) }
      })
    else { throw CocoaError(.fileReadCorruptFile) }
    let loader = MTKTextureLoader(device: device)
    let maps = try PracticePose.textures.map { file in
      try loader.newTexture(
        URL: folder.appendingPathComponent(file + ".png"),
        options: [.SRGB: false, .origin: MTKTextureLoader.Origin.topLeft])
    }
    let item = LoadedModel(
      vertices: buffer, vertexCount: buffer.length / 8, maps: maps, rig: model.lensAndTravel)
    loaded[model] = item
    return item
  }

  func render(model: MicModel, pose: PracticePose, width: Int = 432, height: Int = 344) -> CGImage?
  {
    guard width > 0, height > 0, let item = try? assets(for: model) else { return nil }

    let msaaDesc = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    msaaDesc.textureType = .type2DMultisample
    msaaDesc.sampleCount = 4
    msaaDesc.storageMode = .private
    msaaDesc.usage = .renderTarget

    let resolveDesc = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    resolveDesc.storageMode = .shared
    resolveDesc.usage = [.renderTarget, .shaderRead]

    let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
    depthDesc.textureType = .type2DMultisample
    depthDesc.sampleCount = 4
    depthDesc.storageMode = .private
    depthDesc.usage = .renderTarget

    guard
      let msaaTex = device.makeTexture(descriptor: msaaDesc),
      let resolveTex = device.makeTexture(descriptor: resolveDesc),
      let depthTex = device.makeTexture(descriptor: depthDesc),
      let command = queue.makeCommandBuffer()
    else { return nil }

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = msaaTex
    pass.colorAttachments[0].resolveTexture = resolveTex
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .multisampleResolve
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
    pass.depthAttachment.texture = depthTex
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    pass.depthAttachment.clearDepth = 1.0

    guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
    var lens = pose.camera
    var setup = item.rig
    var light = SIMD2(pose.blend, pose.pulse)
    encoder.setRenderPipelineState(pipeline)
    encoder.setDepthStencilState(depthState)
    encoder.setVertexBuffer(item.vertices, offset: 0, index: 0)
    encoder.setVertexBytes(&lens, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
    encoder.setVertexBytes(&setup, length: MemoryLayout<SIMD2<Float>>.stride, index: 2)
    encoder.setFragmentTexture(item.maps[pose.first], index: 0)
    encoder.setFragmentTexture(item.maps[pose.first + 1], index: 1)
    encoder.setFragmentBytes(&light, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: item.vertexCount)
    encoder.endEncoding()
    command.commit()
    command.waitUntilCompleted()

    let bytesPerRow = width * 4
    var pixels = Data(count: bytesPerRow * height)
    pixels.withUnsafeMutableBytes { ptr in
      if let base = ptr.baseAddress {
        resolveTex.getBytes(
          base, bytesPerRow: bytesPerRow,
          from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
      }
    }
    guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
    let bitmapInfo = CGBitmapInfo(
      rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
        | CGBitmapInfo.byteOrder32Little.rawValue)
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo,
      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
  }

  private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct Point { float4 clip [[position]]; float2 first; float2 second; float cap [[flat]]; };
    float3 project(float3 pos, float u, float side) {
      float yaw = (side*32.20576f*M_PI_F/180.0f) * u;
      float pitch = (15.4f*M_PI_F/180.0f) * u;
      float3 p = pos - float3(0,0.28f,0.57f*u)/24.0f;
      float3 right = float3(cos(yaw),sin(yaw),0);
      float3 eye = float3(sin(yaw)*cos(pitch),-cos(yaw)*cos(pitch),sin(pitch));
      float3 view = float3(dot(p,right),dot(p,cross(eye,right)),dot(p,eye));
      float k = 1.0f - view.z*(18.0f/103.0f);
      float2 xy = (view.xy/k+float2(-side*0.052f,-0.012f)*u)*float2(1,1.25f);
      return float3(xy,0.5f-0.45f*view.z);
    }
    float2 uv(float3 p) { return 0.5f + p.xy*float2(0.5f,-0.5f); }
    vertex Point pose(device const short4 *mesh [[buffer(0)]], constant float4 &lens [[buffer(1)]],
                      constant float2 &rig [[buffer(2)]], uint id [[vertex_id]]) {
      short4 v = mesh[id];
      float3 p = float3(v.xyz)/32767.0f;
      float3 down = p + float3(float(v.w)*(rig.y/24.0f),0,0);
      float3 eye = project(mix(p,down,lens.w),lens.x,rig.x);
      return {float4(eye,1), uv(project(p,lens.y,rig.x)),
              uv(project(lens.y==1.0f ? down : p,lens.z,rig.x)), float(v.w)};
    }
    fragment half4 light(Point in [[stage_in]], texture2d<half> first [[texture(0)]],
                         texture2d<half> second [[texture(1)]], constant float2 &light [[buffer(0)]]) {
      constexpr sampler s(filter::linear, address::clamp_to_edge);
      half4 a = first.sample(s,in.first), b = second.sample(s,in.second);
      half4 c = mix(a,b,half(light.x));
      c.rgb = mix(c.rgb, half3(0.12h,0.53h,1.0h), half(0.45f*in.cap*light.y));
      return half4(c.rgb*c.a,c.a);
    }
    """
}

actor MultiModelFrameCache {
  static let shared = MultiModelFrameCache()
  private var renderer: MultiModelMetalRenderer?
  private var failed = false

  func frame(model: MicModel, pose: PracticePose, width: Int, height: Int) -> CGImage? {
    if renderer == nil && !failed {
      do { renderer = try MultiModelMetalRenderer() } catch { failed = true }
    }
    return renderer?.render(model: model, pose: pose, width: width, height: height)
  }
}

enum ModelPosterCache {
  private static var cache: [MicModel: NSImage] = [:]

  static func restImage(for model: MicModel) -> NSImage? {
    if let cached = cache[model] { return cached }
    guard
      let base = Bundle.main.resourceURL?.appendingPathComponent("Models", isDirectory: true),
      let img = NSImage(contentsOf: model.assets(in: base).appendingPathComponent("Rest.png"))
    else { return nil }
    cache[model] = img
    return img
  }
}

/// Interactive 3D hardware showcase card supporting all 6 DJI microphone models.
struct HardwareModelStage: View {
  @ObservedObject var model: AppModel
  @ObservedObject var feedback: ButtonPreview
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.displayScale) private var displayScale

  @State private var renderedFrame: CGImage?
  @State private var orbitProgress: Double = 1.0
  @State private var pressProgress: Double = 0.0
  @State private var animTask: Task<Void, Never>?

  private var displayed: MicModel { model.displayedModel }
  private var lang: AppLanguage { model.language }
  private var isPressedNow: Bool {
    feedback.livePressed != nil || feedback.pressed != nil
  }

  private var statusPill: (text: String, tone: StatusTone) {
    if model.recording {
      return (lang.text("录制中", "Recording"), .blue)
    }
    if model.conflict || model.issue != nil || !model.permitted && !model.preview {
      return (lang.text("需处理", "Action"), .amber)
    }
    if model.running || model.preview {
      return (lang.text("监听中", "Listening"), .green)
    }
    return (lang.text("已暂停", "Paused"), .muted)
  }

  var body: some View {
    let pose = PracticePose(
      turn: orbitProgress,
      pressure: isPressedNow ? 1.0 : pressProgress,
      reduced: reduced)

    ZStack(alignment: .top) {
      // Main vertical showcase: centered 3D transmitter + model selector pill + 6 pagination dots
      VStack(spacing: 0) {
        Spacer(minLength: 12)

        ZStack {
          Ellipse()
            .fill(
              EllipticalGradient(
                colors: [Color.black.opacity(0.68), Color.black.opacity(0.26), .clear],
                center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5))
            .frame(width: 186, height: 24)
            .offset(y: 66)
            .allowsHitTesting(false)

          Button {
            feedback.play([.dictate], reduced: reduced)
          } label: {
            Group {
              if let cg = renderedFrame {
                Image(decorative: cg, scale: min(2, max(1, displayScale)))
                  .resizable()
                  .interpolation(.high)
                  .aspectRatio(contentMode: .fit)
              } else if let poster = ModelPosterCache.restImage(for: displayed) {
                Image(nsImage: poster)
                  .resizable()
                  .interpolation(.high)
                  .aspectRatio(contentMode: .fit)
              } else {
                TablerIcon(glyph: .microphone, size: 48)
                  .foregroundStyle(Studio.secondary)
              }
            }
            .frame(width: 210, height: 166)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(lang.text("点击试按发射器按键", "Click to test button press"))

          HStack {
            stageArrow(-1)
            Spacer()
            stageArrow(1)
          }
          .frame(maxWidth: 360)
        }
        .frame(height: 168)

        // Symmetrical vertical axis: centered model selector pill + 6 pagination dots below
        VStack(spacing: 8) {
          Menu {
            Button {
              model.selectModel(nil)
            } label: {
              HStack {
                Text(lang.text("自动跟随接收器", "Follow Connected Receiver"))
                if model.previewModel == nil { Image(systemName: "checkmark") }
              }
            }
            Divider()
            ForEach(MicModel.allCases) { item in
              Button {
                model.selectModel(item)
              } label: {
                HStack {
                  Text(verbatim: item.title)
                  if model.displayedModel == item { Image(systemName: "checkmark") }
                }
              }
            }
          } label: {
            Text(verbatim: displayed.title)
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(Studio.white)
          }
          .menuStyle(.borderlessButton)
          .fixedSize()
          .padding(.horizontal, 12)
          .frame(minWidth: 136)
          .frame(height: 28)
          .background(
            Studio.ctrlFill.opacity(0.92),
            in: RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous)
              .strokeBorder(Studio.ctrlBorder, lineWidth: 1))

          HStack(spacing: 8) {
            ForEach(MicModel.allCases) { item in
              Circle()
                .fill(item == displayed ? Studio.accent : Color(white: 0.27))
                .frame(width: 6, height: 6)
                .onTapGesture { model.selectModel(item) }
            }
          }
        }
        .padding(.top, 8)
        .padding(.bottom, 12)
      }

      // Top corner overlay: Listening status on left; only show clickable Reset pill when manually previewing another model
      HStack {
        StatusPill(text: statusPill.text, tone: statusPill.tone)
        Spacer(minLength: 8)
        if !model.isAutoDetectedModel {
          Button {
            model.selectModel(nil)
          } label: {
            CapsuleBadge(
              text: lang.text("预览中 · 恢复当前", "Preview · Reset"),
              tone: .blue)
          }
          .buttonStyle(PressScaleButtonStyle())
          .help(lang.text("返回当前已连接接收器的型号", "Return to connected receiver model"))
        }
      }
      .padding(.horizontal, Studio.cardPadding)
      .padding(.top, 12)
    }
    .frame(maxWidth: .infinity)
    .frame(maxHeight: .infinity)
    .background(
      RadialGradient(
        colors: [
          Color(red: 0.176, green: 0.184, blue: 0.220),
          Color(red: 0.110, green: 0.114, blue: 0.137),
          Color(red: 0.075, green: 0.078, blue: 0.094),
        ],
        center: UnitPoint(x: 0.5, y: 0.44),
        startRadius: 8,
        endRadius: 280
      ),
      in: RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous)
        .strokeBorder(Studio.groupBorder, lineWidth: 1)
    )
    .task(id: RenderKey(model: displayed, pose: pose)) {
      let scale = min(2.0, max(1.0, displayScale))
      let w = Int(210 * scale)
      let h = Int(166 * scale)
      if let cg = await MultiModelFrameCache.shared.frame(
        model: displayed, pose: pose, width: w, height: h)
      {
        if !Task.isCancelled { renderedFrame = cg }
      }
    }
    .onChange(of: displayed) {
      renderedFrame = nil
      triggerOrbitEntrance()
    }
    .onChange(of: isPressedNow) {
      pressProgress = isPressedNow ? 1.0 : 0.0
    }
    .onDisappear {
      animTask?.cancel()
      animTask = nil
    }
  }

  private func stageArrow(_ delta: Int) -> some View {
    Button {
      model.stepModel(delta)
    } label: {
      TablerIcon(glyph: delta < 0 ? .chevronLeft : .chevronRight, size: 17, strokeWidth: 1.9)
        .foregroundStyle(Studio.tertiary)
        .frame(width: 28, height: 34)
        .contentShape(Rectangle())
    }
    .buttonStyle(PressScaleButtonStyle())
    .accessibilityLabel(delta < 0 ? lang.text("上一款机型", "Previous model") : lang.text("下一款机型", "Next model"))
  }

  private func triggerOrbitEntrance() {
    animTask?.cancel()
    guard !reduced else {
      orbitProgress = 1.0
      return
    }
    orbitProgress = 0.0
    animTask = Task {
      let start = ProcessInfo.processInfo.systemUptime
      let duration = 0.56
      while !Task.isCancelled {
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let u = min(1.0, elapsed / duration)
        orbitProgress = u
        if u >= 1.0 { break }
        try? await Task.sleep(for: .milliseconds(16))
      }
    }
  }

  private struct RenderKey: Equatable {
    let model: MicModel
    let pose: PracticePose
  }
}
