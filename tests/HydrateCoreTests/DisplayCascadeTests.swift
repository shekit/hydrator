import CoreGraphics
import HydrateCore
import XCTest

final class DisplayCascadeTests: XCTestCase {
    func testSingleDisplayOrder() {
        let displays = [
            DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), isPrimary: true)
        ]
        let ordered = DisplayTopology.orderedDisplays(displays)
        XCTAssertEqual(ordered.map(\.descriptor.id), [1])
        XCTAssertEqual(ordered[0].orderIndex, 0)
        XCTAssertNil(ordered[0].linkedFromID)
    }

    func testHorizontalChainOrderFollowsLinkedNeighbors() {
        let left = DisplayDescriptor(id: 10, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true)
        let middle = DisplayDescriptor(id: 20, frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080), isPrimary: false)
        let right = DisplayDescriptor(id: 30, frame: CGRect(x: 3840, y: 0, width: 1920, height: 1080), isPrimary: false)

        let ordered = DisplayTopology.orderedDisplays([right, left, middle])
        XCTAssertEqual(ordered.map(\.descriptor.id), [10, 20, 30])
        XCTAssertEqual(ordered[1].linkedFromID, 10)
        XCTAssertEqual(ordered[1].entryEdge, .left)
        XCTAssertEqual(ordered[2].linkedFromID, 20)
        XCTAssertEqual(ordered[2].entryEdge, .left)
    }

    func testVerticalStackedDisplaysFillBottomThenTop() {
        let bottom = DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), isPrimary: true)
        let top = DisplayDescriptor(id: 2, frame: CGRect(x: -200, y: 982, width: 2560, height: 1440), isPrimary: false)

        let ordered = DisplayTopology.orderedDisplays([top, bottom])
        XCTAssertEqual(ordered.map(\.descriptor.id), [1, 2])
        XCTAssertEqual(ordered[1].entryEdge, .bottom)
    }

    func testLShapedThreeDisplaysFollowsAdjacencyNotID() {
        let bottom = DisplayDescriptor(id: 50, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isPrimary: true)
        let upper = DisplayDescriptor(id: 5, frame: CGRect(x: 0, y: 900, width: 1920, height: 1080), isPrimary: false)
        let upperRight = DisplayDescriptor(id: 1, frame: CGRect(x: 1920, y: 900, width: 1920, height: 1080), isPrimary: false)

        let ordered = DisplayTopology.orderedDisplays([upperRight, upper, bottom])
        XCTAssertEqual(ordered.map(\.descriptor.id), [50, 5, 1])
        XCTAssertEqual(ordered[1].linkedFromID, 50)
        XCTAssertEqual(ordered[2].linkedFromID, 5)
    }

    func testCascadeFillIsSequentialAndFastAndDrainReversesOrder() {
        let displays = [
            DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
            DisplayDescriptor(id: 2, frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080), isPrimary: false),
            DisplayDescriptor(id: 3, frame: CGRect(x: 3840, y: 0, width: 1920, height: 1080), isPrimary: false)
        ]
        let timeline = CascadeTimeline(displays: displays)
        let fillTotal = timeline.config.totalFillDuration(screenCount: 3)
        let drainTotal = timeline.config.totalDrainDuration(screenCount: 3)
        XCTAssertLessThanOrEqual(fillTotal, 3.8)
        XCTAssertLessThanOrEqual(drainTotal, 2.2)

        timeline.startFill()
        let early = timeline.advance(by: fillTotal * 0.25)
        XCTAssertGreaterThan(early[0].fillLevel, 0.2)
        XCTAssertEqual(early[2].fillLevel, 0.0, accuracy: 1e-6)

        let mid = timeline.advance(by: fillTotal * 0.35)
        XCTAssertGreaterThan(mid[0].fillLevel, mid[1].fillLevel)
        XCTAssertGreaterThan(mid[1].fillLevel, mid[2].fillLevel)

        let doneFill = timeline.advance(by: fillTotal * 0.5)
        XCTAssertEqual(timeline.phase, .holdingFull)
        XCTAssertTrue(doneFill.allSatisfy { abs($0.fillLevel - 1.0) < 1e-6 })

        timeline.startDrain()
        let earlyDrain = timeline.advance(by: drainTotal * 0.35)
        XCTAssertLessThan(earlyDrain[2].fillLevel, earlyDrain[0].fillLevel)

        let doneDrain = timeline.advance(by: drainTotal * 0.75)
        XCTAssertEqual(timeline.phase, .idle)
        XCTAssertTrue(doneDrain.allSatisfy { abs($0.fillLevel) < 1e-6 })
    }
}
