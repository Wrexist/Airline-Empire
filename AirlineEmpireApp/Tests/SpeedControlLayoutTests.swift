import XCTest
import SwiftUI
import UIKit
@testable import AirlineEmpire

/// The speed capsule must stay phone-wide at the largest text sizes
/// (audit DS-03). On the map it is `.fixedSize(horizontal: true)`, so it
/// cannot wrap or shrink: before the cap, AX3-AX5 ran it past the edge of a
/// 375-pt screen.
final class SpeedControlLayoutTests: XCTestCase {
    @MainActor
    private func fittingWidth(_ typeSize: DynamicTypeSize, controller: GameController) -> CGFloat {
        let host = UIHostingController(rootView: SpeedControl()
            .environment(controller)
            .environment(\.dynamicTypeSize, typeSize))
        return host.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 400)).width
    }

    @MainActor
    func testSpeedControlStopsGrowingAtTheFirstAccessibilitySize() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = GameController(savesDirectory: root)
        let standard = fittingWidth(.large, controller: controller)
        let capped = fittingWidth(.accessibility1, controller: controller)
        let largest = fittingWidth(.accessibility5, controller: controller)
        XCTAssertGreaterThan(standard, 0)
        XCTAssertEqual(largest, capped, accuracy: 0.5,
                       "SpeedControl grew past accessibility1: \(capped) pt -> \(largest) pt")
        // A 375-pt phone less the map chrome's 16-pt margins either side.
        XCTAssertLessThanOrEqual(largest, 375 - 32,
                                 "SpeedControl is \(largest) pt wide at AX5, wider than a 375-pt phone allows")
    }
}
