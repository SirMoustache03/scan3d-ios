import RealityKit
import SceneKit
import SwiftUI

/// Detailed mode: Apple's Object Capture (guided photos + LiDAR), reconstructed
/// on-device into a textured USDZ. The mesh can also be converted to STL/OBJ
/// for CAD, free of charge.
struct DetailedCaptureView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var session: ObjectCaptureSession?
    @State private var imagesDirectory: URL?
    @State private var checkpointDirectory: URL?
    @State private var reconstructing = false
    @State private var progress: Double = 0
    @State private var resultURL: URL?
    @State private var dimensionsText: String?
    @State private var message: String?
    @State private var shareItem: ShareItem?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let session {
                ObjectCaptureView(session: session)
                    .ignoresSafeArea()
            }
            VStack {
                HStack {
                    Button("Fechar") { session?.cancel(); session = nil; dismiss() }
                        .disabled(reconstructing)
                        .buttonStyle(.borderedProminent)
                    Spacer()
                    Text("Modo detalhado")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .shadow(radius: 4)
                }
                .padding()
                Spacer()
                controls
                    .padding()
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                    .padding()
            }
            if reconstructing {
                VStack(spacing: 14) {
                    ProgressView(value: progress)
                    Text("A construir o modelo detalhado… \(Int(progress * 100))%")
                        .font(.headline)
                    Text("Pode demorar alguns minutos. Mantém a app aberta.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                .padding(32)
            }
        }
        .onAppear(perform: startSession)
        .sheet(item: $shareItem) { item in
            ActivityView(items: [item.url])
        }
    }

    @ViewBuilder
    private var controls: some View {
        VStack(spacing: 12) {
            if let message {
                Text(message)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
            }
            if let dimensionsText {
                Text(dimensionsText)
                    .font(.headline.monospacedDigit())
            }
            if let resultURL {
                HStack(spacing: 10) {
                    Button("Partilhar USDZ") { shareItem = ShareItem(url: resultURL) }
                        .buttonStyle(.borderedProminent)
                    Button("Converter para STL") { convert(resultURL, format: .stl) }
                        .buttonStyle(.bordered)
                    Button("OBJ") { convert(resultURL, format: .obj) }
                        .buttonStyle(.bordered)
                }
                Button("Nova captura detalhada") { startSession() }
                    .buttonStyle(.bordered)
            } else if session == nil && !reconstructing {
                Button("Nova captura detalhada") { startSession() }
                    .buttonStyle(.borderedProminent)
            } else if let session {
                switch session.state {
                case .initializing:
                    Text("A preparar a câmara…")
                case .ready:
                    Text("Aponta para a peça, bem iluminada, e toca em Continuar.")
                        .font(.subheadline)
                    Button("Continuar") { _ = session.startDetecting() }
                        .buttonStyle(.borderedProminent)
                case .detecting:
                    Text("Ajusta a caixa à volta da peça e começa a captura.")
                        .font(.subheadline)
                    HStack {
                        Button("Recomeçar deteção") { session.resetDetection() }
                            .buttonStyle(.bordered)
                        Button("Começar captura") { session.startCapturing() }
                            .buttonStyle(.borderedProminent)
                    }
                case .capturing:
                    Text("Anda devagar à volta da peça. A app fotografa automaticamente e mostra as zonas em falta.")
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                    if session.userCompletedScanPass {
                        HStack {
                            Button("Virar a peça") { session.beginNewScanPassAfterFlip() }
                                .buttonStyle(.bordered)
                            Button("Terminar captura") { session.finish() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                case .finishing:
                    Text("A guardar as fotografias…")
                case .completed:
                    Text("Captura completa. Agora a app constrói o modelo com cor no próprio iPhone.")
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                    Button("Construir modelo") { reconstruct() }
                        .buttonStyle(.borderedProminent)
                        .disabled(reconstructing)
                case .failed(let error):
                    Text("A captura falhou: \(error.localizedDescription)")
                        .font(.subheadline)
                    Button("Tentar outra vez") { startSession() }
                        .buttonStyle(.borderedProminent)
                @unknown default:
                    Text("Estado desconhecido da captura.")
                }
            }
        }
    }

    private func startSession() {
        resultURL = nil
        dimensionsText = nil
        message = nil
        progress = 0
        guard ObjectCaptureSession.isSupported, PhotogrammetrySession.isSupported else {
            message = "Este iPhone não suporta Object Capture. É preciso um modelo Pro com LiDAR e iOS 17 ou posterior."
            session = nil
            return
        }
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Scan3D-Detalhado", isDirectory: true)
        let stamp = Int(Date().timeIntervalSince1970)
        let images = base.appendingPathComponent("imagens-\(stamp)", isDirectory: true)
        let checkpoints = base.appendingPathComponent("checkpoints-\(stamp)", isDirectory: true)
        try? FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: checkpoints, withIntermediateDirectories: true)
        imagesDirectory = images
        checkpointDirectory = checkpoints

        var configuration = ObjectCaptureSession.Configuration()
        configuration.checkpointDirectory = checkpoints
        let newSession = ObjectCaptureSession()
        newSession.start(imagesDirectory: images, configuration: configuration)
        session = newSession
    }

    private func reconstruct() {
        guard let imagesDirectory, let checkpointDirectory else { return }
        // Free the capture session (camera + memory) before photogrammetry,
        // as in Apple's sample; otherwise reconstruction can be killed.
        session?.cancel()
        session = nil
        reconstructing = true
        progress = 0
        message = nil
        Task { @MainActor in
            do {
                let modelsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("Scan3D-Modelos", isDirectory: true)
                try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyyMMdd-HHmmss"
                let output = modelsDirectory.appendingPathComponent("Scan3D-detalhado-\(formatter.string(from: Date())).usdz")

                var configuration = PhotogrammetrySession.Configuration()
                configuration.checkpointDirectory = checkpointDirectory
                let photogrammetry = try PhotogrammetrySession(input: imagesDirectory, configuration: configuration)
                try photogrammetry.process(requests: [.modelFile(url: output, detail: .reduced)])

                // The outputs sequence does not finish while the session is
                // alive, so leave the loop explicitly on completion.
                outputLoop: for try await outputEvent in photogrammetry.outputs {
                    switch outputEvent {
                    case .requestProgress(_, let fraction):
                        progress = fraction
                    case .requestError(_, let error):
                        throw error
                    case .processingComplete:
                        progress = 1
                        break outputLoop
                    default:
                        break
                    }
                }
                resultURL = output
                if let entity = try? await Entity.load(contentsOf: output) {
                    let extents = entity.visualBounds(relativeTo: nil).extents
                    dimensionsText = String(
                        format: "%.1f × %.1f × %.1f cm",
                        Double(extents.x * 100), Double(extents.z * 100), Double(extents.y * 100)
                    ).replacingOccurrences(of: ".", with: ",")
                }
                message = "Modelo detalhado pronto, com cor. Podes partilhar o USDZ ou converter para STL/OBJ para CAD/impressão."
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                message = "Não foi possível construir o modelo: \(error.localizedDescription). Tenta com mais luz, mais voltas à peça e uma superfície mate."
            }
            reconstructing = false
        }
    }

    private func convert(_ usdz: URL, format: ExportFormat) {
        do {
            let triangles = try USDZMeshConverter.triangles(from: usdz)
            guard !triangles.isEmpty else {
                message = "Não encontrei malha convertível neste USDZ."
                return
            }
            let directory = usdz.deletingLastPathComponent()
            let name = usdz.deletingPathExtension().lastPathComponent
            let destination = directory.appendingPathComponent("\(name).\(format.rawValue)")
            switch format {
            case .stl: try STLExporter.write(triangles: triangles, to: destination)
            case .obj: try OBJExporter.write(triangles: triangles, to: destination)
            }
            shareItem = ShareItem(url: destination)
        } catch {
            message = "Conversão falhou: \(error.localizedDescription)"
        }
    }
}

/// Extracts the mesh from a USDZ (via SceneKit) as millimetre, Z-up triangles
/// centred in XY with the base at Z=0, ready for Bambu Studio / CAD.
enum USDZMeshConverter {
    static func triangles(from url: URL) throws -> [STLExporter.Triangle] {
        let scene = try SCNScene(url: url, options: nil)
        var result: [STLExporter.Triangle] = []
        scene.rootNode.enumerateChildNodes { node, _ in
            guard let geometry = node.geometry,
                  let source = geometry.sources(for: .vertex).first else { return }
            let positions = readPositions(source)
            let transform = node.worldTransform
            let world = positions.map { transformPoint($0, by: transform) }
            for element in geometry.elements where element.primitiveType == .triangles {
                let indices = readIndices(element)
                var i = 0
                while i + 2 < indices.count {
                    guard indices[i] < world.count, indices[i + 1] < world.count, indices[i + 2] < world.count else { i += 3; continue }
                    let a = world[indices[i]], b = world[indices[i + 1]], c = world[indices[i + 2]]
                    // SceneKit/RealityKit: Y up, metres. Export: Z up, millimetres.
                    result.append((
                        SIMD3<Float>(a.x * 1000, -a.z * 1000, a.y * 1000),
                        SIMD3<Float>(b.x * 1000, -b.z * 1000, b.y * 1000),
                        SIMD3<Float>(c.x * 1000, -c.z * 1000, c.y * 1000)
                    ))
                    i += 3
                }
            }
        }
        guard !result.isEmpty else { return [] }
        var minPoint = result[0].0
        var maxPoint = result[0].0
        for triangle in result {
            for vertex in [triangle.0, triangle.1, triangle.2] {
                minPoint = simd_min(minPoint, vertex)
                maxPoint = simd_max(maxPoint, vertex)
            }
        }
        let offset = SIMD3<Float>(-(minPoint.x + maxPoint.x) / 2, -(minPoint.y + maxPoint.y) / 2, -minPoint.z)
        return result.map { ($0.0 + offset, $0.1 + offset, $0.2 + offset) }
    }

    private static func readPositions(_ source: SCNGeometrySource) -> [SIMD3<Float>] {
        var positions: [SIMD3<Float>] = []
        positions.reserveCapacity(source.vectorCount)
        source.data.withUnsafeBytes { raw in
            for index in 0..<source.vectorCount {
                let base = source.dataOffset + index * source.dataStride
                var components: [Float] = [0, 0, 0]
                for component in 0..<min(3, source.componentsPerVector) {
                    let offset = base + component * source.bytesPerComponent
                    if source.bytesPerComponent == 4 {
                        components[component] = raw.loadUnaligned(fromByteOffset: offset, as: Float.self)
                    } else if source.bytesPerComponent == 8 {
                        components[component] = Float(raw.loadUnaligned(fromByteOffset: offset, as: Double.self))
                    }
                }
                positions.append(SIMD3<Float>(components[0], components[1], components[2]))
            }
        }
        return positions
    }

    private static func readIndices(_ element: SCNGeometryElement) -> [Int] {
        var indices: [Int] = []
        indices.reserveCapacity(element.primitiveCount * 3)
        element.data.withUnsafeBytes { raw in
            let count = element.primitiveCount * 3
            for index in 0..<count {
                let offset = index * element.bytesPerIndex
                switch element.bytesPerIndex {
                case 1: indices.append(Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt8.self)))
                case 2: indices.append(Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
                default: indices.append(Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                }
            }
        }
        return indices
    }

    private static func transformPoint(_ point: SIMD3<Float>, by transform: SCNMatrix4) -> SIMD3<Float> {
        SIMD3<Float>(
            point.x * transform.m11 + point.y * transform.m21 + point.z * transform.m31 + transform.m41,
            point.x * transform.m12 + point.y * transform.m22 + point.z * transform.m32 + transform.m42,
            point.x * transform.m13 + point.y * transform.m23 + point.z * transform.m33 + transform.m43
        )
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
