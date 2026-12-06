import AppKit
import SceneKit
import simd

// The cubes of the voxel figures (docs/specs/SPEC-companion-life.md §2): a part is cubes on a grid, filled by boxes,
// balls, rods and cylinders, and turned into one mesh of its outer faces — one draw call per part and material.

/// What a voxel is made of: a colour, the mood's light, or the eyes' light.
enum Paint: Equatable {
    case color(SIMD3<Float>)
    case glow
    case eye

    static func hex(_ hex: String) -> Paint {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0
        func linear(_ c: Int) -> Float { let s = Float(c) / 255; return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4) }
        return .color(SIMD3(linear(value >> 16 & 255), linear(value >> 8 & 255), linear(value & 255)))
    }
}

/// A part of a figure as cubes on a grid, `size` apart, in the body's coordinates. Shapes fill it; `geometry` turns it
/// into one mesh with only the outer faces, so a whole part is one draw call per material however many cubes it has.
struct VoxelGrid {
    let size: Double
    private(set) var cells: [SIMD3<Int32>: Paint] = [:]

    init(size: Double) { self.size = size }

    func index(_ value: Double) -> Int32 { Int32((value / size).rounded()) }
    func center(_ cell: SIMD3<Int32>) -> SIMD3<Double> { SIMD3<Double>(cell) * size }

    /// Fills every cell whose centre is inside the shape, within the box from `low` to `high`.
    mutating func fill(_ low: SIMD3<Double>, _ high: SIMD3<Double>, _ paint: Paint, inside: (SIMD3<Double>) -> Bool) {
        for x in index(low.x)...index(high.x) {
            for y in index(low.y)...index(high.y) {
                for z in index(low.z)...index(high.z) {
                    let cell = SIMD3<Int32>(x, y, z)
                    if inside(center(cell)) { cells[cell] = paint }
                }
            }
        }
    }

    /// Recolours cells already there where the test holds; the test also learns whether the cell is on the front.
    mutating func paint(_ paint: Paint, where test: (SIMD3<Double>, Bool) -> Bool) {
        let chosen = cells.keys.filter { test(center($0), front($0)) }
        for cell in chosen { cells[cell] = paint }
    }

    mutating func remove(where test: (SIMD3<Double>) -> Bool) {
        cells = cells.filter { !test(center($0.key)) }
    }

    func has(_ cell: SIMD3<Int32>) -> Bool { cells[cell] != nil }

    /// The cell is on the front: nothing in front of it.
    func front(_ cell: SIMD3<Int32>) -> Bool { !has(cell &+ SIMD3(0, 0, 1)) }

    // MARK: Shapes

    mutating func box(_ low: SIMD3<Double>, _ high: SIMD3<Double>, _ paint: Paint, round radius: Double = 0) {
        let slack = size * 0.01
        fill(low, high, paint) { p in
            let inner = simd_clamp(p, low + radius, high - radius)
            return simd_length(p - inner) <= radius + slack
        }
    }

    /// A ball, stretched. Coloured, it is shaded in four steps by its own roundness, light from the top left, as a
    /// pixel drawing is — otherwise from the front it reads flat.
    mutating func ellipsoid(_ c: SIMD3<Double>, _ r: SIMD3<Double>, _ paint: Paint, shaded: Bool = true) {
        let light = simd_normalize(SIMD3<Double>(-0.45, 0.75, 0.55))
        for x in index(c.x - r.x)...index(c.x + r.x) {
            for y in index(c.y - r.y)...index(c.y + r.y) {
                for z in index(c.z - r.z)...index(c.z + r.z) {
                    let cell = SIMD3<Int32>(x, y, z)
                    let p = center(cell)
                    guard simd_length_squared((p - c) / r) <= 1 else { continue }
                    guard shaded, case .color(let rgb) = paint else { cells[cell] = paint; continue }
                    let normal = simd_normalize((p - c) / (r * r))
                    let lit = max(0, simd_dot(normal, light))
                    let step = (lit * 4).rounded(.down) / 4
                    cells[cell] = .color(rgb * Float(0.62 + 0.38 * step))
                }
            }
        }
    }

    /// A rounded rectangle in x and y.
    static func roundRect(_ p: SIMD3<Double>, center: SIMD2<Double>, half: SIMD2<Double>, radius: Double) -> Bool {
        let d = simd_abs(SIMD2(p.x, p.y) - center) - (half - radius)
        return simd_length(simd_max(d, SIMD2(0, 0))) <= radius
    }

    /// A round rod between two points.
    mutating func rod(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ radius: Double, _ paint: Paint) {
        fill(simd_min(a, b) - radius, simd_max(a, b) + radius, paint) { p in
            let ab = b - a
            let t = simd_clamp(simd_dot(p - a, ab) / max(1e-9, simd_length_squared(ab)), 0, 1)
            return simd_length(p - (a + ab * t)) <= radius
        }
    }

    /// A cylinder round an axis (0 x, 1 y, 2 z) through `c`.
    mutating func cylinder(_ c: SIMD3<Double>, axis: Int, radius: Double, length: Double, _ paint: Paint) {
        var half = SIMD3<Double>(repeating: radius)
        half[axis] = length / 2
        fill(c - half, c + half, paint) { p in
            var d = p - c
            d[axis] = 0
            return simd_length(d) <= radius
        }
    }

    // MARK: Mesh

    /// One mesh of the outer faces; colours per face with a slight pixel shade; elements: colours, glow, eyes.
    func geometry(solid: SCNMaterial, glow: SCNMaterial, eye: SCNMaterial) -> SCNGeometry {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], colors: [SIMD4<Float>] = []
        var elements: [[UInt32]] = [[], [], []]
        let half = Float(size / 2)
        let faces: [(SIMD3<Int32>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3(1, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)),
            (SIMD3(-1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0)),
            (SIMD3(0, 1, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 0)),
            (SIMD3(0, -1, 0), SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)),
            (SIMD3(0, 0, 1), SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)),
            (SIMD3(0, 0, -1), SIMD3(0, 0, -1), SIMD3(0, 1, 0), SIMD3(1, 0, 0)),
        ]
        for (cell, paint) in cells {
            let center = SIMD3<Float>(center(cell))
            // A pixel's own shade, the same on all its faces.
            var hash = UInt32(bitPattern: cell.x &* 73856093 ^ cell.y &* 19349663 ^ cell.z &* 83492791)
            hash = hash &* 2654435761
            let shade = 1 + (Float(hash >> 28) / 15 - 0.5) * 0.09
            let rgb: SIMD3<Float>
            let element: Int
            switch paint {
            case .color(let c): rgb = c * shade; element = 0
            case .glow: rgb = SIMD3(repeating: 1); element = 1
            case .eye: rgb = SIMD3(repeating: 1); element = 2
            }
            for (step, normal, u, w) in faces where !has(cell &+ step) {
                let c = center + normal * half
                let base = UInt32(positions.count)
                for (a, b) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] as [(Float, Float)] {
                    positions.append(c + (u * a + w * b) * half)
                    normals.append(normal)
                    colors.append(SIMD4(rgb, 1))
                }
                elements[element] += [base, base + 1, base + 2, base, base + 2, base + 3]
            }
        }
        func source<T>(_ values: [T], _ semantic: SCNGeometrySource.Semantic, components: Int) -> SCNGeometrySource {
            let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
            return SCNGeometrySource(data: data, semantic: semantic, vectorCount: values.count, usesFloatComponents: true,
                                     componentsPerVector: components, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<T>.stride)
        }
        let used = [(elements[0], solid), (elements[1], glow), (elements[2], eye)].filter { !$0.0.isEmpty }
        let geometry = SCNGeometry(sources: [source(positions, .vertex, components: 3), source(normals, .normal, components: 3),
                                             source(colors, .color, components: 4)],
                                   elements: used.map { SCNGeometryElement(indices: $0.0, primitiveType: .triangles) })
        geometry.materials = used.map(\.1)
        return geometry
    }
}

/// A figure made of voxel parts.
@MainActor
class VoxelFigure: FigureModel {
    static let voxel = 0.022

    /// The colours come from the cubes; this only says how they shine.
    let solid: SCNMaterial = {
        let material = FigureModel.material("#ffffff", metal: 0, rough: 0.55)
        material.diffuse.contents = NSColor.white
        return material
    }()

    func grid() -> VoxelGrid { VoxelGrid(size: Self.voxel) }

    func put(_ grid: VoxelGrid, in parent: SCNNode, nudge: Double = 0) {
        let node = SCNNode(geometry: grid.geometry(solid: solid, glow: glow, eye: eyeLight))
        node.position = SCNVector3(0, 0, nudge)
        parent.addChildNode(node)
    }

    /// The eyes: the front cells of `face` where the test holds, as a part of their own just in front, so they can blink.
    func eyes(from face: VoxelGrid, in parent: SCNNode, where test: (SIMD3<Double>) -> Bool) {
        var eyeGrid = grid()
        let cells = face.cells.keys.filter { face.front($0) && test(face.center($0)) }
        for cell in cells {
            let p = face.center(cell)
            eyeGrid.fill(p, p, .eye) { _ in true }
        }
        put(eyeGrid, in: parent, nudge: 0.004)
    }
}
