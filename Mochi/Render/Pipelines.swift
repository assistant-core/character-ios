import Metal

/// The render pipelines, built from one shader library.
struct Pipelines {
    struct Formats {
        var color: MTLPixelFormat
        var depth: MTLPixelFormat
        var samples: Int
    }

    let lit: any MTLRenderPipelineState
    let backdrop: any MTLRenderPipelineState
    let particle: any MTLRenderPipelineState
    let shadow: any MTLRenderPipelineState
    let halo: any MTLRenderPipelineState

    init?(library: any MTLLibrary, device: any MTLDevice, formats: Formats) {
        func pipeline(_ vertex: String, _ fragment: String, blend: (MTLRenderPipelineColorAttachmentDescriptor) -> Void = { _ in }) -> (any MTLRenderPipelineState)? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.colorAttachments[0].pixelFormat = formats.color
            descriptor.depthAttachmentPixelFormat = formats.depth
            descriptor.rasterSampleCount = formats.samples
            blend(descriptor.colorAttachments[0])
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        let alphaBlend: (MTLRenderPipelineColorAttachmentDescriptor) -> Void = { a in
            a.isBlendingEnabled = true
            a.sourceRGBBlendFactor = .sourceAlpha
            a.destinationRGBBlendFactor = .oneMinusSourceAlpha
            a.sourceAlphaBlendFactor = .one
            a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        let additive: (MTLRenderPipelineColorAttachmentDescriptor) -> Void = { a in
            a.isBlendingEnabled = true
            a.sourceRGBBlendFactor = .one
            a.destinationRGBBlendFactor = .one
            a.sourceAlphaBlendFactor = .zero
            a.destinationAlphaBlendFactor = .one
        }
        guard let lit = pipeline("litVertex", "litFragment"),
              let backdrop = pipeline("backdropVertex", "backdropFragment"),
              let particle = pipeline("particleVertex", "particleFragment", blend: alphaBlend),
              let shadow = pipeline("flatVertex", "flatFragment", blend: alphaBlend),
              let halo = pipeline("flatVertex", "flatFragment", blend: additive) else { return nil }
        self.lit = lit
        self.backdrop = backdrop
        self.particle = particle
        self.shadow = shadow
        self.halo = halo
    }
}

#if DEBUG && targetEnvironment(simulator)
import Foundation
import os

/// Compiles the shaders from the source tree (the Simulator can read it) and
/// rebuilds the pipelines when Shaders.metal or ShaderTypes.h changes.
@MainActor
final class ShaderReloader {
    var onReload: (Pipelines) -> Void = { _ in }
    /// Pipelines from the source as it was at launch; nil if it did not compile.
    private(set) var initial: Pipelines?

    private let device: any MTLDevice
    private let formats: Pipelines.Formats
    private let directory = URL(filePath: #filePath).deletingLastPathComponent()
    private var stamp: Date?
    private var nextCheck = 0.0
    private var compiling = false
    private let log = Logger(subsystem: "com.assistantcore.mochi", category: "shaders")

    init(device: any MTLDevice, formats: Pipelines.Formats) {
        self.device = device
        self.formats = formats
        stamp = modified()
        if let source = source() {
            do {
                let library = try device.makeLibrary(source: source, options: Self.options)
                initial = Pipelines(library: library, device: device, formats: formats)
            } catch {
                log.error("shaders failed to compile: \(error.localizedDescription)")
            }
        }
    }

    func poll(at now: Double) {
        guard now >= nextCheck, !compiling else { return }
        nextCheck = now + 0.5
        let current = modified()
        guard current != stamp, let source = source() else { return }
        stamp = current
        compiling = true
        let device = device
        let formats = formats
        Task.detached { [weak self] in
            let result = Result { try device.makeLibrary(source: source, options: Self.options) }
            await MainActor.run {
                guard let self else { return }
                self.compiling = false
                switch result {
                case let .success(library):
                    guard let pipelines = Pipelines(library: library, device: device, formats: formats) else { return }
                    self.log.notice("shaders reloaded")
                    self.onReload(pipelines)
                case let .failure(error):
                    self.log.error("shaders failed to compile: \(error.localizedDescription)")
                }
            }
        }
    }

    private nonisolated static var options: MTLCompileOptions {
        let options = MTLCompileOptions()
        options.mathMode = .fast
        return options
    }

    /// Shaders.metal with the shared header inlined.
    private func source() -> String? {
        guard let shaders = try? String(contentsOf: directory.appending(path: "Shaders.metal"), encoding: .utf8),
              let header = try? String(contentsOf: directory.appending(path: "ShaderTypes.h"), encoding: .utf8)
        else { return nil }
        return shaders.replacingOccurrences(of: "#include \"ShaderTypes.h\"", with: header)
    }

    private func modified() -> Date? {
        ["Shaders.metal", "ShaderTypes.h"].compactMap {
            try? directory.appending(path: $0).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }.max()
    }
}
#endif
