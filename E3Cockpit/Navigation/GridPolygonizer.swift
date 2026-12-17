import Foundation

struct GridCell: Hashable, Comparable {
    let x, y: Int

    func shifted(_ dx: Int, _ dy: Int) -> Self { Self(x: x + dx, y: y + dy) }

    static func < (lhs: Self, rhs: Self) -> Bool { (lhs.x, lhs.y) < (rhs.x, rhs.y) }
}

struct GridPolygonizer {
    private(set) var cells: Set<GridCell>

    init(cells: Set<GridCell> = []) { self.cells = cells }

    mutating func mark(_ a: GeoCoordinate, _ b: GeoCoordinate, from: Double, to: Double) throws {
        let start = try UTM14Grid.project(a)
        let end = try UTM14Grid.project(b)
        let dx = end.x - start.x
        let dy = end.y - start.y
        var horizontal = GridCrossings(origin: start.x, delta: dx, from: from)
        var vertical = GridCrossings(origin: start.y, delta: dy, from: from)
        var previous = from
        mark(x: start.x + from * dx, y: start.y + from * dy)
        while previous < to {
            try Task.checkCancellation()
            let next = min(horizontal.next, vertical.next, to)
            let middle = (previous + next) / 2
            mark(x: start.x + middle * dx, y: start.y + middle * dy)
            mark(x: start.x + next * dx, y: start.y + next * dy)
            if horizontal.next == next { horizontal.advance() }
            if vertical.next == next { vertical.advance() }
            previous = next
        }
    }

    private mutating func mark(x: Double, y: Double) {
        func indices(_ value: Double) -> ClosedRange<Int> {
            let gridTolerance = 1e-8
            if abs(value - value.rounded()) <= gridTolerance {
                let boundary = Int(value.rounded())
                return (boundary - 1)...boundary
            }
            let cell = Int(floor(value))
            return cell...cell
        }
        for column in indices(x) {
            for row in indices(y) { cells.insert(GridCell(x: column, y: row)) }
        }
    }

    func polygons() throws -> [PathPolygon] {
        var edges = Set<Edge>()
        for cell in cells {
            try Task.checkCancellation()
            let east = cell.shifted(1, 0)
            let north = cell.shifted(0, 1)
            let corner = cell.shifted(1, 1)
            if !cells.contains(cell.shifted(0, -1)) { edges.insert(Edge(start: cell, end: east)) }
            if !cells.contains(east) { edges.insert(Edge(start: east, end: corner)) }
            if !cells.contains(north) { edges.insert(Edge(start: corner, end: north)) }
            if !cells.contains(cell.shifted(-1, 0)) { edges.insert(Edge(start: north, end: cell)) }
        }
        var rings: [Ring] = []
        for seed in edges.sorted() where edges.contains(seed) {
            var path: [Edge] = []
            var edge = seed
            repeat {
                try Task.checkCancellation()
                guard edges.remove(edge) != nil else { throw NavigationFailure.malformed }
                path.append(edge)
                let exits = edge.exits
                guard let next = exits.first(where: { $0 == seed || edges.contains($0) }) else {
                    throw NavigationFailure.malformed
                }
                edge = next
            } while edge != seed
            rings.append(Ring(edges: path))
        }
        return try Self.group(rings)
    }

    private static func group(_ rings: [Ring]) throws -> [PathPolygon] {
        var rows: [Int: [Crossing]] = [:]
        for (index, ring) in rings.enumerated() {
            try Task.checkCancellation()
            if ring.shell {
                for edge in ring.edges where edge.start.x == edge.end.x {
                    let row = min(edge.start.y, edge.end.y)
                    rows[row, default: []].append(Crossing(x: edge.start.x, ring: index,
                                                           enters: edge.end.y < edge.start.y, hole: false))
                }
            } else if let edge = ring.edges.filter({ $0.end.y > $0.start.y }).min() {
                rows[edge.start.y, default: []].append(Crossing(x: edge.start.x, ring: index,
                                                               enters: false, hole: true))
            }
        }
        var holes: [Int: [Int]] = [:]
        for crossings in rows.values {
            try Task.checkCancellation()
            var stack: [Int] = []
            for crossing in crossings.sorted(by: { $0.x < $1.x }) {
                if crossing.hole {
                    guard let owner = stack.last else { throw NavigationFailure.malformed }
                    holes[owner, default: []].append(crossing.ring)
                } else if crossing.enters {
                    stack.append(crossing.ring)
                } else {
                    guard stack.popLast() == crossing.ring else { throw NavigationFailure.malformed }
                }
            }
        }
        return rings.indices.filter { rings[$0].shell }.map { index in
            PathPolygon(shell: rings[index].coordinates, holes: holes[index, default: []].sorted().map { rings[$0].coordinates })
        }
    }

    private struct Crossing {
        let x, ring: Int
        let enters, hole: Bool
    }

    private struct Edge: Hashable, Comparable {
        let start, end: GridCell

        var dx: Int { end.x - start.x }
        var dy: Int { end.y - start.y }

        var exits: [Self] {
            [end.shifted(-dy, dx), end.shifted(dx, dy), end.shifted(dy, -dx)].map {
                Edge(start: end, end: $0)
            }
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.start, lhs.end) < (rhs.start, rhs.end)
        }
    }

    private struct Ring {
        let edges: [Edge]

        var shell: Bool {
            edges.reduce(0) { $0 + $1.start.x * $1.dy - $1.start.y * $1.dx } > 0
        }

        var coordinates: [GeoCoordinate] {
            var corners: [GridCell] = []
            for index in edges.indices {
                let previous = edges[(index + edges.count - 1) % edges.count]
                let current = edges[index]
                if previous.dx != current.dx || previous.dy != current.dy { corners.append(current.start) }
            }
            if let first = corners.first { corners.append(first) }
            return corners.map { UTM14Grid.coordinate(x: $0.x, y: $0.y) }
        }
    }
}

private struct GridCrossings {
    let origin, delta, step: Double
    var boundary: Double
    var next: Double { delta == 0 ? .infinity : (boundary - origin) / delta }

    init(origin: Double, delta: Double, from: Double) {
        self.origin = origin
        self.delta = delta
        step = delta > 0 ? 1 : -1
        let start = origin + from * delta
        boundary = delta > 0 ? floor(start) + 1 : ceil(start) - 1
        if next <= from { advance() }
    }

    mutating func advance() { boundary += step }
}
