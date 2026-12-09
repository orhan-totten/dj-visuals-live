import CoreGraphics
import Foundation
import ModelIO
import OOCore
import simd

/// Triangles read from a 3D file, flattened into one mesh in model space.
/// Loading is CPU-only, so it is safe on any background queue and in tests.
public struct ModelGeometry: Sendable {
    public var positions: [SIMD3<Float>]
    public var normals: [SIMD3<Float>]
    public var indices: [UInt32]

    public var triangleCount: Int { indices.count / 3 }

    /// Above this the per-triangle effects (shatter, dust) get too heavy for a live show.
    public static let maximumTriangles = 400_000

    static let candidateExtensions = ["usdz", "usd", "usda", "usdc", "obj", "stl", "ply", "abc"]

    /// File extensions this Mac's Model I/O can read.
    public static let extensions: Set<String> = Set(candidateExtensions.filter { MDLAsset.canImportFileExtension($0) })

    public init(positions: [SIMD3<Float>], normals: [SIMD3<Float>], indices: [UInt32]) {
        self.positions = positions
        self.normals = normals
        self.indices = indices
    }

    public static func load(_ url: URL) throws -> ModelGeometry {
        let ext = url.pathExtension.lowercased()
        guard extensions.contains(ext) else { throw AssetError.unsupportedFormat(ext) }
        let layout = MDLVertexDescriptor()
        layout.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition, format: .float3, offset: 0, bufferIndex: 0)
        layout.attributes[1] = MDLVertexAttribute(name: MDLVertexAttributeNormal, format: .float3, offset: 12, bufferIndex: 0)
        layout.layouts[0] = MDLVertexBufferLayout(stride: 24)
        // preserveTopology false asks Model I/O to triangulate quads and polygons.
        let asset = MDLAsset(url: url, vertexDescriptor: nil, bufferAllocator: nil,
                             preserveTopology: false, error: nil)
        var geometry = ModelGeometry(positions: [], normals: [], indices: [])
        for index in 0..<asset.count {
            try geometry.collect(asset.object(at: index), parent: matrix_identity_float4x4, layout: layout)
        }
        guard geometry.triangleCount > 0 else {
            throw AssetError.invalidMedia("\(url.lastPathComponent) has no triangles Model I/O can read.")
        }
        return geometry
    }

    private mutating func collect(_ object: MDLObject, parent: float4x4, layout: MDLVertexDescriptor) throws {
        let local = object.transform?.matrix ?? matrix_identity_float4x4
        let world = parent * local
        if let mesh = object as? MDLMesh {
            try append(mesh, transform: world, layout: layout)
        }
        for child in object.children.objects {
            try collect(child, parent: world, layout: layout)
        }
    }

    private mutating func append(_ mesh: MDLMesh, transform: float4x4, layout: MDLVertexDescriptor) throws {
        if mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal) == nil {
            mesh.addNormals(withAttributeNamed: MDLVertexAttributeNormal, creaseThreshold: 0.5)
        }
        mesh.vertexDescriptor = layout
        guard let positions = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3),
              let normals = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal, as: .float3)
        else { return }
        let base = UInt32(self.positions.count)
        let count = mesh.vertexCount
        let normalMatrix = simd_float3x3(SIMD3(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z),
                                         SIMD3(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z),
                                         SIMD3(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z))
            .inverse.transpose
        self.positions.reserveCapacity(self.positions.count + count)
        for vertex in 0..<count {
            let p = positions.dataStart.advanced(by: vertex * positions.stride).assumingMemoryBound(to: Float.self)
            let n = normals.dataStart.advanced(by: vertex * normals.stride).assumingMemoryBound(to: Float.self)
            let world = transform * SIMD4(p[0], p[1], p[2], 1)
            self.positions.append(SIMD3(world.x, world.y, world.z))
            let normal = normalMatrix * SIMD3(n[0], n[1], n[2])
            self.normals.append(simd_length(normal) > 0 ? simd_normalize(normal) : SIMD3(0, 0, 1))
        }
        for case let submesh as MDLSubmesh in mesh.submeshes ?? [] {
            guard submesh.geometryType == .triangles else { continue }
            let buffer = submesh.indexBuffer.map()
            let indexCount = submesh.indexCount
            guard (self.indices.count + indexCount) / 3 <= Self.maximumTriangles else {
                throw AssetError.invalidMedia(
                    "This model has more than \(Self.maximumTriangles / 1000)k triangles. Reduce it in your 3D app and import it again."
                )
            }
            self.indices.reserveCapacity(self.indices.count + indexCount)
            for i in 0..<indexCount {
                let value: UInt32
                switch submesh.indexType {
                case .uInt8: value = UInt32(buffer.bytes.load(fromByteOffset: i, as: UInt8.self))
                case .uInt16: value = UInt32(buffer.bytes.load(fromByteOffset: i * 2, as: UInt16.self))
                default: value = buffer.bytes.load(fromByteOffset: i * 4, as: UInt32.self)
                }
                guard value < count else { throw AssetError.invalidMedia("A model index points outside its mesh.") }
                self.indices.append(base + value)
            }
        }
    }

    /// A flat-shaded three-quarter view, drawn with Core Graphics so imports need no GPU.
    public func thumbnail(size: Int = 256) throws -> CGImage {
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: ImagePixels.colorSpace, bitmapInfo: ImagePixels.bitmapInfo) else {
            throw AssetError.invalidMedia("Model thumbnail could not be allocated.")
        }
        context.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))

        let yaw = simd_quatf(angle: -0.6, axis: SIMD3(0, 1, 0))
        let pitch = simd_quatf(angle: 0.35, axis: SIMD3(1, 0, 0))
        let view = pitch * yaw
        var low = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var high = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for index in indices {
            low = simd_min(low, positions[Int(index)])
            high = simd_max(high, positions[Int(index)])
        }
        let center = (low + high) / 2
        let radius = max(0.000001, simd_length(high - low) / 2)
        let scale = Float(size) * 0.44 / radius
        let light = simd_normalize(SIMD3<Float>(-0.4, 0.6, 0.7))

        // Draw at most ~60k triangles, far to near.
        let stride = max(1, triangleCount / 60_000)
        var faces: [(depth: Float, points: [CGPoint], shade: Float)] = []
        faces.reserveCapacity(triangleCount / stride)
        for triangle in Swift.stride(from: 0, to: triangleCount, by: stride) {
            let corners = (0..<3).map { view.act(positions[Int(indices[triangle * 3 + $0])] - center) }
            let normal = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
            guard simd_length(normal) > 0 else { continue }
            let facing = simd_normalize(normal)
            let shade = 0.25 + 0.75 * abs(simd_dot(facing, light))
            let points = corners.map {
                CGPoint(x: CGFloat(Float(size) / 2 + $0.x * scale), y: CGFloat(Float(size) / 2 + $0.y * scale))
            }
            faces.append((corners.map(\.z).reduce(0, +), points, shade))
        }
        faces.sort { $0.depth < $1.depth }
        for face in faces {
            let s = CGFloat(face.shade)
            context.setFillColor(CGColor(red: 0.55 * s + 0.1, green: 0.75 * s + 0.1, blue: 1.0 * s, alpha: 1))
            context.beginPath()
            context.addLines(between: face.points)
            context.closePath()
            context.fillPath()
        }
        guard let image = context.makeImage() else {
            throw AssetError.invalidMedia("Model thumbnail could not be drawn.")
        }
        return image
    }
}
