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

/// A view that draws itself, as an app's own PIN pad or one key of it.
private final class DrawnView: UIView {
    override func draw(_ rect: CGRect) {}
}

/// A finger at a place of the test's choice.
private final class Finger: UITouch {
    var place = CGPoint.zero
    override func location(in view: UIView?) -> CGPoint { place }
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
        ReplayPrivacy.tapAllowed(read(maskText: true), x: x, y: y)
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

    func testAPrivateViewStaysPrivateWhenTheAppChangesItsIdentifierLater() {
        let area = label("Secret", CGRect(x: 0, y: 100, width: 100, height: 50))
        root.addSubview(area)
        Analytics.markPrivate(area)
        area.accessibilityIdentifier = "pin-cell-3"
        XCTAssertEqual(read().nodes.last?.kind, .grey)
        XCTAssertFalse(tapKept(50, 120))
    }

    func testPrivateWinsOverUnmaskOnAnyLevel() {
        let outer = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        let inner = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
        inner.addSubview(label("Diagnosis", CGRect(x: 0, y: 0, width: 300, height: 50)))
        outer.addSubview(inner)
        root.addSubview(outer)
        Analytics.unmask(outer)
        XCTAssertTrue(read().nodes.contains { $0.tx == "Diagnosis" })
        Analytics.markPrivate(inner)
        XCTAssertFalse(read().nodes.contains { $0.kind == .text })
        let again = UIView(frame: inner.frame)
        again.addSubview(label("Diagnosis", CGRect(x: 0, y: 0, width: 300, height: 50)))
        outer.addSubview(again)
        Analytics.unmask(again)
        Analytics.markPrivate(outer)
        XCTAssertFalse(read().nodes.contains { $0.kind == .text })
    }

    func testAPrivateViewInAParentWithoutASizeIsSeen() {
        let empty = UIView(frame: .zero)
        let area = UIView(frame: CGRect(x: 20, y: 100, width: 100, height: 100))
        empty.addSubview(area)
        root.addSubview(empty)
        Analytics.markPrivate(area)
        XCTAssertEqual(read().nodes.last, ReplayNode(kind: .grey, x: 20, y: 100, w: 100, h: 100))
    }

    /// The real watcher of touches: which window it reads, which place it reports, and when it reports nothing.
    func testTheTapWatcherReadsTheTouchedWindowWhenTheFingerGoesDown() {
        let watcher = TapObserver(target: nil, action: nil)
        window.addGestureRecognizer(watcher)
        var asked: [UIWindow?] = []
        var screen: ReplaySnapshot? = read()
        watcher.readScreen = { asked.append($0); return screen }
        var taps: [CGPoint] = []
        let before = ReplayCapture.onTap
        ReplayCapture.onTap = { x, y, _, _ in taps.append(CGPoint(x: x, y: y)) }
        defer { ReplayCapture.onTap = before }
        /// A finger from one place to another.
        func touch(_ from: CGPoint, _ to: CGPoint) {
            let finger = Finger()
            finger.place = from
            watcher.touchesBegan([finger], with: UIEvent())
            finger.place = to
            watcher.touchesEnded([finger], with: UIEvent())
            watcher.reset()
        }
        touch(CGPoint(x: 50, y: 60), CGPoint(x: 52, y: 61))
        XCTAssertEqual(taps, [CGPoint(x: 50, y: 60)])
        XCTAssertTrue(asked.count == 1 && asked[0] === window)
        touch(CGPoint(x: 50, y: 60), CGPoint(x: 50, y: 160)) // a drag
        screen = nil // nothing is being recorded, or another window is in front
        touch(CGPoint(x: 50, y: 60), CGPoint(x: 50, y: 60))
        XCTAssertEqual(taps.count, 1)
    }

    func testNoTapIsJudgedByAnotherWindowThanTheOneInFront() {
        XCTAssertNil(ReplayCapture.shared.screenForTap(in: nil))
        _ = ReplayCapture.shared.snapshot(maskText: true, outlines: false) // recording
        let behind = UIWindow(frame: window.frame)
        XCTAssertNil(ReplayCapture.shared.screenForTap(in: behind))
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
        let nodes = ReplayPrivacy.hideKeypads(read().nodes) ?? []
        XCTAssertEqual(nodes.filter { $0.kind == .text }.count, 1)
    }

    /// Puts the keys 1 to 9 and 0 of 80 x 80 made by `key` in `parent`, the first row at `top`.
    private func addPad(to parent: UIView, top: Int, key: () -> UIView) {
        for i in 0..<10 {
            let view = key()
            view.frame = CGRect(x: 45 + (i == 9 ? 1 : i % 3) * 110, y: top + i / 3 * 90, width: 80, height: 80)
            parent.addSubview(view)
        }
    }

    func testAPinPadScrolledPartlyOutOfViewKeepsNoTap() {
        // 25 points of the first row are above the edge of what scrolls: it shows 55 of 80.
        let area = UIView(frame: CGRect(x: 0, y: 200, width: 390, height: 600))
        area.clipsToBounds = true
        root.addSubview(area)
        addPad(to: area, top: -25) {
            let key = UIView()
            key.backgroundColor = .lightGray
            return key
        }
        for i in 0..<10 {
            XCTAssertFalse(tapKept(85 + Double(i == 9 ? 1 : i % 3) * 110, 225 + Double(i / 3) * 90), "\(i)")
        }
        XCTAssertEqual(ReplayPrivacy.hideKeypads(read().nodes)?.filter { $0.kind == .grey }.count, 1)
        XCTAssertTrue(tapKept(200, 40))
    }

    func testAPadThatTheAppDrawsItselfKeepsNoTap() {
        addPad(to: root, top: 400) { DrawnView() }
        XCTAssertFalse(tapKept(85, 440))
        XCTAssertFalse(tapKept(195, 710))
        XCTAssertTrue(tapKept(200, 100))
        XCTAssertFalse(read().nodes.contains { $0.kind == .grey || $0.w == 80 }) // nothing of it is sent
        root.subviews.forEach { $0.removeFromSuperview() }
        let pad = DrawnView(frame: CGRect(x: 0, y: 400, width: 390, height: 400))
        root.addSubview(pad)
        XCTAssertFalse(tapKept(195, 600))
        XCTAssertTrue(tapKept(195, 300))
        pad.addSubview(UIView(frame: pad.bounds)) // with something in it, it is a background
        XCTAssertTrue(tapKept(195, 600))
    }

    func testAnOrdinaryViewIsNotTakenForADrawing() {
        root.addSubview(UIView(frame: CGRect(x: 0, y: 100, width: 390, height: 300)))
        root.addSubview(UIProgressView(frame: CGRect(x: 0, y: 500, width: 390, height: 110)))
        XCTAssertTrue(read().unseen.isEmpty)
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
        XCTAssertEqual(screen.nodes, [ReplayNode(kind: .grey, x: 0, y: 0, w: 390, h: 844)])
    }
}
#endif
