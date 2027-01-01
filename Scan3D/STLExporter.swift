import Foundation
import simd

enum STLExporter {
    typealias Triangle = (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)

    /// Writes a binary STL. Coordinates are expected to already be in millimetres.
    static func write(triangles: [Triangle], to url: URL) throws {
        var data = Data()
        data.reserveCapacity(84 + triangles.count * 50)

        // 80-byte header (must not start with "solid" for binary STL readers).
        var header = [UInt8](repeating: 0, count: 80)
        let title = Array("Scan3D LiDAR export".utf8)
        header.replaceSubrange(0..<title.count, with: title)
        data.append(contentsOf: header)
        append(UInt32(triangles.count), to: &data)

        for triangle in triangles {
            let normal = faceNormal(triangle)
            append(normal.x, to: &data)
            append(normal.y, to: &data)
            append(normal.z, to: &data)

            for vertex in [triangle.0, triangle.1, triangle.2] {
                append(vertex.x, to: &data)
                append(vertex.y, to: &data)
                append(vertex.z, to: &data)
            }

            append(UInt16(0), to: &data) // attribute byte count
        }

        try data.write(to: url, options: .atomic)
    }

    private static func faceNormal(_ triangle: Triangle) -> SIMD3<Float> {
        let edge1 = triangle.1 - triangle.0
        let edge2 = triangle.2 - triangle.0
        let cross = simd_cross(edge1, edge2)
        let length = simd_length(cross)
        guard length > 0.000_000_1 else { return SIMD3<Float>(0, 0, 1) }
        return cross / length
    }

    private static func append(_ value: Float, to data: inout Data) {
        append(value.bitPattern, to: &data)
    }

    private static func append(_ value: UInt32, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    private static func append(_ value: UInt16, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }
}

enum OBJExporter {
    /// Writes a Wavefront OBJ with the same millimetre, Z-up coordinates as
    /// the STL export, for tools that prefer OBJ.
    static func write(triangles: [STLExporter.Triangle], to url: URL) throws {
        var text = "# Scan3D LiDAR export (millimetres, Z up)\n"
        text.reserveCapacity(triangles.count * 96)
        for triangle in triangles {
            for vertex in [triangle.0, triangle.1, triangle.2] {
                text += String(format: "v %.3f %.3f %.3f\n", Double(vertex.x), Double(vertex.y), Double(vertex.z))
            }
        }
        for index in triangles.indices {
            let base = index * 3 + 1
            text += "f \(base) \(base + 1) \(base + 2)\n"
        }
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}
