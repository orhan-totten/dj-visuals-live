import Metal
import OOCore
import simd

/// W5 or its integration adapter resolves IDs to prepared GPU meshes before the render loop.
public protocol ObjectMeshProvider {
    func objectMesh(for id: AssetID) -> ObjectMesh?
}

/// Immutable render data for one triangulated model. Prepare this on a loading queue.
/// Metal buffers are populated at construction and only bound for GPU reads thereafter.
public final class ObjectMesh: @unchecked Sendable {
    let vertices: any MTLBuffer
    let vertexCount: Int
    let dust: any MTLBuffer
    let dustCount: Int
    let voxels: any MTLBuffer
    let voxelCount: Int

    /// `dustSamples` is how many points the Dust look can draw; 3D text uses more so words stay readable.
    public init(device: any MTLDevice, positions: [SIMD3<Float>], indices: [UInt32],
                normals: [SIMD3<Float>]? = nil, dustSamples: Int = 7_500) throws {
        let geometry = try ObjectGeometry(positions: positions, indices: indices, normals: normals,
                                          dustSamples: dustSamples)
        vertices = try Self.upload(geometry.vertices, device: device)
        dust = try Self.upload(geometry.dust, device: device)
        voxels = try Self.upload(geometry.voxels, device: device)
        vertexCount = geometry.vertices.count
        dustCount = geometry.dust.count
        voxelCount = geometry.voxels.count
    }

    private static func upload<T: BitwiseCopyable>(_ values: [T], device: any MTLDevice)
        throws -> any MTLBuffer
    {
        try values.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress,
                  let buffer = device.makeBuffer(bytes: start, length: bytes.count, options: .storageModeShared)
            else { throw AssetSceneError.allocationFailed }
            return buffer
        }
    }

    static func fallback(device: any MTLDevice) throws -> ObjectMesh {
        // A lobed ring with a twisting cross-section and independent outward normals.
        let rings = 64
        let sides = 14
        var points: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        for ring in 0..<rings {
            let a = 2 * Float.pi * Float(ring) / Float(rings)
            for side in 0..<sides {
                let b = 2 * Float.pi * Float(side) / Float(sides) + a * 2
                let tube = 0.24 + 0.06 * cos(4 * a)
                let radius = 0.65 + tube * cos(b) + 0.035 * cos(7 * a)
                points.append(SIMD3(radius * cos(a), radius * sin(a), tube * sin(b) + 0.14 * sin(3 * a)))
                let i = UInt32(ring * sides + side)
                let j = UInt32(ring * sides + (side + 1) % sides)
                let k = UInt32(((ring + 1) % rings) * sides + side)
                let l = UInt32(((ring + 1) % rings) * sides + (side + 1) % sides)
                indices.append(contentsOf: [i, k, j, j, k, l])
            }
        }
        return try ObjectMesh(device: device, positions: points, indices: indices)
    }
}

struct ObjectGeometry {
    struct Vertex: BitwiseCopyable {
        let position: SIMD4<Float>
        let normal: SIMD4<Float>
        let center: SIMD4<Float>

        init(_ position: SIMD3<Float>, _ normal: SIMD3<Float>, _ center: SIMD3<Float>) {
            self.position = SIMD4(position, 0)
            self.normal = SIMD4(normal, 0)
            self.center = SIMD4(center, 0)
        }
    }

    private struct Triangle {
        let a: SIMD3<Float>
        let b: SIMD3<Float>
        let c: SIMD3<Float>
        let normal: SIMD3<Float>
        let area: Float
    }

    let vertices: [Vertex]
    let dust: [Vertex]
    let voxels: [SIMD4<Float>]

    static let defaultDustSamples = 7_500

    init(positions: [SIMD3<Float>], indices: [UInt32], normals: [SIMD3<Float>]? = nil,
         dustSamples: Int = defaultDustSamples) throws {
        guard !indices.isEmpty, indices.count.isMultiple(of: 3),
              indices.allSatisfy({ $0 < positions.count }),
              normals == nil || normals?.count == positions.count,
              positions.allSatisfy(Self.isFinite), normals?.allSatisfy(Self.isFinite) != false
        else { throw AssetSceneError.invalidMesh }

        var magnitudes = SIMD3<Float>.zero
        // Unused vertices must not change the apparent size or center of a model.
        for index in indices { magnitudes = simd_max(magnitudes, absComponents(positions[Int(index)])) }
        let magnitude = magnitudes.max()
        guard magnitude > 0 else { throw AssetSceneError.invalidMesh }
        let scaled = positions.map { $0 / magnitude }
        var low = SIMD3<Float>(repeating: 1)
        var high = SIMD3<Float>(repeating: -1)
        for index in indices {
            let position = scaled[Int(index)]
            low = simd_min(low, position)
            high = simd_max(high, position)
        }
        let origin = (low + high) * 0.5
        let radius = indices.lazy.map { simd_length(scaled[Int($0)] - origin) }.max() ?? 0
        guard radius > 0 else { throw AssetSceneError.invalidMesh }

        var vertices: [Vertex] = []
        vertices.reserveCapacity(indices.count)
        var triangles: [Triangle] = []
        var totalArea: Float = 0
        for offset in stride(from: 0, to: indices.count, by: 3) {
            let ia = Int(indices[offset]), ib = Int(indices[offset + 1]), ic = Int(indices[offset + 2])
            let a = (scaled[ia] - origin) / radius
            let b = (scaled[ib] - origin) / radius
            let c = (scaled[ic] - origin) / radius
            let cross = simd_cross(b - a, c - a)
            let area = simd_length(cross)
            guard area > 0.00000001 else { continue }
            let normal = cross / area
            let center = (a + b + c) / 3
            for (index, point) in [(ia, a), (ib, b), (ic, c)] {
                let smooth = normals.map { Self.unitNormal($0[index], fallback: normal) } ?? normal
                vertices.append(Vertex(point, smooth, center))
            }
            triangles.append(Triangle(a: a, b: b, c: c, normal: normal, area: area))
            totalArea += area
        }
        guard !triangles.isEmpty else { throw AssetSceneError.invalidMesh }
        self.vertices = vertices

        let sampleCount = min(250_000, max(500, dustSamples))
        var accumulated: Float = 0
        var dust: [Vertex] = []
        var occupied = Set<SIMD3<Int32>>()
        var voxels: [SIMD4<Float>] = []
        dust.reserveCapacity(sampleCount)

        // Allocate a fixed sample budget by surface area using a deterministic barycentric sequence.
        for (index, triangle) in triangles.enumerated() {
            accumulated += triangle.area
            let end = index == triangles.count - 1
                ? sampleCount
                : min(sampleCount, Int(accumulated / totalArea * Float(sampleCount)))
            while dust.count < end {
                let i = Double(dust.count + 1)
                let r = sqrt(Float((i * 0.61803398875).truncatingRemainder(dividingBy: 1)))
                let s = Float((i * 0.75487766625).truncatingRemainder(dividingBy: 1))
                let position = triangle.a * (1 - r) + triangle.b * (r * (1 - s)) + triangle.c * (r * s)
                dust.append(Vertex(position, triangle.normal, position))
                let grid = SIMD3<Int32>((position * 10).rounded(.down))
                if occupied.insert(grid).inserted {
                    voxels.append(SIMD4((SIMD3<Float>(grid) + 0.5) * 0.1, 0))
                }
            }
        }
        // Shuffle (deterministically) so any leading share of the points covers the whole model evenly:
        // the Dust look thins out by drawing fewer of them.
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in stride(from: dust.count - 1, to: 0, by: -1) {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            dust.swapAt(i, Int((state >> 33) % UInt64(i + 1)))
        }
        self.dust = dust
        self.voxels = voxels
    }

    private static func isFinite(_ v: SIMD3<Float>) -> Bool {
        v.x.isFinite && v.y.isFinite && v.z.isFinite
    }

    private static func unitNormal(_ v: SIMD3<Float>, fallback: SIMD3<Float>) -> SIMD3<Float> {
        let maximum = absComponents(v).max()
        return maximum > 0 ? simd_normalize(v / maximum) : fallback
    }
}

private func absComponents(_ v: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(abs(v.x), abs(v.y), abs(v.z))
}
