import CoreGraphics
import Foundation

public enum EntryEdge: String, Equatable, Sendable {
    case bottom
    case left
    case right
    case top
}

public struct DisplayDescriptor: Equatable, Hashable, Sendable {
    public let id: UInt32
    public let frame: CGRect
    public let isPrimary: Bool
    public let scaleFactor: CGFloat

    public init(id: UInt32, frame: CGRect, isPrimary: Bool = false, scaleFactor: CGFloat = 2.0) {
        self.id = id
        self.frame = frame
        self.isPrimary = isPrimary
        self.scaleFactor = scaleFactor
    }
}

public struct OrderedDisplay: Equatable, Sendable {
    public let descriptor: DisplayDescriptor
    public let orderIndex: Int
    public let linkedFromID: UInt32?
    public let entryEdge: EntryEdge
}

public enum DisplayTopology {
    private static let edgeTolerance: CGFloat = 12.0

    public static func orderedDisplays(_ displays: [DisplayDescriptor]) -> [OrderedDisplay] {
        guard !displays.isEmpty else { return [] }
        let start = primaryOrLowestLeft(displays)
        var visited: Set<UInt32> = [start.id]
        var result: [OrderedDisplay] = [
            OrderedDisplay(descriptor: start, orderIndex: 0, linkedFromID: nil, entryEdge: .bottom)
        ]

        var frontier: [DisplayDescriptor] = [start]
        while visited.count < displays.count {
            var nextFrontier: [DisplayDescriptor] = []
            for current in frontier {
                let neighbors = displays
                    .filter { !visited.contains($0.id) }
                    .compactMap { candidate -> (DisplayDescriptor, EntryEdge, Int, CGFloat)? in
                        guard let edge = sharedEdge(from: current.frame, to: candidate.frame) else {
                            return nil
                        }
                        return (candidate, edge, edgePriority(edge), centerDistance(current.frame, candidate.frame))
                    }
                    .sorted { lhs, rhs in
                        if lhs.2 != rhs.2 { return lhs.2 < rhs.2 }
                        if abs(lhs.3 - rhs.3) > 1.0 { return lhs.3 < rhs.3 }
                        return lhs.0.id < rhs.0.id
                    }

                for (neighbor, edge, _, _) in neighbors where !visited.contains(neighbor.id) {
                    visited.insert(neighbor.id)
                    result.append(
                        OrderedDisplay(
                            descriptor: neighbor,
                            orderIndex: result.count,
                            linkedFromID: current.id,
                            entryEdge: edge
                        )
                    )
                    nextFrontier.append(neighbor)
                }
            }

            if nextFrontier.isEmpty {
                let remaining = displays
                    .filter { !visited.contains($0.id) }
                    .sorted { lhs, rhs in
                        let lastFrame = result.last!.descriptor.frame
                        let dL = centerDistance(lastFrame, lhs.frame)
                        let dR = centerDistance(lastFrame, rhs.frame)
                        if abs(dL - dR) > 1.0 { return dL < dR }
                        return lhs.id < rhs.id
                    }
                if let closest = remaining.first {
                    visited.insert(closest.id)
                    result.append(
                        OrderedDisplay(
                            descriptor: closest,
                            orderIndex: result.count,
                            linkedFromID: nil,
                            entryEdge: .bottom
                        )
                    )
                    nextFrontier.append(closest)
                }
            }
            frontier = nextFrontier
        }

        return result
    }

    public static func areLinked(_ a: CGRect, _ b: CGRect) -> Bool {
        sharedEdge(from: a, to: b) != nil
    }

    private static func primaryOrLowestLeft(_ displays: [DisplayDescriptor]) -> DisplayDescriptor {
        if let primary = displays.first(where: { $0.isPrimary }) {
            return primary
        }
        return displays.min { lhs, rhs in
            if abs(lhs.frame.minY - rhs.frame.minY) > edgeTolerance {
                return lhs.frame.minY < rhs.frame.minY
            }
            if abs(lhs.frame.minX - rhs.frame.minX) > edgeTolerance {
                return lhs.frame.minX < rhs.frame.minX
            }
            return lhs.id < rhs.id
        }!
    }

    private static func sharedEdge(from source: CGRect, to target: CGRect) -> EntryEdge? {
        let xOverlap = min(source.maxX, target.maxX) - max(source.minX, target.minX)
        let yOverlap = min(source.maxY, target.maxY) - max(source.minY, target.minY)

        if xOverlap > 0 {
            if abs(source.maxY - target.minY) <= edgeTolerance { return .bottom }
            if abs(source.minY - target.maxY) <= edgeTolerance { return .top }
        }
        if yOverlap > 0 {
            if abs(source.maxX - target.minX) <= edgeTolerance { return .left }
            if abs(source.minX - target.maxX) <= edgeTolerance { return .right }
        }
        return nil
    }

    private static func edgePriority(_ edge: EntryEdge) -> Int {
        switch edge {
        case .bottom: return 0
        case .left: return 1
        case .right: return 2
        case .top: return 3
        }
    }

    private static func centerDistance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let dx = a.midX - b.midX
        let dy = a.midY - b.midY
        return hypot(dx, dy)
    }
}
