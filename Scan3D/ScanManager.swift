import ARKit
import Combine
import RealityKit
import UIKit
import simd

enum ExportFormat: String {
    case stl
    case obj

    var fileExtension: String { rawValue }
    var label: String { rawValue.uppercased() }
}

enum PassState {
    case first
    case awaitingFlip
    case second
    case merged
}

enum ReferenceAxis: String, CaseIterable, Identifiable {
    case length = "Comprimento"
    case width = "Largura"
    case height = "Altura"
    var id: String { rawValue }
}

enum FlipDirection: String, CaseIterable, Identifiable {
    case forward = "Para a frente"
    case sideways = "Para o lado"
    var id: String { rawValue }
}

struct PreviewTriangle: Identifiable {
    let id = UUID()
    let a: SIMD3<Float>
    let b: SIMD3<Float>
    let c: SIMD3<Float>
}

@MainActor
final class ScanManager: NSObject, ObservableObject {
    @Published var status = "A iniciar a câmara e o LiDAR…"
    @Published var guidance = "Aponta a mira para o meio da peça e toca em Marcar centro."
    @Published var anchorCount = 0
    @Published var triangleCount = 0
    @Published var center: SIMD3<Float>?
    @Published var exportedURL: URL?
    @Published var errorMessage: String?

    // Guided-scan state. Sectors 0...7 are positions around the part,
    // sector 8 is the view from above.
    @Published var visitedSectors: Set<Int> = []
    @Published var currentSector: Int?
    @Published var coveragePercent = 0
    @Published var distanceCentimetres: Int?
    @Published var trackingQuality = "A iniciar"
    @Published var isPaused = false

    @Published var showMesh = true {
        didSet { refreshMeshVisibility() }
    }

    /// Only mesh near the marked centre stays visible, so walls, floor and
    /// the rest of the room do not cover the part being scanned.
    private func refreshMeshVisibility() {
        for (identifier, entity) in entities {
            guard showMesh else {
                entity.isEnabled = false
                continue
            }
            guard let center, let anchor = anchors[identifier] else {
                entity.isEnabled = true
                continue
            }
            let column = anchor.transform.columns.3
            let anchorPosition = SIMD3<Float>(column.x, column.y, column.z)
            entity.isEnabled = simd_distance(anchorPosition, center) <= currentRadius + 0.20
        }
    }
    @Published var removeTable = true
    @Published var dimensionsText: String?
    @Published var dimensionsMM: SIMD3<Float>?
    @Published var scaleFactor: Double = 1
    private var lastModelTriangles: [STLExporter.Triangle] = []
    private var useStoredModelForExport = false
    @Published var exportedTriangleCount = 0
    @Published var previewTriangles: [PreviewTriangle] = []
    @Published var savedFiles: [URL] = []
    @Published var photoCount = 0
    @Published var measurePoints: [SIMD3<Float>] = []
    @Published var measureDistanceText: String?
    private var measureEntities: [Entity] = []

    // Two-pass state: pass 1 captures top and sides, pass 2 the underside
    // after flipping the part over. The two meshes are then aligned on the
    // marked centres, mirrored back and merged.
    @Published var passState: PassState = .first
    @Published var flipDirection: FlipDirection = .forward
    @Published var fillHoles = true
    @Published var filledHoleCount = 0
    @Published var pass1TriangleCount = 0
    @Published var pass2TriangleCount = 0
    private var pass1Triangles: [STLExporter.Triangle] = []
    private var pass2Triangles: [STLExporter.Triangle] = []
    private var mergedTriangles: [STLExporter.Triangle] = []

    private weak var arView: ARView?
    private var anchors: [UUID: ARMeshAnchor] = [:]
    private var entities: [UUID: ModelEntity] = [:]
    private let root = AnchorEntity(world: SIMD3<Float>.zero)
    private var centerMarker: ModelEntity?
    private var radiusRing = Entity()
    private var currentRadius: Float = 0.20
    private var lastPublishedDistance: Int?

    private let meshMaterial = SimpleMaterial(
        color: UIColor.systemTeal.withAlphaComponent(0.30),
        roughness: 0.6,
        isMetallic: false
    )

    func attach(to arView: ARView) {
        guard self.arView == nil else { return }
        self.arView = arView
        arView.session.delegate = self
        arView.scene.addAnchor(root)
        root.addChild(radiusRing)
        refreshSavedFiles()
        refreshPhotoCount()
        startSession(reset: true)
    }

    func reset() {
        for entity in entities.values {
            entity.removeFromParent()
        }
        entities.removeAll()
        anchors.removeAll()
        center = nil
        exportedURL = nil
        dimensionsText = nil
        dimensionsMM = nil
        scaleFactor = 1
        lastModelTriangles = []
        useStoredModelForExport = false
        exportedTriangleCount = 0
        previewTriangles = []
        visitedSectors = []
        currentSector = nil
        coveragePercent = 0
        distanceCentimetres = nil
        lastPublishedDistance = nil
        isPaused = false
        passState = .first
        pass1Triangles = []
        pass2Triangles = []
        mergedTriangles = []
        pass1TriangleCount = 0
        pass2TriangleCount = 0
        filledHoleCount = 0
        centerMarker?.removeFromParent()
        centerMarker = nil
        clearRadiusRing()
        guidance = "Aponta a mira para o meio da peça e toca em Marcar centro."
        updateStats()
        startSession(reset: true)
    }

    func markCenter() {
        guard let arView else { return }
        let point = CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
        let results = arView.raycast(from: point, allowing: .estimatedPlane, alignment: .any)

        guard let result = results.first else {
            errorMessage = "Não consegui detetar a peça no centro do ecrã. Aproxima-te um pouco, melhora a luz e tenta outra vez."
            return
        }

        let column = result.worldTransform.columns.3
        let newCenter = SIMD3<Float>(column.x, column.y, column.z)
        center = newCenter
        visitedSectors = []
        coveragePercent = 0
        status = "Centro marcado. Segue as indicações e roda devagar à volta da peça."
        guidance = "Mantém a peça na mira e começa a rodar devagar para um dos lados."

        centerMarker?.removeFromParent()
        let marker = ModelEntity(
            mesh: .generateSphere(radius: 0.008),
            materials: [SimpleMaterial(color: .systemRed, isMetallic: false)]
        )
        marker.position = newCenter
        root.addChild(marker)
        centerMarker = marker
        updateRadiusRing(radius: currentRadius)
        refreshMeshVisibility()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// Point-to-point measurement: aim the crosshair at each point and tap
    /// "Medir ponto". The distance uses the live LiDAR mesh raycast.
    func addMeasurePoint() {
        guard let arView else { return }
        let point = CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
        let results = arView.raycast(from: point, allowing: .estimatedPlane, alignment: .any)
        guard let result = results.first else {
            errorMessage = "Não consegui detetar a superfície na mira. Aproxima-te e tenta outra vez."
            return
        }
        let column = result.worldTransform.columns.3
        let newPoint = SIMD3<Float>(column.x, column.y, column.z)
        if measurePoints.count >= 2 { clearMeasure() }
        measurePoints.append(newPoint)
        let marker = ModelEntity(
            mesh: .generateSphere(radius: 0.006),
            materials: [SimpleMaterial(color: .systemYellow, isMetallic: false)]
        )
        marker.position = newPoint
        root.addChild(marker)
        measureEntities.append(marker)
        if measurePoints.count == 2 {
            let distance = simd_distance(measurePoints[0], measurePoints[1])
            let millimetres = distance * 1000
            measureDistanceText = String(format: "%.1f mm", Double(millimetres)).replacingOccurrences(of: ".", with: ",")
            status = "Distância entre os dois pontos: \(measureDistanceText ?? ""). Toca outra vez em Medir ponto para nova medição."
            let midpoint = (measurePoints[0] + measurePoints[1]) / 2
            let line = ModelEntity(
                mesh: .generateBox(size: SIMD3<Float>(0.002, 0.002, distance)),
                materials: [SimpleMaterial(color: .systemYellow, isMetallic: false)]
            )
            line.position = midpoint
            line.look(at: measurePoints[1], from: midpoint, relativeTo: nil)
            root.addChild(line)
            measureEntities.append(line)
        } else {
            measureDistanceText = nil
            status = "Ponto 1 marcado. Aponta a mira ao segundo ponto e toca em Medir ponto."
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func clearMeasure() {
        measureEntities.forEach { $0.removeFromParent() }
        measureEntities = []
        measurePoints = []
        measureDistanceText = nil
    }

    func resumeIfPaused() {
        if isPaused { togglePause() }
    }

    func clearCenter() {
        center = nil
        centerMarker?.removeFromParent()
        centerMarker = nil
        clearRadiusRing()
        visitedSectors = []
        currentSector = nil
        coveragePercent = 0
        distanceCentimetres = nil
        guidance = "Aponta a mira para o meio da peça e toca em Marcar centro."
        status = "Centro apagado. A malha capturada foi mantida."
    }

    func setRadius(_ radius: Float) {
        currentRadius = radius
        updateRadiusRing(radius: radius)
        refreshMeshVisibility()
    }

    func togglePause() {
        guard let arView else { return }
        if isPaused {
            startSession(reset: false)
            isPaused = false
            status = "Digitalização retomada."
        } else {
            arView.session.pause()
            isPaused = true
            status = "Digitalização em pausa. A malha capturada foi mantida."
        }
    }

    func capturePhoto() {
        guard let arView else { return }
        arView.snapshot(saveToHDR: false) { [weak self] image in
            guard let self, let image, let data = image.jpegData(compressionQuality: 0.9) else { return }
            Task { @MainActor in
                do {
                    let folder = try self.photosFolder()
                    let formatter = DateFormatter()
                    formatter.dateFormat = "yyyyMMdd-HHmmss"
                    let url = folder.appendingPathComponent("foto-\(formatter.string(from: Date())).jpg")
                    try data.write(to: url, options: .atomic)
                    self.refreshPhotoCount()
                    self.status = "Fotografia guardada. Tens \(self.photoCount) foto(s) de referência nesta app."
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } catch {
                    self.errorMessage = "Não consegui guardar a fotografia: \(error.localizedDescription)"
                }
            }
        }
    }

    func export(radius: Float, format: ExportFormat) {
        if passState == .merged, !mergedTriangles.isEmpty {
            writeTriangles(mergedTriangles, format: format, completeModel: true)
            return
        }
        if useStoredModelForExport, !lastModelTriangles.isEmpty {
            writeTriangles(lastModelTriangles, format: format, completeModel: false)
            return
        }
        guard let triangles = extractCurrentTriangles(radius: radius) else { return }
        lastModelTriangles = triangles
        updateDimensionsAndPreview(from: triangles)
        writeTriangles(triangles, format: format, completeModel: false)
    }

    /// Extracts the current LiDAR mesh inside the radius, removes the table
    /// if enabled, and returns it in millimetres, centred on the marked
    /// centre with its base at Z = 0.
    private func extractCurrentTriangles(radius: Float) -> [STLExporter.Triangle]? {
        guard !anchors.isEmpty else {
            errorMessage = "Ainda não há malha para exportar. Move o telemóvel à volta da peça primeiro."
            return nil
        }

        var rawTriangles: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []
        rawTriangles.reserveCapacity(triangleCount)

        for anchor in anchors.values {
            let vertices = extractVertices(from: anchor).map { local in
                worldPoint(local, transform: anchor.transform)
            }
            let indices = extractIndices(from: anchor)
            let classifications = extractClassifications(from: anchor)
            guard indices.count % 3 == 0 else { continue }

            for offset in stride(from: 0, to: indices.count, by: 3) {
                if removeTable {
                    let face = offset / 3
                    if classifications.indices.contains(face),
                       isRoomSurface(classifications[face]) {
                        continue
                    }
                }
                let i0 = Int(indices[offset])
                let i1 = Int(indices[offset + 1])
                let i2 = Int(indices[offset + 2])
                guard vertices.indices.contains(i0),
                      vertices.indices.contains(i1),
                      vertices.indices.contains(i2) else { continue }

                let a = vertices[i0]
                let b = vertices[i1]
                let c = vertices[i2]

                if let center {
                    let centroid = (a + b + c) / 3
                    if simd_distance(centroid, center) > radius {
                        continue
                    }
                }
                rawTriangles.append((a, b, c))
            }
        }

        guard !rawTriangles.isEmpty else {
            errorMessage = "Nenhum triângulo ficou dentro do raio escolhido. Marca o centro da peça ou aumenta o raio."
            return nil
        }

        if removeTable {
            rawTriangles = removingTable(from: rawTriangles)
        }

        guard !rawTriangles.isEmpty else {
            errorMessage = "Depois de remover a mesa não sobrou malha. Desliga Remover mesa ou aumenta o raio."
            return nil
        }

        let triangles = rawTriangles.map { (convert($0.0), convert($0.1), convert($0.2)) }

        // Recentre on the marked centre (or the bounding-box centre) and drop
        // the lowest point to Z = 0, so the part lands on the build plate in
        // the slicer instead of wherever the AR session happened to start.
        var minPoint = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maxPoint = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for triangle in triangles {
            for vertex in [triangle.0, triangle.1, triangle.2] {
                minPoint = simd_min(minPoint, vertex)
                maxPoint = simd_max(maxPoint, vertex)
            }
        }
        let originXY: SIMD2<Float>
        if let center {
            let converted = convert(center)
            originXY = SIMD2<Float>(converted.x, converted.y)
        } else {
            originXY = SIMD2<Float>((minPoint.x + maxPoint.x) / 2,
                                     (minPoint.y + maxPoint.y) / 2)
        }
        let offset = SIMD3<Float>(originXY.x, originXY.y, minPoint.z)
        let centredTriangles = triangles.map { triangle in
            (triangle.0 - offset, triangle.1 - offset, triangle.2 - offset)
        }

        return centredTriangles
    }

    private func updateDimensionsAndPreview(from triangles: [STLExporter.Triangle]) {
        let bounds = boundingBox(of: triangles)
        let size = bounds.max - bounds.min
        dimensionsMM = size
        dimensionsText = "\(centimetres(size.x)) × \(centimetres(size.y)) × \(centimetres(size.z)) cm"
        exportedTriangleCount = triangles.count
        previewTriangles = downsampledPreview(from: triangles)
    }

    private func writeTriangles(_ triangles: [STLExporter.Triangle], format: ExportFormat, completeModel: Bool) {
        do {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let prefix = completeModel ? "Scan3D-completo" : "Scan3D"
            let fileName = "\(prefix)-\(formatter.string(from: Date())).\(format.fileExtension)"
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let url = documents.appendingPathComponent(fileName)
            switch format {
            case .stl:
                try STLExporter.write(triangles: triangles, to: url)
            case .obj:
                try OBJExporter.write(triangles: triangles, to: url)
            }
            exportedURL = url
            refreshSavedFiles()
            status = "\(format.label) exportado com \(triangles.count) triângulos. Medidas da caixa: \(dimensionsText ?? "")."
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            errorMessage = "Falhou a exportação: \(error.localizedDescription)"
        }
    }

    // MARK: - Caliper scale correction

    /// Uniformly rescales the model so the chosen bounding-box dimension
    /// matches a real caliper measurement. LiDAR scans are often a few
    /// percent off; one known dimension fixes the whole model.
    func applyCaliperCorrection(axis: ReferenceAxis, realMillimetres: Double) {
        guard let dimensionsMM else {
            errorMessage = "Exporta ou junta as passagens primeiro, para a app saber as medidas do scan."
            return
        }
        let scanned: Float
        switch axis {
        case .length: scanned = max(dimensionsMM.x, dimensionsMM.y)
        case .width: scanned = min(dimensionsMM.x, dimensionsMM.y)
        case .height: scanned = dimensionsMM.z
        }
        guard scanned > 0, realMillimetres > 0 else {
            errorMessage = "Introduz uma medida real válida em milímetros."
            return
        }
        let factor = Float(realMillimetres) / scanned
        guard factor > 0.5, factor < 2 else {
            errorMessage = "Essa correção daria uma escala de \(Int((Double(factor) * 100).rounded()))%, o que parece um erro de introdução. Confirma a medida e o eixo escolhido."
            return
        }

        func scaled(_ triangles: [STLExporter.Triangle]) -> [STLExporter.Triangle] {
            triangles.map { ($0.0 * factor, $0.1 * factor, $0.2 * factor) }
        }
        pass1Triangles = scaled(pass1Triangles)
        pass2Triangles = scaled(pass2Triangles)
        mergedTriangles = scaled(mergedTriangles)
        lastModelTriangles = scaled(lastModelTriangles)
        scaleFactor *= Double(factor)
        useStoredModelForExport = true

        let model = passState == .merged ? mergedTriangles : lastModelTriangles
        if !model.isEmpty {
            updateDimensionsAndPreview(from: model)
        }
        let percent = String(format: "%.1f", scaleFactor * 100).replacingOccurrences(of: ".", with: ",")
        status = "Escala corrigida pelo paquímetro: \(percent)% do scan original. Novas medidas: \(dimensionsText ?? ""). Exporta outra vez para gerar o ficheiro corrigido."
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: - Two passes

    func finishFirstPass(radius: Float) {
        guard center != nil else {
            errorMessage = "Marca primeiro o centro da peça: é esse ponto que alinha as duas passagens."
            return
        }
        guard let triangles = extractCurrentTriangles(radius: radius) else { return }
        pass1Triangles = triangles
        pass1TriangleCount = triangles.count
        passState = .awaitingFlip
        arView?.session.pause()
        isPaused = true
        status = "Passagem 1 guardada com \(triangles.count) triângulos."
        guidance = flipDirection == .forward
            ? "Vira a peça ao contrário rodando-a para a frente, sem a rodares de lado. Depois toca em começar a passagem 2."
            : "Vira a peça ao contrário rodando-a para o lado, sem a rodares para a frente. Depois toca em começar a passagem 2."
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func startSecondPass() {
        for entity in entities.values { entity.removeFromParent() }
        entities.removeAll()
        anchors.removeAll()
        center = nil
        centerMarker?.removeFromParent()
        centerMarker = nil
        clearRadiusRing()
        visitedSectors = []
        currentSector = nil
        coveragePercent = 0
        distanceCentimetres = nil
        lastPublishedDistance = nil
        isPaused = false
        passState = .second
        guidance = "Marca o centro da parte de baixo, agora virada para cima, e digitaliza à volta outra vez."
        updateStats()
        startSession(reset: true)
    }

    func finishSecondPass(radius: Float, yawDegrees: Float, verticalOffsetMM: Float) {
        guard center != nil else {
            errorMessage = "Marca primeiro o centro da parte de baixo: é esse ponto que alinha as duas passagens."
            return
        }
        guard let triangles = extractCurrentTriangles(radius: radius) else { return }
        pass2Triangles = triangles
        pass2TriangleCount = triangles.count
        mergePasses(yawDegrees: yawDegrees, verticalOffsetMM: verticalOffsetMM)
        passState = .merged
        arView?.session.pause()
        isPaused = true
    }

    func remerge(yawDegrees: Float, verticalOffsetMM: Float) {
        guard !pass1Triangles.isEmpty, !pass2Triangles.isEmpty else { return }
        mergePasses(yawDegrees: yawDegrees, verticalOffsetMM: verticalOffsetMM)
    }

    /// Aligns pass 2 back onto pass 1: both were centred on the marked
    /// centre, so undoing the flip (and an optional yaw correction) puts the
    /// underside under the top. The two meshes overlap at the sides, which
    /// is what closes the model.
    private func mergePasses(yawDegrees: Float, verticalOffsetMM: Float) {
        let height1 = boundingBox(of: pass1Triangles).max.z
        let height2 = boundingBox(of: pass2Triangles).max.z
        let totalHeight = max(height1, height2)
        let yaw = yawDegrees * .pi / 180
        let cosYaw = cos(yaw)
        let sinYaw = sin(yaw)

        func transform(_ vertex: SIMD3<Float>) -> SIMD3<Float> {
            let rotated = SIMD3<Float>(
                vertex.x * cosYaw - vertex.y * sinYaw,
                vertex.x * sinYaw + vertex.y * cosYaw,
                vertex.z
            )
            switch flipDirection {
            case .forward:
                return SIMD3<Float>(rotated.x, -rotated.y, totalHeight - rotated.z + verticalOffsetMM)
            case .sideways:
                return SIMD3<Float>(-rotated.x, rotated.y, totalHeight - rotated.z + verticalOffsetMM)
            }
        }

        var combined = pass1Triangles
        combined.append(contentsOf: pass2Triangles.map {
            (transform($0.0), transform($0.1), transform($0.2))
        })

        if fillHoles {
            let result = fillBoundaryHoles(in: combined)
            mergedTriangles = result.triangles
            filledHoleCount = result.filled
        } else {
            mergedTriangles = combined
            filledHoleCount = 0
        }

        lastModelTriangles = mergedTriangles
        useStoredModelForExport = false
        updateDimensionsAndPreview(from: mergedTriangles)
        status = "Passagens juntas: \(mergedTriangles.count) triângulos, \(filledHoleCount) buraco(s) fechado(s). Confirma o alinhamento na pré-visualização."
        guidance = "Modelo das duas passagens pronto. Se estiver desalinhado, ajusta a rotação/altura em Exportar e rejunta."
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func boundingBox(of triangles: [STLExporter.Triangle]) -> (min: SIMD3<Float>, max: SIMD3<Float>) {
        var minPoint = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maxPoint = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for triangle in triangles {
            for vertex in [triangle.0, triangle.1, triangle.2] {
                minPoint = simd_min(minPoint, vertex)
                maxPoint = simd_max(maxPoint, vertex)
            }
        }
        if triangles.isEmpty { return (.zero, .zero) }
        return (minPoint, maxPoint)
    }

    /// Welds vertices on a 1 mm grid, finds boundary loops (edges used by a
    /// single triangle) and closes each loop with a fan to its centroid.
    /// This closes small gaps; it does not rebuild missing geometry.
    private func fillBoundaryHoles(
        in triangles: [STLExporter.Triangle]
    ) -> (triangles: [STLExporter.Triangle], filled: Int) {
        struct VertexKey: Hashable { let x: Int; let y: Int; let z: Int }
        struct EdgeKey: Hashable { let a: Int; let b: Int }
        struct DirectedEdge: Hashable { let start: Int; let end: Int }

        var vertexIndex: [VertexKey: Int] = [:]
        var vertices: [SIMD3<Float>] = []
        func index(of vertex: SIMD3<Float>) -> Int {
            let key = VertexKey(x: Int(vertex.x.rounded()), y: Int(vertex.y.rounded()), z: Int(vertex.z.rounded()))
            if let existing = vertexIndex[key] { return existing }
            let newIndex = vertices.count
            vertexIndex[key] = newIndex
            vertices.append(vertex)
            return newIndex
        }

        var seenTriangles: Set<[Int]> = []
        var edgeCounts: [EdgeKey: Int] = [:]
        var directedEdges: [DirectedEdge] = []
        for triangle in triangles {
            let i0 = index(of: triangle.0)
            let i1 = index(of: triangle.1)
            let i2 = index(of: triangle.2)
            guard i0 != i1, i1 != i2, i0 != i2 else { continue }
            let key = [i0, i1, i2].sorted()
            guard seenTriangles.insert(key).inserted else { continue }
            for edge in [DirectedEdge(start: i0, end: i1),
                         DirectedEdge(start: i1, end: i2),
                         DirectedEdge(start: i2, end: i0)] {
                directedEdges.append(edge)
                let edgeKey = EdgeKey(a: min(edge.start, edge.end), b: max(edge.start, edge.end))
                edgeCounts[edgeKey, default: 0] += 1
            }
        }

        let boundary = directedEdges.filter {
            edgeCounts[EdgeKey(a: min($0.start, $0.end), b: max($0.start, $0.end))] == 1
        }
        var adjacency: [Int: [DirectedEdge]] = [:]
        for edge in boundary { adjacency[edge.start, default: []].append(edge) }

        var used: Set<DirectedEdge> = []
        var result = triangles
        var filled = 0
        for first in boundary where !used.contains(first) {
            var loop: [Int] = [first.start]
            var current = first
            while true {
                used.insert(current)
                loop.append(current.end)
                if current.end == loop.first { break }
                guard let next = adjacency[current.end]?.first(where: { !used.contains($0) }) else { break }
                current = next
                if loop.count > 600 { break }
            }
            guard loop.count >= 4, loop.count <= 501, loop.first == loop.last else { continue }
            let loopVertices = Array(loop.dropLast())
            let centroid = loopVertices.reduce(SIMD3<Float>.zero) { $0 + vertices[$1] } / Float(loopVertices.count)
            for index in loopVertices.indices {
                let a = vertices[loopVertices[index]]
                let b = vertices[loopVertices[(index + 1) % loopVertices.count]]
                result.append((centroid, b, a))
            }
            filled += 1
        }
        return (result, filled)
    }

    func refreshSavedFiles() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: documents,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let modelsDirectory = documents.appendingPathComponent("Scan3D-Modelos", isDirectory: true)
        let modelContents = (try? FileManager.default.contentsOfDirectory(
            at: modelsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        savedFiles = (contents + modelContents)
            .filter { ["stl", "obj", "usdz"].contains($0.pathExtension.lowercased()) }
            .sorted { modificationDate(of: $0) > modificationDate(of: $1) }
    }

    func deleteSavedFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        if exportedURL == url { exportedURL = nil }
        refreshSavedFiles()
    }

    // MARK: - Guided coverage

    private func updateGuidance(cameraPosition: SIMD3<Float>, trackingState: ARCamera.TrackingState) {
        switch trackingState {
        case .normal:
            trackingQuality = "Boa"
        case .notAvailable:
            trackingQuality = "Sem tracking"
        case .limited(let reason):
            switch reason {
            case .initializing: trackingQuality = "A iniciar"
            case .excessiveMotion: trackingQuality = "Movimento rápido"
            case .insufficientFeatures: trackingQuality = "Pouca textura/luz"
            case .relocalizing: trackingQuality = "A relocalizar"
            @unknown default: trackingQuality = "Limitada"
            }
        }

        guard let center else { return }
        let delta = cameraPosition - center
        let distance = simd_length(delta)
        let centimetres = Int((distance * 100).rounded())
        if lastPublishedDistance == nil || abs(centimetres - (lastPublishedDistance ?? 0)) >= 2 {
            distanceCentimetres = centimetres
            lastPublishedDistance = centimetres
        }

        let horizontal = sqrt(delta.x * delta.x + delta.z * delta.z)
        let sector: Int
        if delta.y > horizontal * 0.75 && distance > 0.15 {
            sector = 8 // from above
        } else {
            var angle = atan2(delta.x, delta.z)
            if angle < 0 { angle += 2 * .pi }
            sector = Int(angle / (2 * .pi) * 8) % 8
        }

        if currentSector != sector {
            currentSector = sector
            if !visitedSectors.contains(sector) {
                visitedSectors.insert(sector)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            coveragePercent = Int((Double(visitedSectors.count) / 9.0 * 100).rounded())
        }

        if distance < 0.20 {
            guidance = "Estás demasiado perto. Afasta-te para 25–50 cm da peça."
        } else if distance > 0.65 {
            guidance = "Estás longe. Aproxima-te para 25–50 cm para captar detalhe."
        } else if visitedSectors.count >= 9 {
            guidance = "Cobertura completa à volta e de cima. Já podes exportar."
        } else if !visitedSectors.contains(8) && visitedSectors.count >= 7 {
            guidance = "Falta a vista de cima: levanta o telemóvel e aponta para baixo sobre a peça."
        } else {
            guidance = "Continua a rodar devagar à volta da peça. Faltam \(9 - visitedSectors.count) posição(ões)."
        }
    }

    // MARK: - Session and mesh

    private func startSession(reset: Bool) {
        guard let arView else { return }

        guard ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) else {
            status = "Este iPhone não suporta reconstrução de cena com LiDAR."
            errorMessage = "É necessário um iPhone Pro com LiDAR, como o iPhone 14 Pro."
            return
        }

        let configuration = ARWorldTrackingConfiguration()
        configuration.sceneReconstruction = .meshWithClassification
        configuration.planeDetection = [.horizontal]
        configuration.environmentTexturing = .automatic

        let options: ARSession.RunOptions = reset ? [.resetTracking, .removeExistingAnchors] : []
        arView.session.run(configuration, options: options)
        status = "Aponta para a peça, marca o centro e move o telemóvel devagar à volta dela."
    }

    private func handleAddedOrUpdated(_ meshAnchors: [ARMeshAnchor]) {
        for anchor in meshAnchors {
            anchors[anchor.identifier] = anchor

            do {
                let mesh = try makeMeshResource(from: anchor)
                if let entity = entities[anchor.identifier] {
                    entity.model = ModelComponent(mesh: mesh, materials: [meshMaterial])
                    entity.transform = Transform(matrix: anchor.transform)
                } else {
                    let entity = ModelEntity(mesh: mesh, materials: [meshMaterial])
                    entity.transform = Transform(matrix: anchor.transform)
                    root.addChild(entity)
                    entities[anchor.identifier] = entity
                }
            } catch {
                // A single malformed anchor should not stop the scan.
                continue
            }
        }
        refreshMeshVisibility()
        updateStats()
    }

    private func handleRemoved(_ meshAnchors: [ARMeshAnchor]) {
        for anchor in meshAnchors {
            anchors.removeValue(forKey: anchor.identifier)
            entities[anchor.identifier]?.removeFromParent()
            entities.removeValue(forKey: anchor.identifier)
        }
        updateStats()
    }

    private func updateStats() {
        anchorCount = anchors.count
        triangleCount = anchors.values.reduce(0) { $0 + $1.geometry.faces.count }
    }

    private func updateRadiusRing(radius: Float) {
        clearRadiusRing()
        guard let center else { return }
        let material = SimpleMaterial(color: .systemOrange, isMetallic: false)
        for index in 0..<48 {
            let angle = Float(index) / 48 * 2 * .pi
            let dot = ModelEntity(mesh: .generateSphere(radius: 0.004), materials: [material])
            dot.position = SIMD3<Float>(
                center.x + cos(angle) * radius,
                center.y,
                center.z + sin(angle) * radius
            )
            radiusRing.addChild(dot)
        }
    }

    private func clearRadiusRing() {
        for child in Array(radiusRing.children) {
            child.removeFromParent()
        }
    }

    /// Removes mostly-horizontal triangles sitting at the lowest captured
    /// level — in practice the tabletop — while keeping the part's sides.
    private func removingTable(
        from triangles: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)]
    ) -> [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] {
        let lowestY = triangles.flatMap { [$0.0.y, $0.1.y, $0.2.y] }.min() ?? 0
        return triangles.filter { triangle in
            let highestY = max(triangle.0.y, triangle.1.y, triangle.2.y)
            guard highestY < lowestY + 0.015 else { return true }
            let normal = simd_cross(triangle.1 - triangle.0, triangle.2 - triangle.0)
            let length = simd_length(normal)
            guard length > 0.000_000_1 else { return false }
            return abs(normal.y / length) < 0.85
        }
    }

    private func downsampledPreview(
        from triangles: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)]
    ) -> [PreviewTriangle] {
        let strideBy = max(1, triangles.count / 2500)
        return stride(from: 0, to: triangles.count, by: strideBy).map { index in
            let triangle = triangles[index]
            return PreviewTriangle(a: triangle.0, b: triangle.1, c: triangle.2)
        }
    }

    private func centimetres(_ millimetres: Float) -> String {
        String(format: "%.1f", Double(millimetres / 10)).replacingOccurrences(of: ".", with: ",")
    }

    private func modificationDate(of url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private func photosFolder() throws -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("Scan3D-Fotos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func refreshPhotoCount() {
        guard let folder = try? photosFolder() else { return }
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        photoCount = contents.filter { $0.lowercased().hasSuffix(".jpg") }.count
    }

    private func makeMeshResource(from anchor: ARMeshAnchor) throws -> MeshResource {
        var descriptor = MeshDescriptor()
        descriptor.name = "lidar-mesh"
        descriptor.positions = MeshBuffers.Positions(extractVertices(from: anchor))
        descriptor.normals = MeshBuffers.Normals(extractNormals(from: anchor))
        descriptor.primitives = .triangles(visibleIndices(from: anchor))
        return try MeshResource.generate(from: [descriptor])
    }

    /// Indices for display, with table/floor/wall faces removed so the
    /// mesh shows the part instead of the room around it.
    private func visibleIndices(from anchor: ARMeshAnchor) -> [UInt32] {
        let indices = extractIndices(from: anchor)
        let classifications = extractClassifications(from: anchor)
        guard classifications.count * 3 == indices.count else { return indices }
        var result: [UInt32] = []
        result.reserveCapacity(indices.count)
        for face in classifications.indices where !isRoomSurface(classifications[face]) {
            result.append(contentsOf: indices[(face * 3)..<(face * 3 + 3)])
        }
        return result
    }

    private func extractVertices(from anchor: ARMeshAnchor) -> [SIMD3<Float>] {
        extractVector3(from: anchor.geometry.vertices)
    }

    private func extractNormals(from anchor: ARMeshAnchor) -> [SIMD3<Float>] {
        extractVector3(from: anchor.geometry.normals)
    }

    private func extractVector3(from source: ARGeometrySource) -> [SIMD3<Float>] {
        let pointer = source.buffer.contents().advanced(by: source.offset)
        var result: [SIMD3<Float>] = []
        result.reserveCapacity(source.count)

        for index in 0..<source.count {
            let base = index * source.stride
            let x = pointer.loadUnaligned(fromByteOffset: base, as: Float.self)
            let y = pointer.loadUnaligned(fromByteOffset: base + 4, as: Float.self)
            let z = pointer.loadUnaligned(fromByteOffset: base + 8, as: Float.self)
            result.append(SIMD3<Float>(x, y, z))
        }

        return result
    }

    private func extractIndices(from anchor: ARMeshAnchor) -> [UInt32] {
        let faces = anchor.geometry.faces
        let pointer = faces.buffer.contents()
        let totalIndices = faces.count * faces.indexCountPerPrimitive
        var result: [UInt32] = []
        result.reserveCapacity(totalIndices)

        for index in 0..<totalIndices {
            if faces.bytesPerIndex == MemoryLayout<UInt32>.size {
                result.append(pointer.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self))
            } else if faces.bytesPerIndex == MemoryLayout<UInt16>.size {
                result.append(UInt32(pointer.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self)))
            }
        }

        return result
    }

    /// Per-face classification from ARKit (table, floor, wall, ...).
    /// The part itself usually comes back as `.none`.
    private func extractClassifications(from anchor: ARMeshAnchor) -> [ARMeshClassification] {
        guard let source = anchor.geometry.classification else { return [] }
        let pointer = source.buffer.contents().advanced(by: source.offset)
        return (0..<source.count).map { index in
            let raw = pointer.loadUnaligned(fromByteOffset: index * source.stride, as: UInt8.self)
            return ARMeshClassification(rawValue: Int(raw)) ?? .none
        }
    }

    /// Surfaces that are the room, not the part.
    private func isRoomSurface(_ classification: ARMeshClassification) -> Bool {
        switch classification {
        case .floor, .table, .wall, .ceiling, .window, .door:
            return true
        default:
            return false
        }
    }

    private func worldPoint(_ local: SIMD3<Float>, transform: simd_float4x4) -> SIMD3<Float> {
        let world = simd_mul(transform, SIMD4<Float>(local.x, local.y, local.z, 1))
        return SIMD3<Float>(world.x, world.y, world.z)
    }

    /// ARKit uses metres with Y up. Convert to millimetres with Z up for slicers.
    private func convert(_ point: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(point.x, -point.z, point.y) * 1000
    }
}

extension ScanManager: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let column = frame.camera.transform.columns.3
        let position = SIMD3<Float>(column.x, column.y, column.z)
        let trackingState = frame.camera.trackingState
        Task { @MainActor in
            self.updateGuidance(cameraPosition: position, trackingState: trackingState)
        }
    }

    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        let meshAnchors = anchors.compactMap { $0 as? ARMeshAnchor }
        guard !meshAnchors.isEmpty else { return }
        Task { @MainActor in
            self.handleAddedOrUpdated(meshAnchors)
        }
    }

    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        let meshAnchors = anchors.compactMap { $0 as? ARMeshAnchor }
        guard !meshAnchors.isEmpty else { return }
        Task { @MainActor in
            self.handleAddedOrUpdated(meshAnchors)
        }
    }

    nonisolated func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        let meshAnchors = anchors.compactMap { $0 as? ARMeshAnchor }
        guard !meshAnchors.isEmpty else { return }
        Task { @MainActor in
            self.handleRemoved(meshAnchors)
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        Task { @MainActor in
            self.errorMessage = "A sessão AR falhou: \(error.localizedDescription)"
        }
    }
}
