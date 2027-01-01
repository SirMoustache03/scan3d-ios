import SceneKit
import SwiftUI

struct ContentView: View {
    @StateObject private var manager = ScanManager()
    @State private var radiusCentimetres: Double = 20
    @State private var tab: Tab = .scan
    @State private var showingPreview = false
    @State private var showingLibrary = false
    @State private var showingHelp = false
    @State private var yawDegrees: Double = 0
    @State private var verticalOffsetMM: Double = 0
    @State private var referenceAxis: ReferenceAxis = .length
    @State private var caliperText = ""
    @State private var showingDetailed = false
    @State private var menusCollapsed = false

    enum Tab: String, CaseIterable, Identifiable {
        case scan = "Digitalizar"
        case export = "Exportar"
        case more = "Mais"
        var id: String { rawValue }
    }

    var body: some View {
        ZStack {
            ARViewContainer(manager: manager)
                .ignoresSafeArea()

            Image(systemName: "plus")
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .shadow(radius: 3)
                .allowsHitTesting(false)

            VStack {
                if menusCollapsed {
                    compactBar
                } else {
                    statusCard
                }
                Spacer()
                if !menusCollapsed {
                    controlsCard
                }
            }
            .padding()
            .animation(.easeInOut(duration: 0.25), value: menusCollapsed)
        }
        .onChange(of: radiusCentimetres) { _, newValue in
            manager.setRadius(Float(newValue / 100))
        }
        .sheet(isPresented: $showingPreview) {
            PreviewView(manager: manager)
        }
        .sheet(isPresented: $showingLibrary) {
            LibraryView(manager: manager)
        }
        .sheet(isPresented: $showingHelp) {
            HelpView()
        }
        .fullScreenCover(isPresented: $showingDetailed, onDismiss: {
            manager.resumeIfPaused()
            manager.refreshSavedFiles()
        }) {
            DetailedCaptureView()
        }
        .alert(
            "Scan3D",
            isPresented: Binding(
                get: { manager.errorMessage != nil },
                set: { if !$0 { manager.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                manager.errorMessage = nil
            }
        } message: {
            Text(manager.errorMessage ?? "")
        }
    }

    // MARK: - Status

    /// Slim bar shown while the menus are hidden, so the part stays visible.
    private var compactBar: some View {
        HStack(spacing: 12) {
            Text("\(manager.coveragePercent)%")
                .font(.headline.monospacedDigit())
                .foregroundStyle(.teal)
            Text(manager.guidance)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button {
                menusCollapsed = false
            } label: {
                Label("Menus", systemImage: "chevron.down.circle.fill")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scan3D LiDAR")
                        .font(.headline)
                    Text(passLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Spacer()
                Text("\(manager.coveragePercent)%")
                    .font(.title3.bold().monospacedDigit())
                    .foregroundStyle(.teal)
                Text("cobertura")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    menusCollapsed = true
                } label: {
                    Image(systemName: "eye.slash.circle.fill")
                        .font(.title3)
                }
                .accessibilityLabel("Esconder menus")
            }

            ProgressView(value: Double(manager.coveragePercent), total: 100)
                .tint(.teal)

            sectorBar

            Text(manager.guidance)
                .font(.subheadline.weight(.medium))

            Text(manager.status)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Label("\(manager.triangleCount) triângulos", systemImage: "triangle")
                if let distance = manager.distanceCentimetres {
                    Label("\(distance) cm", systemImage: "ruler")
                }
                Label(manager.trackingQuality, systemImage: "dot.radiowaves.left.and.right")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    /// Eight positions around the part plus the view from above.
    private var sectorBar: some View {
        HStack(spacing: 5) {
            ForEach(0..<8, id: \.self) { sector in
                Capsule()
                    .fill(sectorColour(sector))
                    .frame(height: 8)
            }
            Image(systemName: "arrow.down.circle.fill")
                .font(.caption)
                .foregroundStyle(manager.visitedSectors.contains(8) ? .teal : .secondary.opacity(0.4))
        }
    }

    private var passLabel: String {
        switch manager.passState {
        case .first: return "Passagem 1 de 2 · cima e lados"
        case .awaitingFlip: return "Passagem 1 guardada · vira a peça"
        case .second: return "Passagem 2 de 2 · parte de baixo"
        case .merged: return "Modelo completo · duas passagens juntas"
        }
    }

    private func sectorColour(_ sector: Int) -> Color {
        if manager.currentSector == sector { return .orange }
        return manager.visitedSectors.contains(sector) ? .teal : .secondary.opacity(0.25)
    }

    // MARK: - Controls

    private var controlsCard: some View {
        VStack(spacing: 12) {
            Button {
                menusCollapsed = true
            } label: {
                Label("Esconder menus e ver a peça", systemImage: "eye.slash")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Picker("Secção", selection: $tab) {
                ForEach(Tab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            switch tab {
            case .scan: scanControls
            case .export: exportControls
            case .more: moreControls
            }
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    private var scanControls: some View {
        VStack(spacing: 12) {
            Button {
                if !manager.isPaused { manager.togglePause() }
                showingDetailed = true
            } label: {
                Label("Modo detalhado com cor (Object Capture)", systemImage: "camera.metering.matrix")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)

            passButton

            if manager.passState == .awaitingFlip || manager.passState == .second {
                Picker("Como viraste a peça", selection: $manager.flipDirection) {
                    ForEach(FlipDirection.allCases) { direction in
                        Text(direction.rawValue).tag(direction)
                    }
                }
                .pickerStyle(.segmented)
            }

            HStack {
                Text("Raio de exportação")
                Spacer()
                Text("\(Int(radiusCentimetres)) cm")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Slider(value: $radiusCentimetres, in: 5...200, step: 5)

            HStack(spacing: 10) {
                Button("Peça (20 cm)") { radiusCentimetres = 20 }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                Button("Área grande (1,5 m)") { radiusCentimetres = 150 }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
            }
            .font(.caption)

            HStack(spacing: 10) {
                Button {
                    manager.markCenter()
                } label: {
                    Label("Marcar centro", systemImage: "scope")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    manager.togglePause()
                } label: {
                    Label(manager.isPaused ? "Continuar" : "Pausar",
                          systemImage: manager.isPaused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: 10) {
                Button {
                    manager.capturePhoto()
                } label: {
                    Label("Foto (\(manager.photoCount))", systemImage: "camera")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Toggle("Malha", isOn: $manager.showMesh)
                    .frame(maxWidth: .infinity)
            }

            HStack(spacing: 10) {
                Button {
                    manager.addMeasurePoint()
                } label: {
                    Label(manager.measureDistanceText ?? "Medir ponto (\(manager.measurePoints.count)/2)",
                          systemImage: "ruler")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.yellow)

                Button {
                    manager.clearMeasure()
                } label: {
                    Label("Limpar medida", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(manager.measurePoints.isEmpty)
            }

        }
    }

    @ViewBuilder
    private var passButton: some View {
        switch manager.passState {
        case .first:
            Button {
                manager.finishFirstPass(radius: Float(radiusCentimetres / 100))
            } label: {
                Label("Terminar passagem 1", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(manager.center == nil || manager.triangleCount == 0)
        case .awaitingFlip:
            Button {
                manager.startSecondPass()
            } label: {
                Label("Já virei a peça — começar passagem 2", systemImage: "arrow.triangle.2.circlepath")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        case .second:
            Button {
                manager.finishSecondPass(
                    radius: Float(radiusCentimetres / 100),
                    yawDegrees: Float(yawDegrees),
                    verticalOffsetMM: Float(verticalOffsetMM)
                )
                if manager.passState == .merged { tab = .export }
            } label: {
                Label("Juntar passagens", systemImage: "square.stack.3d.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(manager.center == nil || manager.triangleCount == 0)
        case .merged:
            Button {
                tab = .export
            } label: {
                Label("Modelo junto — ver e exportar", systemImage: "checkmark.seal")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
        }
    }

    private var exportControls: some View {
        ScrollView {
        VStack(spacing: 12) {
            if let dimensions = manager.dimensionsText {
                HStack {
                    Label(dimensions, systemImage: "cube")
                    Spacer()
                    Text("\(manager.exportedTriangleCount) triângulos")
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline.monospacedDigit())
            } else {
                Text("Ainda não exportaste nesta sessão. As medidas da peça aparecem aqui depois da primeira exportação.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                Button {
                    manager.export(radius: Float(radiusCentimetres / 100), format: .stl)
                } label: {
                    Label("Exportar STL", systemImage: "cube")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(manager.triangleCount == 0)

                Button {
                    manager.export(radius: Float(radiusCentimetres / 100), format: .obj)
                } label: {
                    Label("Exportar OBJ", systemImage: "cube.transparent")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(manager.triangleCount == 0)
            }

            HStack(spacing: 10) {
                Button {
                    showingPreview = true
                } label: {
                    Label("Pré-visualizar", systemImage: "eye")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(manager.previewTriangles.isEmpty)

                if let exportedURL = manager.exportedURL {
                    ShareLink(item: exportedURL) {
                        Label("Partilhar", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            Divider()
            Text("Correção por paquímetro")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(manager.dimensionsMM == nil
                 ? "Depois de exportar ou juntar as passagens, mede uma dimensão real da peça com o paquímetro e a app corrige a escala de todo o modelo."
                 : "Mede esta dimensão na peça real e introduz o valor: a app escala todo o modelo para coincidir.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Picker("Dimensão de referência", selection: $referenceAxis) {
                ForEach(ReferenceAxis.allCases) { axis in
                    Text(axis.rawValue).tag(axis)
                }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 10) {
                TextField("Medida real (mm)", text: $caliperText)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                Button("Aplicar correção") {
                    let value = Double(caliperText.replacingOccurrences(of: ",", with: ".")) ?? 0
                    manager.applyCaliperCorrection(axis: referenceAxis, realMillimetres: value)
                }
                .buttonStyle(.borderedProminent)
                .disabled(manager.dimensionsMM == nil || caliperText.isEmpty)
            }
            if manager.scaleFactor != 1 {
                Text("Escala atual: \(String(format: "%.1f", manager.scaleFactor * 100).replacingOccurrences(of: ".", with: ","))% do scan original")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Toggle("Remover mesa ao exportar", isOn: $manager.removeTable)
            Toggle("Fechar buracos ao juntar", isOn: $manager.fillHoles)

            if manager.passState == .merged {
                Divider()
                Text("Ajuste do alinhamento da passagem 2")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Text("Rotação")
                    Slider(value: $yawDegrees, in: -45...45, step: 5)
                    Text("\(Int(yawDegrees))°")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("Altura")
                    Slider(value: $verticalOffsetMM, in: -20...20, step: 1)
                    Text("\(Int(verticalOffsetMM)) mm")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Button {
                    manager.remerge(
                        yawDegrees: Float(yawDegrees),
                        verticalOffsetMM: Float(verticalOffsetMM)
                    )
                } label: {
                    Label("Rejuntar com ajustes", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Text("Passagem 1: \(manager.pass1TriangleCount) triângulos · Passagem 2: \(manager.pass2TriangleCount) · Buracos fechados: \(manager.filledHoleCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        }
        .frame(maxHeight: 380)
    }

    private var moreControls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Button {
                    manager.refreshSavedFiles()
                    showingLibrary = true
                } label: {
                    Label("Biblioteca (\(manager.savedFiles.count))", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    showingHelp = true
                } label: {
                    Label("Ajuda", systemImage: "questionmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: 10) {
                Button {
                    manager.clearCenter()
                } label: {
                    Label("Apagar centro", systemImage: "scope")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(manager.center == nil)

                Button(role: .destructive) {
                    manager.reset()
                } label: {
                    Label("Reiniciar scan", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

// MARK: - Mesh preview

struct PreviewView: View {
    @ObservedObject var manager: ScanManager
    @Environment(\.dismiss) private var dismiss
    @State private var projection: Projection = .top

    enum Projection: String, CaseIterable, Identifiable {
        case top = "Cima"
        case front = "Frente"
        case side = "Lado"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                ModelPreview3D(triangles: manager.previewTriangles)
                    .frame(height: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                Text("Arrasta para rodar o modelo · pinça para zoom")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Vista", selection: $projection) {
                    ForEach(Projection.allCases) { projection in
                        Text(projection.rawValue).tag(projection)
                    }
                }
                .pickerStyle(.segmented)

                Canvas { context, size in
                    draw(in: &context, size: size)
                }
                .background(Color.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 16))

                if let dimensions = manager.dimensionsText {
                    Text("Caixa envolvente: \(dimensions) · \(manager.exportedTriangleCount) triângulos")
                        .font(.subheadline.monospacedDigit())
                }
                Text("Modelo já centrado e com a base em Z = 0. Em baixo, as vistas cima/frente/lado.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .navigationTitle("Modelo 3D")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fechar") { dismiss() }
                }
            }
        }
    }

    private func point(_ vertex: SIMD3<Float>) -> CGPoint {
        switch projection {
        case .top: return CGPoint(x: CGFloat(vertex.x), y: CGFloat(vertex.y))
        case .front: return CGPoint(x: CGFloat(vertex.x), y: CGFloat(-vertex.z))
        case .side: return CGPoint(x: CGFloat(vertex.y), y: CGFloat(-vertex.z))
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let triangles = manager.previewTriangles
        guard !triangles.isEmpty else { return }

        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for triangle in triangles {
            for vertex in [triangle.a, triangle.b, triangle.c] {
                let p = point(vertex)
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
        }
        let width = max(maxX - minX, 1)
        let height = max(maxY - minY, 1)
        let scale = min((size.width - 32) / width, (size.height - 32) / height)

        func map(_ vertex: SIMD3<Float>) -> CGPoint {
            let p = point(vertex)
            return CGPoint(
                x: size.width / 2 + (p.x - (minX + maxX) / 2) * scale,
                y: size.height / 2 + (p.y - (minY + maxY) / 2) * scale
            )
        }

        for triangle in triangles {
            var path = Path()
            path.move(to: map(triangle.a))
            path.addLine(to: map(triangle.b))
            path.addLine(to: map(triangle.c))
            path.closeSubpath()
            context.stroke(path, with: .color(.teal.opacity(0.55)), lineWidth: 0.7)
        }
    }
}

// MARK: - Saved files

struct LibraryView: View {
    @ObservedObject var manager: ScanManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if manager.savedFiles.isEmpty {
                    Text("Ainda não há ficheiros exportados. Exporta um STL ou OBJ e ele aparece aqui.")
                        .foregroundStyle(.secondary)
                }
                ForEach(manager.savedFiles, id: \.self) { url in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(url.lastPathComponent)
                                .font(.subheadline)
                            Text(url.pathExtension.uppercased())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        ShareLink(item: url) {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
                .onDelete { offsets in
                    offsets.map { manager.savedFiles[$0] }.forEach(manager.deleteSavedFile)
                }
            }
            .navigationTitle("Biblioteca")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fechar") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Help

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Como digitalizar") {
                    Text("1. Peça imóvel sobre superfície mate, com boa luz.")
                    Text("2. Aponta a mira ao meio da peça e toca em Marcar centro.")
                    Text("3. Ajusta o raio: o anel laranja mostra a zona exportada.")
                    Text("4. Roda devagar à volta da peça a 25–50 cm, seguindo a barra de cobertura, e termina com a vista de cima.")
                    Text("5. Em Exportar, gera o STL, confirma as medidas e partilha para o PC.")
                }
                Section("Dicas") {
                    Text("Peças pretas, brilhantes ou transparentes captam pior. Uma luz forte e difusa ajuda.")
                    Text("Marca o centro no mesmo ponto da peça nas duas passagens: é esse ponto que alinha a parte de baixo com a de cima.")
                    Text("Confirma sempre uma medida conhecida no Bambu Studio ou com paquímetro antes de imprimir encaixes.")
                    Text("Usa o botão Foto para guardar fotografias de referência da peça durante o scan.")
                }
            }
            .navigationTitle("Ajuda")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fechar") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Rotatable 3D preview

struct ModelPreview3D: UIViewRepresentable {
    let triangles: [PreviewTriangle]

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.backgroundColor = UIColor.black
        view.scene = makeScene()
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {}

    private func makeScene() -> SCNScene {
        let scene = SCNScene()
        guard !triangles.isEmpty else { return scene }

        var vertices: [SCNVector3] = []
        vertices.reserveCapacity(triangles.count * 3)
        var indices: [UInt32] = []
        indices.reserveCapacity(triangles.count * 3)
        var minPoint = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maxPoint = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for triangle in triangles {
            for vertex in [triangle.a, triangle.b, triangle.c] {
                // Export space is millimetres, Z up. SceneKit is Y up.
                let converted = SIMD3<Float>(vertex.x, vertex.z, -vertex.y) / 1000
                vertices.append(SCNVector3(converted.x, converted.y, converted.z))
                indices.append(UInt32(vertices.count - 1))
                minPoint = simd_min(minPoint, converted)
                maxPoint = simd_max(maxPoint, converted)
            }
        }
        let source = SCNGeometrySource(vertices: vertices)
        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = UIColor.systemTeal
        material.isDoubleSided = true
        material.lightingModel = .physicallyBased
        geometry.materials = [material]
        scene.rootNode.addChildNode(SCNNode(geometry: geometry))

        let center = (minPoint + maxPoint) / 2
        let size = simd_length(maxPoint - minPoint)
        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        cameraNode.position = SCNVector3(center.x + size, center.y + size * 0.7, center.z + size)
        cameraNode.look(at: SCNVector3(center.x, center.y, center.z))
        scene.rootNode.addChildNode(cameraNode)
        return scene
    }
}
