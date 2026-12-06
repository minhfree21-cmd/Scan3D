import Foundation
import RoomPlan
import simd

/// Đoạn thẳng trên mặt bằng (đơn vị mét). Trục: x sang phải, y = hướng z của ARKit (nhìn từ trên xuống).
struct PlanSegment {
    var a: SIMD2<Float>
    var b: SIMD2<Float>
    var length: Float { simd_distance(a, b) }
    var mid: SIMD2<Float> { (a + b) / 2 }
}

struct PlanObject {
    var corners: [SIMD2<Float>]
    var name: String
    var size: SIMD3<Float>   // x = dài, y = cao, z = sâu (mét)
}

struct RoomSummary {
    var walls: [PlanSegment] = []
    var doors: [PlanSegment] = []
    var windows: [PlanSegment] = []
    var openings: [PlanSegment] = []
    var objects: [PlanObject] = []
    var height: Float = 0
    var floorArea: Float = 0
    var minP = SIMD2<Float>(0, 0)
    var maxP = SIMD2<Float>(1, 1)
    var center: SIMD2<Float> { (minP + maxP) / 2 }

    init(room: CapturedRoom) {
        var walls = room.walls.map(Self.segment)
        var doors = room.doors.map(Self.segment)
        var windows = room.windows.map(Self.segment)
        var openings = room.openings.map(Self.segment)
        var objects = room.objects.map { o -> PlanObject in
            let t = o.transform
            let hx = o.dimensions.x / 2, hz = o.dimensions.z / 2
            let local: [SIMD4<Float>] = [
                SIMD4(-hx, 0, -hz, 1), SIMD4(hx, 0, -hz, 1),
                SIMD4(hx, 0, hz, 1), SIMD4(-hx, 0, hz, 1)
            ]
            let corners = local.map { p -> SIMD2<Float> in
                let w = t * p
                return SIMD2(w.x, w.z)
            }
            return PlanObject(corners: corners, name: Self.name(String(describing: o.category)), size: o.dimensions)
        }

        // Diện tích sàn
        var area: Float = 0
        for f in room.floors {
            let pts = f.polygonCorners.map { c -> SIMD2<Float> in
                let w = f.transform * SIMD4<Float>(c.x, c.y, c.z, 1)
                return SIMD2(w.x, w.z)
            }
            if pts.count >= 3 {
                var s: Float = 0
                for i in 0..<pts.count {
                    let p = pts[i], q = pts[(i + 1) % pts.count]
                    s += p.x * q.y - q.x * p.y
                }
                area += abs(s) / 2
            } else {
                area += f.dimensions.x * f.dimensions.y
            }
        }
        floorArea = area
        height = room.walls.map { $0.dimensions.y }.max() ?? 0

        // Xoay cho tường dài nhất nằm ngang
        if let longest = walls.max(by: { $0.length < $1.length }) {
            let d = longest.b - longest.a
            let ang = -atan2(d.y, d.x)
            let c = cos(ang), s = sin(ang)
            func rot(_ p: SIMD2<Float>) -> SIMD2<Float> { SIMD2(c * p.x - s * p.y, s * p.x + c * p.y) }
            func rotSeg(_ g: PlanSegment) -> PlanSegment { PlanSegment(a: rot(g.a), b: rot(g.b)) }
            walls = walls.map(rotSeg)
            doors = doors.map(rotSeg)
            windows = windows.map(rotSeg)
            openings = openings.map(rotSeg)
            objects = objects.map { var o = $0; o.corners = o.corners.map(rot); return o }
        }

        var all: [SIMD2<Float>] = walls.flatMap { [$0.a, $0.b] } + objects.flatMap { $0.corners }
        if all.isEmpty { all = [SIMD2(0, 0), SIMD2(1, 1)] }
        var mn = all[0], mx = all[0]
        for p in all { mn = simd_min(mn, p); mx = simd_max(mx, p) }

        self.walls = walls
        self.doors = doors
        self.windows = windows
        self.openings = openings
        self.objects = objects
        self.minP = mn
        self.maxP = mx
    }

    static func segment(_ s: CapturedRoom.Surface) -> PlanSegment {
        let t = s.transform
        let c = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let d = simd_normalize(SIMD3<Float>(t.columns.0.x, t.columns.0.y, t.columns.0.z))
        let h = s.dimensions.x / 2
        let p1 = c - d * h, p2 = c + d * h
        return PlanSegment(a: SIMD2(p1.x, p1.z), b: SIMD2(p2.x, p2.z))
    }

    static func name(_ raw: String) -> String {
        switch raw {
        case "storage": return "Tủ/kệ"
        case "refrigerator": return "Tủ lạnh"
        case "stove": return "Bếp"
        case "bed": return "Giường"
        case "sink": return "Bồn rửa"
        case "washerDryer": return "Máy giặt"
        case "toilet": return "Bồn cầu"
        case "bathtub": return "Bồn tắm"
        case "oven": return "Lò nướng"
        case "dishwasher": return "Máy rửa chén"
        case "table": return "Bàn"
        case "sofa": return "Sofa"
        case "chair": return "Ghế"
        case "fireplace": return "Lò sưởi"
        case "television": return "TV"
        case "stairs": return "Cầu thang"
        default: return raw
        }
    }

    /// Hướng pháp tuyến quay ra ngoài phòng của 1 đoạn (để đặt chữ kích thước).
    func outward(_ g: PlanSegment) -> SIMD2<Float> {
        let d = g.b - g.a
        var n = SIMD2<Float>(-d.y, d.x)
        let len = simd_length(n)
        if len < 1e-6 { return SIMD2(0, -1) }
        n /= len
        if simd_dot(n, g.mid - center) < 0 { n = -n }
        return n
    }
}
