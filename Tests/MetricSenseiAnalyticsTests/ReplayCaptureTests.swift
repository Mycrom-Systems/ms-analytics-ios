// Tests for the screen walk (ReplayCapture.swift) on real UIKit and SwiftUI views in a window of the test's own. iOS
// only: they run in an iPhone simulator (README, Developing); `swift test` on a Mac leaves them out.

#if canImport(UIKit) && os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import MetricSenseiAnalytics

/// A PIN pad drawn with SwiftUI.
private struct SwiftUIPad: View {
    var body: some View {
        VStack {
            ForEach(0..<3) { row in
                HStack { ForEach(1..<4) { column in Button("\(row * 3 + column)") {}.frame(width: 80, height: 80) } }
            }
            Button("0") {}.frame(width: 80, height: 80)
        }
    }
}

final class ReplayCaptureTests: XCTestCase {
    private var window: UIWindow!

    override func setUp() {
        super.setUp()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.backgroundColor = .white
        window.rootViewController = UIViewController()
        window.isHidden = false
    }

    override func tearDown() {
        window.isHidden = true
        window = nil
        super.tearDown()
    }

    /// The view everything is added to.
    private var root: UIView { window.rootViewController!.view }

    /// A label showing `text` at `frame`.
    private func label(_ text: String, _ frame: CGRect) -> UILabel {
        let l = UILabel(frame: frame)
        l.text = text
        return l
    }

    /// What the window shows, laid out first.
    private func read(maskText: Bool = false) -> ReplaySnapshot {
        window.layoutIfNeeded()
        return ReplayCapture.shared.read(window: window, maskText: maskText)
    }

    /// True when a tap at (x, y) on the window's screen would be recorded.
    private func tapKept(_ x: Double, _ y: Double) -> Bool {
        let screen = read(maskText: true)
        return screen.whole && ReplayPrivacy.tapAllowed(ReplayPrivacy.hideKeypads(screen.nodes), x: x, y: y)
    }

    func testAPrivateViewIsOneGreyBoxCoveringWhatSticksOutOfItEvenWhenUnmasked() {
        let area = UIView(frame: CGRect(x: 20, y: 100, width: 100, height: 50))
        area.addSubview(label("Diagnosis", CGRect(x: 0, y: 0, width: 100, height: 20)))
        area.addSubview(label("Sticks out", CGRect(x: 50, y: 40, width: 100, height: 30)))
        root.addSubview(area)
        Analytics.unmask(area)
        XCTAssertTrue(read().nodes.contains { $0.tx == "Diagnosis" })
        Analytics.markPrivate(area)
        let nodes = read().nodes
        XCTAssertFalse(nodes.contains { $0.kind == .text })
        XCTAssertEqual(nodes.filter { $0.kind == .grey }, [ReplayNode(kind: .grey, x: 20, y: 100, w: 150, h: 70)])
        XCTAssertFalse(tapKept(160, 160))
        XCTAssertTrue(tapKept(300, 160))
    }

    func testAViewWithItsOwnIdentifierKeepsItWhenMarkedPrivate() {
        let area = label("Secret", CGRect(x: 0, y: 100, width: 100, height: 50))
        area.accessibilityIdentifier = "checkout-pin"
        root.addSubview(area)
        Analytics.markPrivate(area)
        XCTAssertEqual(area.accessibilityIdentifier, "checkout-pin")
        XCTAssertEqual(read().nodes.last?.kind, .grey)
    }

    func testAPinPadOfButtonsIsHiddenWithItsZeroAndTheRestOfTheScreenStays() {
        for i in 0..<10 {
            let button = UIButton(type: .system)
            button.setTitle("\((i + 1) % 10)", for: .normal)
            let column = i == 9 ? 1 : i % 3
            button.frame = CGRect(x: 45 + column * 110, y: 400 + i / 3 * 90, width: 80, height: 80)
            root.addSubview(button)
        }
        root.addSubview(label("Enter your PIN", CGRect(x: 100, y: 200, width: 200, height: 30)))
        XCTAssertFalse(tapKept(85, 440))
        XCTAssertFalse(tapKept(195, 710))
        XCTAssertTrue(tapKept(200, 210))
        let nodes = ReplayPrivacy.hideKeypads(read().nodes)
        XCTAssertEqual(nodes.filter { $0.kind == .text }.count, 1)
    }

    func testASwiftUIPinPadIsGreySoNoTapOnItIsKept() {
        let host = UIHostingController(rootView: SwiftUIPad())
        window.rootViewController!.addChild(host)
        host.view.frame = CGRect(x: 0, y: 400, width: 390, height: 440)
        root.addSubview(host.view)
        XCTAssertFalse(tapKept(195, 500))
        XCTAssertTrue(tapKept(195, 100))
    }

    func testTypedTextIsNeverReadWhateverTheMarker() {
        let field = UITextField(frame: CGRect(x: 20, y: 100, width: 300, height: 40))
        field.text = "4111 1111"
        field.placeholder = "Card number"
        root.addSubview(field)
        Analytics.unmask(field)
        let nodes = read().nodes
        XCTAssertEqual(nodes.filter { $0.kind == .input }.count, 1)
        XCTAssertTrue(nodes.allSatisfy { $0.tx == nil })
    }

    func testAScreenWithTooManyViewsIsGreyAndKeepsNoTap() {
        var parent = root
        for _ in 0..<60 {
            let next = UIView(frame: root.bounds)
            for _ in 0..<100 { next.addSubview(UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))) }
            parent.addSubview(next)
            parent = next
        }
        let screen = read()
        XCTAssertFalse(screen.whole)
        XCTAssertEqual(screen.nodes.last?.kind, .grey)
        XCTAssertEqual(screen.nodes.last?.h, 844)
    }
}
#endif
