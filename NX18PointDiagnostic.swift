import Dispatch
import CryptoKit
import Foundation
import Metal
import SwiftUI

struct NX18PointDiagnosticCard: View {
    @EnvironmentObject private var chain: ChainRunner
    @State private var running = false
    @State private var report: String?

    var body: some View {
        Theme.card(
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    running = true
                    report = nil
                    let documents = Engine.documents
                    Task.detached {
                        let result = NX18PointDiagnostic.run(in: documents)
                        await MainActor.run {
                            report = result
                            running = false
                        }
                    }
                } label: {
                    HStack {
                        if running { ProgressView() }
                        Text(verbatim: "Build and Test Stock NX18 Pack")
                    }
                }
                .disabled(running || chain.running)
                if let report {
                    LogPane(title: Text(verbatim: "NX18 Point Diagnostic"), source: .text(report), maxLines: 40)
                }
            }
        )
    }
}

enum NX18PointDiagnostic {
    private static let vertexKey = "acb631ada375d9d3"
    private static let fragmentKey = "34599b523de8a9e0"
    private static let ampereKey = "e49b3c4092e797ed"
    private static let magenta: [UInt8] = [255, 0, 255, 255]
    private static let black: [UInt8] = [0, 0, 0, 255]

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func run(in documents: URL) -> String {
        let files = FileManager.default
        let parent = documents.appendingPathComponent("NX18 Point Diagnostic", isDirectory: true)
        let id = UUID().uuidString
        let staging = parent.appendingPathComponent("." + id, isDirectory: true)
        let completed = parent.appendingPathComponent(id, isDirectory: true)
        let failed = parent.appendingPathComponent(id + "-failed.txt")
        let checkpoint = parent.appendingPathComponent(id + "-in-progress.txt")
        let clock = ContinuousClock()
        let start = clock.now
        var report = [
            "NX18 stock pack test on iPad",
            ProcessInfo.processInfo.operatingSystemVersionString,
            "NX18 672d855e36cf182402a01ad20d00730eec1712a0. Chain d3bd483e954f.",
        ]

        do {
            try files.createDirectory(at: staging, withIntermediateDirectories: true)
            defer {
                try? files.removeItem(at: staging)
                try? files.removeItem(at: checkpoint)
            }
            let maxwellReady = runMaxwell(at: staging, report: &report)
            try saveCheckpoint(report, next: "Metal and Ampere checks", to: checkpoint)
            runMetalAndAmpere(at: staging, maxwellReady: maxwellReady, report: &report)
            if maxwellReady {
                try saveCheckpoint(report, next: "NX18 stock runtime checks", to: checkpoint)
                runPackAndStock(at: staging, report: &report)
            } else {
                report.append("BLOCKED stock loader and NVN replay. Maxwell AIR export failed.")
            }
            report += [
                "BLOCKED official Metal equivalence. This report includes the pinned SPIR-V and translator metadata reference. Final NX18 Metal needs the accepted Apple compiler and an official build of these same inputs.",
                "BLOCKED stock compiler-cache reuse and invalidation. The stock cache uses compiler identity and recompiles samples before accepting a pack.",
                "BLOCKED broader ABI and side libraries. Texture and buffer bindings, pulling, fragment variants, compute and Switch 2 task/mesh need suitable fixtures and reference outputs.",
                "BLOCKED stock NX18 pipeline archive compatibility. The local Metal archive check exercises the Metal API with this fixture.",
                "BLOCKED Hogwarts Legacy Switch 2. Requires a verified Switch 2 game build and profile.",
                "Total test time \(start.duration(to: clock.now)).",
            ]
            try report.joined(separator: "\n").write(to: staging.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
            try files.moveItem(at: staging, to: completed)
            return report.joined(separator: "\n") + "\nFiles › On My iPad › iBuilderNX Pack Test › NX18 Point Diagnostic › \(id)"
        } catch {
            report.append("Failed: \(error.localizedDescription)")
            let result = report.joined(separator: "\n")
            do {
                try result.write(to: failed, atomically: true, encoding: .utf8)
                return result + "\nFiles › On My iPad › iBuilderNX Pack Test › NX18 Point Diagnostic › \(failed.lastPathComponent)"
            } catch {
                return result + "\nCould not save report: \(error.localizedDescription)"
            }
        }
    }

    private static func saveCheckpoint(_ report: [String], next: String, to path: URL) throws {
        let text = (report + ["In progress. Next is \(next)."]).joined(separator: "\n")
        try text.write(to: path, atomically: true, encoding: .utf8)
    }

    private static func runMaxwell(at dir: URL, report: inout [String]) -> Bool {
        let clock = ContinuousClock()
        do {
            let extractStart = clock.now
            try phase(0, at: dir)
            report.append("PASS Maxwell extraction and key derivation. Changed input changes the key. Truncated container refused. \(extractStart.duration(to: clock.now)).")
            let translateStart = clock.now
            try translate(at: dir)
            report.append("PASS Maxwell translation. Bridge \(ShaderBridge.shared.version ?? "unknown"). \(translateStart.duration(to: clock.now)).")
            do {
                try comparePinnedTranslator(at: dir, report: &report)
            } catch {
                report.append("FAIL pinned translator comparison. \(error.localizedDescription)")
            }
            let airStart = clock.now
            try phase(1, at: dir)
            report.append("PASS on-device Maxwell iOS AIR emission. \(airStart.duration(to: clock.now)).")
            if let provenance = try? String(contentsOf: dir.appendingPathComponent("provenance.txt"), encoding: .utf8) {
                report.append(provenance.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            do {
                let before = try shaderDigests(at: dir)
                let repeatStart = clock.now
                try phase(1, at: dir)
                let after = try shaderDigests(at: dir)
                report.append("\(before == after ? "PASS" : "FAIL") repeat AIR emission byte comparison. \(repeatStart.duration(to: clock.now)).")
                for (key, digest) in zip([vertexKey, fragmentKey], after) {
                    report.append("Final Metal library \(key) SHA-256 \(digest).")
                }
            } catch {
                report.append("FAIL repeat AIR emission. \(error.localizedDescription)")
                return false
            }
            return true
        } catch {
            report.append("FAIL Maxwell pipeline. \(error.localizedDescription)")
            return false
        }
    }

    private static func runMetalAndAmpere(at dir: URL, maxwellReady: Bool, report: inout [String]) {
        let device = MTLCreateSystemDefaultDevice()
        var vertex: MTLLibrary?
        if let device {
            report.append("Metal device \(device.name). GPU allocation before draw \(device.currentAllocatedSize) bytes.")
            if maxwellReady {
                do {
                    let vs = try load(vertexKey, in: dir, on: device)
                    vertex = vs
                    let fs = try load(fragmentKey, in: dir, on: device)
                    try checkFunctions(vs, names: ["main0", "main0_z"], report: &report)
                    try checkFunctions(fs, names: ["main0"], report: &report)
                    for (name, expected) in [("main0", magenta), ("main0_z", black)] {
                        let archive = dir.appendingPathComponent("point-\(name).metalarc")
                        try recordDraw(
                            name, vertex: vs, fragment: fs, device: device,
                            expected: expected, archive: archive, report: &report
                        )
                    }
                } catch {
                    report.append("FAIL standalone Metal. \(error.localizedDescription)")
                }
            }
        } else {
            report.append("BLOCKED standalone Metal tests. Metal device unavailable.")
        }
        let clock = ContinuousClock()
        let start = clock.now
        do {
            try phase(2, at: dir)
            report.append("PASS Switch 2 NVN2 Ampere fragment extraction and normalized key \(ampereKey).")
            let ampere = dir.appendingPathComponent("ampere", isDirectory: true)
            try translate(at: ampere)
            report.append("PASS Ampere fragment translation.")
            try phase(3, at: dir)
            report.append("PASS Ampere fragment iOS AIR emission. \(start.duration(to: clock.now)).")
            if let device, let vertex {
                let shader = try load(ampereKey, in: ampere, on: device)
                try checkFunctions(shader, names: ["main0"], report: &report)
                report.append("Ampere fragment readback uses the Maxwell fixture vertex shader.")
                try recordDraw("main0", vertex: vertex, fragment: shader, device: device, expected: magenta, report: &report)
            } else {
                report.append("BLOCKED Ampere readback. A Metal device and the point vertex library are required.")
            }
        } catch {
            report.append("FAIL Ampere fragment check. \(error.localizedDescription)")
        }
        if let device { report.append("GPU allocation after draw \(device.currentAllocatedSize) bytes.") }
    }

    private static func runPackAndStock(at dir: URL, report: inout [String]) {
        let image = dir.appendingPathComponent("b-d3bd483e954f.img")
        var verified = false
        defer {
            if !verified { try? FileManager.default.removeItem(at: image) }
        }
        do {
            guard let xlate = ShaderBridge.shared.toolPointer else {
                throw Failure("Shader bridge unavailable for stock pack generation")
            }
            let clock = ContinuousClock()
            let start = clock.now
            let build = dir.path.withCString { ibuilder_nx18_build_stock_pack($0, xlate, gameapp_spirv_cross) }
            try requireSuccess(build, operation: "Build stock NX18 pack")
            let bytes = try Data(contentsOf: image)
            report.append("PASS freshly emitted NX18 runtime pack. \(bytes.count) bytes. \(start.duration(to: clock.now)).")
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            report.append("Runtime pack SHA-256 \(digest).")
            let framework = Bundle.main.bundleURL
                .appendingPathComponent("Frameworks/NX18PointRuntime.framework/NX18PointRuntime")
            guard let handle = dlopen(framework.path, RTLD_NOW | RTLD_LOCAL) else {
                throw Failure(dlerror().map { String(cString: $0) } ?? "NX18 runtime framework unavailable")
            }
            guard let symbol = dlsym(handle, "nx18_run_point_runtime") else {
                throw Failure("NX18 runtime framework entry point unavailable")
            }
            typealias Probe = @convention(c) (UnsafePointer<CChar>?) -> Int32
            let fn = unsafeBitCast(symbol, to: Probe.self)
            let rc = dir.path.withCString { fn($0) }
            if rc == 1 {
                report.append("BLOCKED repeated stock runtime test in the same process. Reopen the app to reset NX18's shader maps.")
                return
            }
            guard rc == 0 || rc == 2 else { throw Failure("Could not save the stock NX18 result (\(rc))") }
            let results = try String(contentsOf: dir.appendingPathComponent("NX18-loader-report.txt"), encoding: .utf8)
            report.append(results)
            verified = rc == 0
        } catch {
            report.append("FAIL stock pack or runtime check. \(error.localizedDescription)")
        }
    }

    private static func translate(at dir: URL) throws {
        let bridge = ShaderBridge.shared
        let result = bridge.translate(arguments: ["dmsh_xlate", dir.appendingPathComponent("jobs.json").path, dir.path])
        guard result.rc == 0 else {
            throw Failure("Bridge translation returned \(result.rc). \(result.stderr) \(result.stdout)")
        }
    }

    private static func comparePinnedTranslator(at dir: URL, report: inout [String]) throws {
        for key in [vertexKey, fragmentKey] {
            let base = Bundle.main.bundleURL.appendingPathComponent("NX18Reference/\(key)")
            let product = dir.appendingPathComponent(key)
            let ref = try Data(contentsOf: base.appendingPathExtension("spv"))
            let actual = try Data(contentsOf: product.appendingPathExtension("spv"))
            let spvOK = ref == actual
            let refJSON = try Data(contentsOf: base.appendingPathExtension("res.json"))
            let actualJSON = try Data(contentsOf: product.appendingPathExtension("res.json"))
            let refFields = try JSONSerialization.jsonObject(with: refJSON) as? NSDictionary
            let actualFields = try JSONSerialization.jsonObject(with: actualJSON) as? NSDictionary
            let fieldsOK = refFields != nil && refFields == actualFields
            report.append("\(spvOK ? "PASS" : "FAIL") \(key) SPIR-V bytes against pinned NX18.")
            report.append("\(fieldsOK ? "PASS" : "FAIL") \(key) translator metadata against pinned NX18.")
        }
    }

    private static func shaderDigests(at dir: URL) throws -> [String] {
        try [vertexKey, fragmentKey].map { key in
            let data = try Data(contentsOf: dir.appendingPathComponent(key + ".metallib"))
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }

    private static func checkFunctions(_ library: MTLLibrary, names: [String], report: inout [String]) throws {
        for name in names {
            guard let fn = library.makeFunction(name: name) else { throw Failure("Missing Metal entry point \(name)") }
            let constants = fn.functionConstantsDictionary.keys.sorted()
            report.append("PASS Metal entry point \(name). Function constants \(constants).")
        }
    }

    private static func phase(_ number: Int32, at directory: URL) throws {
        let rc = directory.path.withCString { ibuilder_nx18_point_diagnostic($0, number) }
        try requireSuccess(rc, operation: "Diagnostic phase \(number)")
    }

    private static func requireSuccess(_ rc: Int32, operation: String) throws {
        guard rc == 0 else {
            var message = [CChar](repeating: 0, count: 1024)
            let details = message.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return "" }
                _ = ibuilder_last_error(base, Int32(buffer.count))
                return String(cString: base)
            }
            throw Failure(details.isEmpty ? "\(operation) failed (\(rc))" : details)
        }
    }

    private static func load(_ key: String, in directory: URL, on device: MTLDevice) throws -> MTLLibrary {
        let bytes = try Data(contentsOf: directory.appendingPathComponent(key + ".metallib"))
        return try device.makeLibrary(data: bytes.withUnsafeBytes { DispatchData(bytes: $0) })
    }

    private static func recordDraw(
        _ entry: String, vertex: MTLLibrary, fragment: MTLLibrary, device: MTLDevice,
        expected: [UInt8], archive: URL? = nil, report: inout [String]
    ) throws {
        guard let vs = vertex.makeFunction(name: entry), let fs = fragment.makeFunction(name: "main0") else {
            throw Failure("Missing Metal entry point for \(entry)")
        }
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = vs
        pipeline.fragmentFunction = fs
        pipeline.colorAttachments[0].pixelFormat = .rgba8Unorm
        pipeline.inputPrimitiveTopology = .point
        let clock = ContinuousClock()
        let psoStart = clock.now
        var reflection: MTLAutoreleasedRenderPipelineReflection?
        let state = try device.makeRenderPipelineState(descriptor: pipeline, options: .bindingInfo, reflection: &reflection)
        report.append("\(entry) pipeline creation \(psoStart.duration(to: clock.now)).")
        if let reflection {
            let vsBindings = reflection.vertexBindings.filter(\.isUsed).map(\.name)
            let fsBindings = reflection.fragmentBindings.filter(\.isUsed).map(\.name)
            let empty = vsBindings.isEmpty && fsBindings.isEmpty
            report.append("\(empty ? "PASS" : "FAIL") \(entry) expected no active resource bindings. Vertex \(vsBindings). Fragment \(fsBindings).")
        } else {
            report.append("BLOCKED \(entry) binding check. The driver did not return pipeline reflection.")
        }
        guard let queue = device.makeCommandQueue() else { throw Failure("Could not create the Metal command queue") }
        for run in ["first draw", "repeat draw"] {
            let start = clock.now
            let pixel = try draw(pipeline: state, device: device, queue: queue)
            let ok = pixel == expected
            report.append("\(ok ? "PASS" : "FAIL") \(entry) \(run) RGBA \(pixel), expected \(expected). \(start.duration(to: clock.now)).")
        }
        if let archive {
            do {
                try recordArchive(pipeline, entry: entry, device: device, queue: queue, expected: expected, at: archive, report: &report)
            } catch {
                report.append("FAIL \(entry) Metal pipeline archive. \(error.localizedDescription)")
            }
        }
    }

    private static func recordArchive(
        _ pipeline: MTLRenderPipelineDescriptor, entry: String, device: MTLDevice,
        queue: MTLCommandQueue, expected: [UInt8], at file: URL, report: inout [String]
    ) throws {
        let clock = ContinuousClock()
        let start = clock.now
        let archive = try device.makeBinaryArchive(descriptor: MTLBinaryArchiveDescriptor())
        try archive.addRenderPipelineFunctions(descriptor: pipeline)
        try archive.serialize(to: file)
        let data = try Data(contentsOf: file)
        report.append("\(entry) serialized a \(data.count)-byte Metal pipeline archive in \(start.duration(to: clock.now)).")

        let loadStart = clock.now
        let descriptor = MTLBinaryArchiveDescriptor()
        descriptor.url = file
        let reopened = try device.makeBinaryArchive(descriptor: descriptor)
        pipeline.binaryArchives = [reopened]
        defer { pipeline.binaryArchives = [] }
        let cached = try device.makeRenderPipelineState(descriptor: pipeline, options: .failOnBinaryArchiveMiss, reflection: nil)
        let ready = clock.now
        let pixel = try draw(pipeline: cached, device: device, queue: queue)
        let ok = pixel == expected
        report.append("\(ok ? "PASS" : "FAIL") \(entry) archive hit without compilation fallback. Readback \(pixel), expected \(expected). Load \(loadStart.duration(to: ready)). Draw \(ready.duration(to: clock.now)).")

        let truncated = file.appendingPathExtension("truncated")
        try data.prefix(16).write(to: truncated, options: .atomic)
        defer { try? FileManager.default.removeItem(at: truncated) }
        descriptor.url = truncated
        let refused = (try? device.makeBinaryArchive(descriptor: descriptor)) == nil
        report.append("\(refused ? "PASS" : "FAIL") \(entry) truncated Metal pipeline archive check.")
    }

    private static func draw(
        pipeline: MTLRenderPipelineState, device: MTLDevice, queue: MTLCommandQueue
    ) throws -> [UInt8] {
        let color = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 16, height: 16, mipmapped: false)
        color.storageMode = .private
        color.usage = .renderTarget
        guard let texture = device.makeTexture(descriptor: color),
              let readback = device.makeBuffer(length: 256, options: .storageModeShared),
              let command = queue.makeCommandBuffer() else {
            throw Failure("Could not allocate the Metal readback resources")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw Failure("Could not create the render encoder")
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthClipMode(.clip)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 1)
        encoder.endEncoding()
        guard let blit = command.makeBlitCommandEncoder() else {
            throw Failure("Could not create the blit encoder")
        }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 8, y: 8, z: 0),
                  sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: readback, destinationOffset: 0,
                  destinationBytesPerRow: 256, destinationBytesPerImage: 256)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw Failure(command.error?.localizedDescription ?? "Metal command did not complete")
        }
        return Array(UnsafeRawBufferPointer(start: readback.contents(), count: 4))
    }
}
