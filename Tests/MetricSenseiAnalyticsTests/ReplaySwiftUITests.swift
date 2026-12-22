// Tests for the outlines of SwiftUI screens (ReplaySwiftUI.swift) on real SwiftUI views: that no word leaves the phone
// unless the app wrote it for replay, that typed text never shows in any way, and which taps are kept. iOS only: they
// run in an iPhone simulator (README, Developing), on every iOS version the runner has.

#if canImport(UIKit) && os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import MetricSenseiAnalytics

/// Three fields holding `value`, all under one heading.
private struct Fields: View {
    @State var value: String
    var body: some View {
        VStack {
            TextField("Card number", text: $value).frame(height: 40)
            SecureField("Code", text: $value).frame(height: 40)
            TextEditor(text: $value).frame(height: 80)
        }.padding()
    }
}

/// A UIKit view the app marked private.
private struct MaskedView: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        ReplayCapture.markPrivate(view)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// A PIN pad that is one control of the app's own.
private struct ControlPad: UIViewRepresentable {
    func makeUIView(context: Context) -> UIControl { UIControl() }
    func updateUIView(_ view: UIControl, context: Context) {}
}

/// A PIN pad; `filled` keys have a round background, others are only a digit.
private struct Pad: View {
    var filled: Bool
    var body: some View {
        VStack(spacing: 10) {
            ForEach(0..<4) { row in
                HStack(spacing: 10) {
                    ForEach(1..<4) { column in
                        Button {} label: {
                            Text(row == 3 ? (column == 2 ? "0" : " ") : "\(row * 3 + column)").font(.title)
                                .frame(width: 70, height: 70)
                                .background(Circle().fill(Color.gray.opacity(filled ? 0.2 : 0)))
                        }
                    }
                }
            }
        }
    }
}

/// A key the app draws in UIKit, shown in SwiftUI.
private struct DrawnKey: UIViewRepresentable {
    /// Draws the key.
    final class Drawing: UIView {
        override func draw(_ rect: CGRect) { UIBezierPath(ovalIn: bounds).fill() }
    }
    func makeUIView(context: Context) -> Drawing { Drawing() }
    func updateUIView(_ view: Drawing, context: Context) {}
}

/// A form the app wrote in UIKit, shown in SwiftUI: a label marked safe and a field.
private struct UIKitForm: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let form = UIView()
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 200, height: 20))
        label.text = "Jane Doe"
        Analytics.unmask(label)
        let field = UITextField(frame: CGRect(x: 0, y: 30, width: 200, height: 40))
        field.text = "4111 1111"
        form.addSubview(label)
        form.addSubview(field)
        return form
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// A SwiftUI screen placed in another by UIKit.
private struct Nested: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        UIHostingController(rootView: VStack { Text("Inner"); UIKitForm().frame(width: 200, height: 80) }).view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

final class ReplaySwiftUITests: XCTestCase {
    private var window: UIWindow!

    override func setUp() {
        super.setUp()
        // These tests aren't about time (a simulator's first walk is slow).
        ReplayCapture.outlineClock = { 0 }
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.backgroundColor = .white
    }

    override func tearDown() {
        ReplayCapture.outlineClock = CACurrentMediaTime
        window.isHidden = true
        window = nil
        super.tearDown()
    }

    /// Shows `view` on the whole window and returns what replay reads.
    @discardableResult
    private func read<V: View>(_ view: V, maskText: Bool = false) -> ReplaySnapshot {
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        window.layoutIfNeeded()
        settle()
        return again(maskText: maskText)
    }

    /// Lets SwiftUI draw.
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        CATransaction.flush()
    }

    /// What replay reads of the screen already shown.
    private func again(maskText: Bool = false, outlines: Bool = true) -> ReplaySnapshot {
        ReplayCapture.shared.read(window: window, maskText: maskText, outlines: outlines)
    }

    /// The nodes of the screen's one outline.
    private func inside(_ screen: ReplaySnapshot) -> [ReplayNode] { screen.outlines.first?.nodes ?? [] }

    /// True when a tap in the middle of `n` would be kept.
    private func keepsTap(_ screen: ReplaySnapshot, _ n: ReplayNode) -> Bool {
        ReplayPrivacy.tapAllowed(screen, x: n.x + n.w / 2, y: n.y + n.h / 2)
    }

    /// The first view of type `T` in the window.
    private func find<T: UIView>(_ type: T.Type, in view: UIView? = nil) -> T? {
        let view: UIView = view ?? window
        if let found = view as? T { return found }
        for sub in view.subviews { if let found = find(type, in: sub) { return found } }
        return nil
    }

    func testTextsAndButtonsAreBarsWithoutWords() {
        let screen = read(VStack(alignment: .leading, spacing: 20) {
            Text("Jane Doe")
            Text("Hello \(Text("Jane").bold())").foregroundColor(.red)
            Button("Call Jane") {}.buttonStyle(.borderedProminent)
        })
        XCTAssertEqual(screen.outlines.count, 1)
        let nodes = inside(screen)
        XCTAssertEqual(nodes.filter { $0.kind == .text }.count, 3, "\(nodes)")
        XCTAssertTrue(nodes.contains { $0.kind == .box && $0.bg != nil })
        XCTAssertTrue(nodes.allSatisfy { $0.tx == nil })
        for bar in nodes where bar.kind == .text {
            XCTAssertEqual(bar.w.truncatingRemainder(dividingBy: 16), 0)
            XCTAssertTrue(keepsTap(screen, bar))
        }
    }

    func testABarsEndsDontGiveTheTextsWidthAway() {
        let screen = read(VStack(alignment: .trailing, spacing: 20) {
            ForEach(["$1", "$12.50", "$123,456.78"], id: \.self) { Text($0) }
        }.frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 21))
        let bars = inside(screen).filter { $0.kind == .text }
        XCTAssertEqual(bars.count, 3)
        for bar in bars {
            XCTAssertEqual(bar.x.truncatingRemainder(dividingBy: 16), 0)
            XCTAssertEqual((bar.x + bar.w).truncatingRemainder(dividingBy: 16), 0)
        }
    }

    func testLargeTextsAndButtonsDontGiveTheirWidthAway() {
        let screen = read(VStack(spacing: 20) {
            Text("$1,234").font(.system(size: 50))
            Button("$1,234.56") {}.buttonStyle(.borderedProminent)
            Text("$1,234.56").msPrivate()
        })
        XCTAssertGreaterThanOrEqual(inside(screen).count, 4)
        XCTAssertEqual(inside(screen).filter { $0.kind == .grey }.count, 1)
        // An area no wider than its text doesn't tell either.
        let small = UIHostingController(rootView: Text("$1,234.56"))
        let holder = UIViewController()
        holder.addChild(small)
        holder.view.addSubview(small.view)
        small.view.frame = CGRect(x: 21, y: 300, width: 83, height: 40)
        window.rootViewController = holder
        settle()
        let area = again()
        XCTAssertEqual(area.outlines.count, 1)
        for n in inside(screen) + inside(area) + area.nodes.filter({ $0.y == 300 }) {
            XCTAssertEqual(n.x.truncatingRemainder(dividingBy: 16), 0, "\(n)")
            XCTAssertEqual((n.x + n.w).truncatingRemainder(dividingBy: 16), 0, "\(n)")
        }
    }

    func testAFieldThatGrowsWithWhatIsTypedLooksTheSame() {
        /// The field's box as it is sent when it holds `value`.
        func field(_ value: String) -> [ReplayNode] {
            inside(read(TextField("0", text: .constant(value)).fixedSize())).filter { $0.kind == .input }.map { $0.sent }
        }
        XCTAssertEqual(field("1").count, 1)
        XCTAssertEqual(field("1"), field("1234567890123"))
    }

    func testWordsShowOnlyWhereTheAppWroteThemAndNeverWhenTheSiteHidesText() {
        let view = VStack(spacing: 40) { Text("Your basket").msUnmask("Your basket"); Text("Jane Doe") }
        XCTAssertEqual(inside(read(view)).filter { $0.kind == .text }.map { $0.tx }, [nil, "Your basket"])
        let hidden = again(maskText: true)
        XCTAssertEqual(inside(hidden).filter { $0.kind == .text }.count, 2)
        XCTAssertTrue(hidden.nodes.allSatisfy { $0.tx == nil })
    }

    func testAFieldLooksTheSameEmptyAndFullAndWithTheCaretAndASelectionInIt() {
        let empty = inside(read(Fields(value: "").msUnmask("Card")))
        let full = inside(read(Fields(value: "4111 1111")))
        let kinds: [ReplayNodeKind] = [.input, .secure, .input]
        XCTAssertEqual(empty.filter { $0.kind != .box && $0.kind != .text }.map { $0.kind }, kinds)
        XCTAssertEqual(full.filter { $0.kind != .box }.map { $0.kind }, kinds, "\(full)")
        XCTAssertEqual(
            empty.filter { $0.kind == .input || $0.kind == .secure }.map { $0.sent },
            full.filter { $0.kind != .box }.map { $0.sent },
            "\((empty + full).map { "\($0.kind) \($0.x) \($0.y) \($0.w) \($0.h)" })")
        window.makeKeyAndVisible()
        let editor = find(UITextView.self)
        editor?.becomeFirstResponder()
        editor?.selectedRange = NSRange(location: 1, length: 4)
        settle()
        let selected = inside(again())
        XCTAssertFalse(selected.contains { $0.kind == .text || $0.kind == .image }, "\(selected)")
        editor?.resignFirstResponder()
        let line = find(UITextField.self)
        line?.becomeFirstResponder()
        line?.selectAll(nil)
        settle()
        let marked = inside(again())
        XCTAssertFalse(marked.contains { $0.kind == .text || $0.kind == .image }, "\(marked)")
        line?.resignFirstResponder()
    }

    func testAPrivatePlaceIsOneGreyBoxAndKeepsNoTap() {
        let screen = read(VStack(spacing: 60) {
            VStack {
                Text("Diagnosis").msUnmask("Diagnosis")
                TextField("Notes", text: .constant("x"))
                Button("Yes") {}.buttonStyle(.borderedProminent)
            }.frame(width: 300, height: 200).msPrivate()
            Text("Next")
        })
        let nodes = inside(screen)
        XCTAssertEqual(nodes.filter { $0.kind != .box }.map { $0.kind }, [.text, .grey], "\(nodes)")
        let grey = nodes.last!
        XCTAssertEqual([grey.real[2], grey.h], [300, 200])
        XCTAssertFalse(keepsTap(screen, grey))
        XCTAssertTrue(keepsTap(screen, nodes.first { $0.kind == .text }!))
        XCTAssertTrue(nodes.allSatisfy { $0.tx == nil })
    }

    func testAPrivateViewsOwnColourIsNeverSent() {
        /// The outline of a card with an answer whose background says what was chosen.
        func shown(_ chosen: Bool) -> [ReplayNode] {
            inside(read(VStack(spacing: 30) {
                Text("Do you smoke?")
                Text("Yes").frame(width: 200, height: 60).background(chosen ? Color.green : Color.white).msPrivate()
            }.padding(30).background(Color.orange)))
        }
        XCTAssertEqual(shown(true), shown(false))
        // The card is behind the answer, so it isn't shown: its box can't be told from the answer's own background.
        XCTAssertEqual(shown(true).filter { $0.kind == .box }.count, 0, "\(shown(true))")
        // Alone at the top its colour reaches under the status bar, so its box is bigger than the view.
        func top(_ chosen: Bool) -> [ReplayNode] {
            inside(read(VStack {
                Text("Yes").frame(maxWidth: .infinity).padding().background(chosen ? Color.green : Color.red).msPrivate()
                Spacer()
            }))
        }
        XCTAssertEqual(top(true), top(false))
    }

    func testAPrivateRowScrolledPartlyAwayDoesntShowItsColour() {
        /// A header, and a private row of which only the lower half shows under it.
        func shown(_ chosen: Bool) -> [ReplayNode] {
            inside(read(VStack(spacing: 0) {
                Text("Header").frame(width: 390, height: 60)
                VStack(spacing: 0) {
                    Text("Yes").frame(width: 390, height: 80).background(chosen ? Color.green : Color.red).msPrivate()
                    Text("Next").frame(height: 60)
                }.offset(y: -40).frame(width: 390, height: 300, alignment: .top).clipped()
                Spacer(minLength: 0)
            }))
        }
        XCTAssertEqual(shown(true), shown(false))
        XCTAssertEqual(shown(true).filter { $0.kind == .grey }.map { $0.h }, [40])
        XCTAssertEqual(shown(true).filter { $0.kind == .text }.count, 2, "\(shown(true))")
    }

    func testAPrivateMarkAroundTabsAListOrANavigationViewHidesAllOfIt() {
        /// The views; `colour` is behind what is private.
        func views(_ colour: Color) -> [AnyView] {
            [
                AnyView(TabView { Text("Jane").background(colour).tabItem { Text("Home") } }),
                AnyView(List(0..<20) { Text("Row \($0)").background(colour).listRowBackground(colour) }),
                AnyView(NavigationView { Text("Jane").background(colour).navigationTitle("Account") }
                    .navigationViewStyle(.stack)),
            ]
        }
        for i in 0..<3 {
            read(views(.green)[i].msPrivate().ignoresSafeArea())
            let green = [again(), again(outlines: false)]
            read(views(.red)[i].msPrivate().ignoresSafeArea())
            let red = [again(), again(outlines: false)]
            for (screen, other) in zip(green, red) {
                XCTAssertTrue(screen.nodes.allSatisfy { $0.kind == .grey || $0.kind == .box }, "\(i) \(screen.nodes)")
                XCTAssertEqual(screen.nodes.map { $0.sent }, other.nodes.map { $0.sent }, "\(i)")
                XCTAssertFalse(ReplayPrivacy.tapAllowed(screen, x: 195, y: 422))
            }
            XCTAssertTrue(inside(green[0]).allSatisfy { $0.kind == .grey }, "\(i) \(inside(green[0]))")
        }
    }

    func testAPrivateColourUnderABarIsNotSent() {
        /// A private answer that touches the bar at the top or the bottom, so its background reaches under it.
        func answer(_ colour: Color) -> some View {
            Text("Yes").frame(maxWidth: .infinity, minHeight: 80).background(colour).msPrivate()
        }
        func views(_ colour: Color) -> [AnyView] {
            [
                AnyView(NavigationView {
                    VStack { answer(colour); Spacer() }.navigationTitle("Health").navigationBarTitleDisplayMode(.inline)
                }.navigationViewStyle(.stack)),
                AnyView(TabView { VStack { Spacer(); answer(colour) }.tabItem { Text("Home") } }),
            ]
        }
        for i in 0..<2 {
            let shown = [Color.green, .red, .clear].map { inside(read(views($0)[i])).map { $0.sent } }
            XCTAssertEqual(shown[0], shown[1], "\(i)")
            XCTAssertEqual(shown[0], shown[2], "\(i)")
            XCTAssertTrue(shown[0].contains { $0.kind == .grey }, "\(i)")
            XCTAssertTrue(shown[0].contains { $0.kind == .text || $0.bg == "#e4e8ee" }, "the title or the tab's label shows: \(i) \(shown[0])")
        }
    }

    func testAPrivateEditorScrolledPartlyAwayIsHidden() {
        /// What shows of a list of 300 points whose content, a private editor and a text, is moved up by `by`.
        func shown(_ by: CGFloat) -> [ReplayNode] {
            inside(read(VStack(spacing: 0) {
                Text("Header").frame(width: 390, height: 60)
                VStack(spacing: 0) {
                    TextEditor(text: .constant("Jane")).frame(width: 300, height: 120).msPrivate()
                    Text("Next").frame(height: 60)
                }.offset(y: -by).frame(width: 390, height: 300, alignment: .top).clipped()
                Spacer(minLength: 0)
            }))
        }
        for by in [0, 60, 100] as [CGFloat] {
            let nodes = shown(by)
            XCTAssertFalse(nodes.contains { $0.kind == .input }, "\(by) \(nodes)")
            XCTAssertEqual(nodes.filter { $0.kind == .grey }.map { $0.h }, [Double(120 - by)], "\(by)")
            XCTAssertEqual(nodes.filter { $0.kind == .text }.count, 2, "\(by) \(nodes)")
        }
    }

    func testAPrivateRowAtTheBottomEdgeOrUnderAPinnedHeaderDoesntShowItsColour() {
        func views(_ colour: Color) -> [AnyView] {
            let row = Text("Yes").frame(width: 390, height: 80).background(colour).msPrivate()
            return [
                AnyView(VStack(spacing: 0) {
                    VStack(spacing: 0) { Text("First").frame(height: 60); row }
                        .frame(width: 390, height: 100, alignment: .top).clipped()
                    Text("Footer").frame(height: 60)
                }),
                AnyView(ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                        Section(header: Text("Header").frame(width: 390, height: 60).background(Color.white)) {
                            row
                            ForEach(0..<30) { Text("Row \($0)").frame(height: 60) }
                        }
                    }
                }),
            ]
        }
        for i in 0..<2 {
            let shown = [Color.green, .red].map { colour -> [ReplayNode] in
                read(views(colour)[i])
                if i == 1 {
                    find(UIScrollView.self)?.contentOffset.y += 40
                    settle()
                }
                return inside(again()).map { $0.sent }
            }
            XCTAssertEqual(shown[0], shown[1], "\(i)")
            XCTAssertEqual(shown[0].filter { $0.kind == .grey }.count, 1, "\(i) \(shown[0])")
        }
    }

    func testWhatIsInAPrivateViewIsNotToldByABoxOfItsOwn() {
        /// A private card that has `extra` in it only when something was chosen.
        func shown(_ extra: AnyView?) -> [[ReplayNode]] {
            read(VStack(spacing: 20) {
                VStack { Text("Question"); if let extra = extra { extra.frame(width: 80, height: 40) } }
                    .frame(width: 300, height: 200).msPrivate()
                Text("Next")
            })
            return [again(), again(outlines: false)].map { $0.nodes.map { $0.sent } }
        }
        let none = shown(nil)
        XCTAssertEqual(none[0].filter { $0.kind == .grey }.count, 1)
        for (i, extra) in [AnyView(Text("Yes").msPrivate()), AnyView(MaskedView()), AnyView(UIKitForm())].enumerated() {
            XCTAssertEqual(shown(extra), none, "\(i)")
        }
    }

    func testAGreyBoxThatFillsAPrivatePlaceIsHiddenAlsoAtThirdsOfAPoint() {
        /// The grey boxes left when `boxes` were there and `places` are private.
        func greys(_ boxes: [CGRect], _ places: [CGRect]) -> Int {
            let walk = ReplayCapture.Walk(window: window, maskText: false, outlines: true)
            for box in boxes { ReplayCapture.shared.add(walk, .grey, box, of: box) }
            ReplayCapture.hide(places.map { PrivatePlace(shows: $0, whole: $0) }, in: walk)
            return walk.nodes.count
        }
        for i in 0..<60 {
            for j in 0..<20 {
                let third: CGFloat = 1.0 / 3
                let place = CGRect(
                    x: CGFloat(i) * third, y: 100 + CGFloat(j) * third, width: 100 + CGFloat(j) * third,
                    height: 50 + CGFloat(i) * third)
                // The same place, as adding up its parts gives it.
                let box = CGRect(
                    x: place.minX, y: place.minY, width: (place.minX + place.width) - place.minX + 1e-9,
                    height: (place.minY + place.height) - place.minY + 1e-9)
                XCTAssertEqual(greys([box], [place]), 1, "\(place)")
                // A mark inside another one, at its right edge.
                let nested = CGRect(x: box.maxX - 40 * third, y: box.minY, width: 40 * third + 1e-9, height: 20)
                XCTAssertEqual(greys([], [nested, place]), 1, "\(place)")
                XCTAssertEqual(greys([], [box, place]), 1, "\(place)")
                XCTAssertEqual(greys([box.insetBy(dx: 0, dy: -20)], [place]), 2, "a bigger grey area stays")
            }
        }
    }

    func testAPrivateMapSizedViewInAThirdsLayoutLeavesOneGreyBox() {
        for width in [100.0, 100.0 + 1.0 / 3, 151.0 + 2.0 / 3] {
            let screen = read(HStack(spacing: 7) {
                Text("Next")
                MaskedView().frame(width: width, height: width / 3).msPrivate()
            })
            XCTAssertEqual(inside(screen).filter { $0.kind == .grey }.count, 1, "\(width) \(inside(screen))")
        }
    }

    func testAPanelWithAPrivatePartStillCoversWhatIsBehindIt() {
        let screen = read(ZStack {
            VStack(spacing: 0) { ForEach(0..<5) { Text("Row \($0)").frame(width: 390, height: 40).background(Color.yellow) } }
            HStack(spacing: 0) {
                Text("Jane").frame(width: 100, height: 200).msPrivate()
                Spacer(minLength: 0) // nothing of its own here: only the panel's background covers the rows
            }.frame(width: 390, height: 200).background(Color.white)
        })
        XCTAssertTrue(inside(screen).contains { $0.kind == .grey })
        XCTAssertFalse(ReplayPrivacy.tapAllowed(screen, x: 300, y: 422))
    }

    func testTooManyPrivatePlacesMakeTheAreaGrey() {
        read(VStack(spacing: 0) {
            ForEach(0..<15) { _ in HStack(spacing: 0) { ForEach(0..<15) { _ in Color.red.frame(width: 10, height: 10).msPrivate() } } }
        })
        let screen = again()
        XCTAssertTrue(screen.outlines.isEmpty)
        XCTAssertEqual(screen.nodes.filter { $0.kind == .grey }.count, 1, "\(screen.nodes.count)")
    }

    func testAFieldsBandIsNotTheField() {
        let screen = read(HStack(spacing: 0) {
            TextField("Code", text: .constant("")).frame(width: 100, height: 40)
            Canvas { context, size in context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.gray)) }
                .frame(width: 240, height: 40)
            Spacer(minLength: 0)
        })
        let field = inside(screen).first { $0.kind == .input }!
        XCTAssertEqual(field.real[2], 100, accuracy: 1)
        // The pad is one row high: where SwiftUI tells that it is drawn, a tap on it is kept as one on a row, elsewhere it
        // is an unknown place. Past it nothing is known.
        let front = screen.outlines[0].nodes.last { $0.real[0] <= 220 && $0.real[0] + $0.real[2] >= 220 }
        XCTAssertTrue(front != nil || screen.outlines[0].unknown.contains { $0.x <= 220 && $0.x + $0.w >= 220 })
        XCTAssertNotEqual(front?.kind, .input, "the pad isn't taken for the field: \(inside(screen))")
        XCTAssertEqual(ReplayPrivacy.tapAllowed(screen, x: 220, y: 422), front != nil)
        XCTAssertFalse(ReplayPrivacy.tapAllowed(screen, x: 370, y: 422), "beside both, in the field's band")
    }

    func testAControlScrolledAwayButForItsLastRowKeepsNoTap() {
        let screen = read(VStack(spacing: 0) {
            Text("Header").frame(width: 390, height: 60)
            ControlPad().frame(width: 240, height: 320).offset(y: -260)
                .frame(width: 390, height: 60, alignment: .top).clipped()
        })
        let pad = inside(screen).first { $0.kind == .box }
        XCTAssertNotNil(pad, "\(inside(screen))")
        XCTAssertEqual(pad?.h ?? 0, 60, accuracy: 1)
        XCTAssertFalse(pad.map { keepsTap(screen, $0) } ?? true)
    }

    func testAPrivateViewIsHiddenInAGreyAreaToo() {
        /// The kinds inside the grey area, without its own box.
        func kinds(_ screen: ReplaySnapshot) -> [ReplayNodeKind] { screen.nodes.filter { $0.kind != .box }.map { $0.kind } }
        read(VStack { UIKitForm().frame(width: 200, height: 80) })
        XCTAssertEqual(kinds(again(outlines: false)), [.grey, .text, .input])
        for view in [AnyView(UIKitForm().frame(width: 200, height: 80)), AnyView(Nested().frame(width: 300, height: 200))] {
            read(view.msPrivate())
            var screens = [again(outlines: false)]
            var now = 0.0
            ReplayCapture.outlineClock = { now += 0.01; return now }
            screens.append(again())
            ReplayCapture.outlineClock = { 0 }
            screens.append(again())
            for screen in screens {
                XCTAssertTrue(kinds(screen).allSatisfy { $0 == .grey }, "\(screen.nodes)")
                XCTAssertTrue(screen.nodes.allSatisfy { $0.tx == nil })
                XCTAssertFalse(ReplayPrivacy.tapAllowed(screen, x: 195, y: 440))
            }
        }
    }

    func testNothingInsideAnAreaThatFailedIsOutlinedAfterAll() {
        read(Nested().frame(width: 300, height: 200))
        var calls = 0
        // Too late once, in the outer area; there is time again after it.
        ReplayCapture.outlineClock = { calls += 1; return calls == 2 ? 1 : 0 }
        let screen = again()
        XCTAssertTrue(screen.outlines.isEmpty, "\(screen.nodes)")
        XCTAssertFalse(ReplayPrivacy.tapAllowed(screen, x: 195, y: 400))
    }

    func testAllOutlinesOfACaptureShareOneLimit() {
        window.rootViewController = UIViewController()
        window.isHidden = false
        for i in 0..<20 {
            let cell = UIHostingController(rootView: Text("Row"))
            cell.view.frame = CGRect(x: 0, y: i * 40, width: 390, height: 40)
            window.addSubview(cell.view)
        }
        settle()
        XCTAssertEqual(again().outlines.count, 20)
        var now = 0.0
        ReplayCapture.outlineClock = { now += 0.0004; return now }
        let made = again().outlines.count
        XCTAssertGreaterThan(made, 0)
        XCTAssertLessThan(made, 20)
    }

    func testAPrivateSheetOverARecordedScreenIsGreyFromTheFirstTap() {
        read(Text("Recorded"))
        // UIKit puts a sheet in the window beside the screen's own view (presenting one needs a running app).
        let sheet = UIHostingController(rootView: Pad(filled: true).msPrivate())
        sheet.view.frame = CGRect(x: 0, y: 50, width: 390, height: 794)
        window.addSubview(sheet.view)
        settle()
        let screen = again()
        XCTAssertTrue(screen.nodes.contains { $0.kind == .grey })
        XCTAssertFalse(ReplayPrivacy.tapAllowed(screen, x: 195, y: 450))
        sheet.view.removeFromSuperview()
    }

    func testPinPadsKeepNoTapWithOrWithoutKeyShapesOrDrawnOnACanvas() {
        for filled in [true, false] {
            let screen = read(Pad(filled: filled))
            let keys = inside(screen).filter { $0.kind == .text }
            XCTAssertGreaterThanOrEqual(keys.count, 10)
            XCTAssertFalse(keys.contains { keepsTap(screen, $0) }, "filled \(filled)")
        }
        let canvas = read(Canvas { context, size in
            for i in 0..<9 {
                context.draw(Text("\(i + 1)"), at: CGPoint(x: 50 + i % 3 * 90, y: 50 + i / 3 * 90))
            }
        }.frame(width: 280, height: 280).background(Color.yellow))
        for y in stride(from: 300.0, through: 540, by: 40) {
            XCTAssertFalse(ReplayPrivacy.tapAllowed(canvas, x: 195, y: y), "\(canvas.outlines)")
        }
    }

    func testAnythingDrawnHigherThanALineOfTextKeepsNoTap() {
        for (width, height) in [(240.0, 320.0), (390, 844), (280, 150), (390, 120), (80, 300)] {
            let screen = read(Canvas { context, size in
                context.draw(Text("1 2 3"), at: CGPoint(x: size.width / 2, y: size.height / 2))
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.gray.opacity(0.2)))
            }.frame(width: width, height: height).background(Color.yellow).ignoresSafeArea())
            for dx in [-0.4, 0, 0.4] {
                for dy in [-0.4, 0, 0.4] {
                    let (x, y) = (195 + dx * width, 422 + dy * height)
                    XCTAssertFalse(ReplayPrivacy.tapAllowed(screen, x: x, y: y), "\(width) x \(height): \(screen.nodes)")
                }
            }
        }
    }

    func testAPadThatIsOneShapeKeepsNoTap() {
        let screen = read(Path { path in
            for i in 0..<9 { path.addEllipse(in: CGRect(x: i % 3 * 80, y: i / 3 * 80, width: 70, height: 70)) }
        }.fill(Color.gray).frame(width: 240, height: 240))
        XCTAssertFalse(ReplayPrivacy.tapAllowed(screen, x: 195, y: 422), "\(screen.nodes)")
    }

    func testKeysThatArePicturesKeepNoTap() {
        let screen = read(VStack(spacing: 16) {
            ForEach(0..<3) { row in
                HStack(spacing: 16) {
                    ForEach(1..<4) { column in
                        Button {} label: {
                            Image(systemName: "\(row * 3 + column).circle.fill").resizable().frame(width: 64, height: 64)
                        }
                    }
                }
            }
        })
        for x in [115.0, 195, 275] {
            for y in [340.0, 420, 500] {
                XCTAssertFalse(ReplayPrivacy.tapAllowed(screen, x: x, y: y), "\(x) \(y) \(screen.nodes)")
            }
        }
    }

    func testAPinPadScrolledPartlyOutOfViewKeepsNoTap() {
        for filled in [true, false] {
            // 25 points of the first row are above the edge of what scrolls: it shows 45 of 70.
            let screen = read(VStack(spacing: 0) {
                Color.white.frame(height: 300)
                Pad(filled: filled).offset(y: -25).frame(width: 390, height: 320, alignment: .top).clipped()
                Spacer(minLength: 0)
            }.ignoresSafeArea())
            for (x, y) in [(115.0, 315.0), (195, 315), (275, 315), (115, 390), (195, 550)] {
                XCTAssertFalse(ReplayPrivacy.tapAllowed(screen, x: x, y: y), "\(filled) \(x) \(y) \(screen.nodes)")
            }
        }
    }

    func testAPadOfKeysTheAppDrawsInUIKitKeepsNoTap() {
        let columns = Array(repeating: GridItem(.fixed(90)), count: 3)
        let screen = read(LazyVGrid(columns: columns) {
            ForEach(0..<9) { _ in DrawnKey().frame(width: 80, height: 80) }
        }.frame(width: 390, height: 844).background(Color.yellow))
        XCTAssertEqual(Set(screen.unseen.map { [$0.x, $0.y] }).count, 9)
        for key in screen.unseen {
            XCTAssertFalse(ReplayPrivacy.tapAllowed(screen, x: key.x + key.w / 2, y: key.y + key.h / 2))
        }
    }

    func testASwitchLooksTheSameOnAndOff() {
        /// The outline of a switch that is `on`.
        func shown(_ on: Bool) -> [ReplayNode] { inside(read(Toggle("I smoke", isOn: .constant(on)).padding())) }
        XCTAssertEqual(shown(true), shown(false))
        XCTAssertTrue(shown(true).contains { $0.kind == .box })
    }

    func testAListShowsItsRowsAlsoWithLargeTextAndRightToLeft() {
        let list = NavigationView {
            List(0..<200) { i in HStack { Text("Row \(i)"); Spacer(); Text("$\(i)") } }.navigationTitle("Orders")
        }.navigationViewStyle(.stack)
        let plain = read(list)
        let bars = inside(plain).filter { $0.kind == .text }.count
        XCTAssertGreaterThan(bars, 15)
        XCTAssertLessThan(bars, 80)
        let large = read(list.environment(\.sizeCategory, .accessibilityExtraLarge)
            .environment(\.layoutDirection, .rightToLeft))
        // Very large words may pass for pictures.
        XCTAssertGreaterThan(inside(large).filter { $0.kind == .text || $0.kind == .image }.count, 5, "\(large.nodes)")
        XCTAssertTrue((plain.nodes + large.nodes).allSatisfy { $0.tx == nil })
    }

    func testTheAreaStaysGreyWhenOutlinesAreOffTooBigOrTooSlow() {
        read(VStack { Text("Hello").msUnmask("Hello"); TextField("Name", text: .constant("Jane")) })
        XCTAssertEqual(again(outlines: false).nodes.filter { $0.kind != .box }.map { $0.kind }, [.grey, .input])
        var now = 0.0
        ReplayCapture.outlineClock = { now += 0.01; return now }
        let slow = again()
        XCTAssertEqual(slow.nodes.filter { $0.kind != .box }.map { $0.kind }, [.grey, .input])
        XCTAssertTrue(slow.outlines.isEmpty && slow.whole)
        ReplayCapture.outlineClock = { 0 }
        let big = read(VStack(spacing: 0) {
            ForEach(0..<30) { _ in HStack(spacing: 0) { ForEach(0..<20) { i in Text("\(i)").font(.system(size: 8)) } } }
        })
        XCTAssertTrue(big.outlines.isEmpty)
        XCTAssertEqual(big.nodes.last?.kind, .grey)
    }

    func testTimeOfAnOutline() {
        read(List(0..<200) { i in HStack { Image(systemName: "person"); Text("Row \(i)"); Spacer(); Text("$\(i)") } })
        var times: [Double] = []
        for _ in 0..<200 {
            let start = CACurrentMediaTime()
            _ = again()
            times.append((CACurrentMediaTime() - start) * 1000)
        }
        times.sort()
        let system = UIDevice.current.systemVersion
        print("MEASURED iOS \(system): middle \(times[100]) ms, 95% \(times[190]) ms, \(again().nodes.count) nodes")
    }
}
#endif
