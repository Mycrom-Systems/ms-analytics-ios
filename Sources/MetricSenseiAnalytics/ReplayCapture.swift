// The iOS side of session replay: walks the key window's UIView tree on the main thread and turns it into the wire
// contract's flat node list (back to front, absolute screen points). Masking happens here, so no private text ever
// leaves this file:
//   - UITextField (also a UISearchBar's field) and editable UITextView are "input" boxes with no text; secure entry
//     fields are "secure" boxes. Neither can be unmasked.
//   - UILabel (and read-only UITextView) text is included only when the view or an ancestor carries the unmask
//     marker (an accessibilityIdentifier starting "ms-unmask", which `Analytics.unmask(view)` sets) and the site's
//     maskText is off. Otherwise the label is a "text" box with no text and no length.
//   - A view with the private marker (an accessibilityIdentifier starting "ms-private", which
//     `Analytics.markPrivate(view)` sets) is one "grey" box covering everything in it. Nothing inside is read, and it
//     wins over the unmask marker.
//   - WKWebView, maps, video and camera layers, GPU views and remote views (system sheets) are "grey".
//   - UIImageView is an "image" box (never its pixels). The keyboard, when shown, is a grey box.
//   - Hidden, transparent, zero-size and off-screen views (and their subviews) are skipped.
//   - SwiftUI: a hosting view's area is one grey box, with the UIKit views inside it (a TextField's UITextField, a
//     map, a web view) drawn on top with their own kinds, except where `.msPrivate()` hides them. When the site turned on outlines for the app,
//     ReplaySwiftUI.swift shows where its texts, pictures and boxes are instead. SwiftUI's accessibility tree is
//     never read: that would make SwiftUI build it on every capture (once a second), which is not cheap.
//   - When the walk is stopped by a limit, the frame is one grey box: what wasn't looked at may be private.
// Taps are watched by a gesture recognizer on the key window that never recognizes anything: it can't take a touch
// from the app or block another gesture. No method swizzling. The screen is read when the finger goes down, before
// the app reacts, and a tap on anything grey is dropped (ReplayPrivacy.swift).
//
// ReplayController (Replay.swift) decides when to call this (at most once a second, only with consent, only for a
// sampled session) and checks the nodes again before anything is sent. Only on iOS (UIKit); `swift build` on macOS
// leaves this file out.

#if canImport(UIKit) && os(iOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Reads the screen for replay. Main thread only: `Analytics` calls `snapshot(maskText:)` from
/// `DispatchQueue.main`, and UIKit sends the keyboard notifications and touches there.
final class ReplayCapture: NSObject {
    /// The one capture object (it watches the keyboard for the whole app run).
    static let shared = ReplayCapture()

    /// The most nodes per frame (contract).
    static let maxNodes = 400
    /// The longest text read (contract).
    static let maxText = 200
    /// The most views looked at per capture, so a huge tree can't hold the main thread.
    static let maxVisits = 5000
    /// The marker that unmasks a view's text and its subviews' text.
    static let marker = "ms-unmask"
    /// The marker of a private area: one grey box, nothing in it read.
    static let privateMarker = "ms-private"
    /// A view that draws itself and is bigger than this both ways, in points, could hold a keypad.
    private static let canvas: CGFloat = 100
    /// A tap's screen is read only this soon after a frame, in seconds: no frame lately means nothing is recorded.
    private static let recordingFor = 3.0

    /// Class names (of a view or a superclass) that can't be read or may be private: shown as grey boxes.
    private static let greyViews: Set<String> = [
        "WKWebView", "UIWebView", "SFSafariView", "MKMapView", "GMSMapView", "MGLMapView", "MTKView", "GLKView",
        "SCNView", "ARSCNView", "ARView", "SKView", "AVPlayerView", "_UIRemoteView", "PKPaymentAuthorizationView",
    ]
    /// Layer class names that mean video, camera or GPU drawing: grey boxes.
    static let greyLayers: Set<String> = [
        "AVPlayerLayer", "AVCaptureVideoPreviewLayer", "AVSampleBufferDisplayLayer", "CAMetalLayer", "CAEAGLLayer",
    ]

    /// What a view class is, worked out once per class from its class names.
    private enum ClassKind {
        /// A view to show as a grey box (web, map, video, camera, GPU, remote).
        case grey
        /// A SwiftUI hosting view: its area becomes one grey box; UIKit subviews are still walked.
        case swiftUIHost
        /// One of SwiftUI's own private drawing views: not drawn as a node, but its subviews are walked.
        case swiftUIPrivate
        /// Anything else: read by its UIKit type.
        case plain
    }

    /// Per class: its `ClassKind`, so each class's names are looked at once.
    private static var kindCache: [ObjectIdentifier: ClassKind] = [:]
    /// Per class: the answer of `drawsItself`.
    private static var drawsCache: [ObjectIdentifier: Bool] = [:]
    /// Views `Analytics.unmask` marked that already had an accessibilityIdentifier of the app's own (kept as is).
    private static let unmaskedViews = NSHashTable<UIView>.weakObjects()
    /// Every view `Analytics.markPrivate` marked, so it stays private when the app changes its identifier later.
    private static let privateViews = NSHashTable<UIView>.weakObjects()

    /// The keyboard's frame in screen coordinates while it is shown, else .zero.
    private var keyboardFrame: CGRect = .zero
    /// When the last frame was asked for; nil before the first.
    private var lastFrameAt: Date?
    /// True when that frame could have outlines; a tap is judged by the same kind of screen.
    private var lastOutlines = false
    /// Watches taps on the key window without taking them.
    private let tapObserver: TapObserver
    /// Called on the main thread with each tap's position in window points, when the finger went down (ms epoch) and
    /// the screen at that moment; set by `Analytics`. Kept here (not on the recognizer) so code outside UIKit's
    /// main-actor classes can set it.
    static var onTap: ((Double, Double, Int64, ReplaySnapshot) -> Void)?

    /// The state of one walk: the nodes so far, the views looked at, the window and the masking rule.
    final class Walk {
        /// The nodes so far, back to front.
        var nodes: [ReplayNode] = []
        /// What is drawn in a way that can't be told; only to judge taps by.
        var unseen: [ReplayNode] = []
        /// How many views were looked at.
        var visits = 0
        /// The window being walked; node coordinates are in its space (the screen's, for a full-screen window).
        let window: UIWindow
        /// True when the site masks all text: no text is read at all.
        let maskText: Bool
        /// True when SwiftUI areas are shown as outlines.
        let outlines: Bool
        /// The outline being made, while the walk is in a SwiftUI area (ReplaySwiftUI.swift).
        var drawing: OutlineDrawing?
        /// The seconds this capture's outlines may still take.
        var outlineLeft = ReplayCapture.outlineSeconds
        /// True inside a SwiftUI area that is one grey box: nothing in it is outlined after all.
        var inGreyArea = false
        /// The places marked `.msPrivate()` that were found outside outlines.
        var secret: [PrivatePlace] = []
        /// The outlines made so far.
        var done: [ReplayOutline] = []

        /// Starts a walk of `window`.
        init(window: UIWindow, maskText: Bool, outlines: Bool) {
            self.window = window
            self.maskText = maskText
            self.outlines = outlines
        }

        /// True once a cap is reached and the walk should stop.
        var full: Bool {
            nodes.count >= ReplayCapture.maxNodes || unseen.count >= ReplayCapture.maxNodes
                || visits >= ReplayCapture.maxVisits
        }
    }

    /// Starts watching the keyboard (it lives in a system window the walk can't see).
    private override init() {
        tapObserver = TapObserver(target: nil, action: nil)
        super.init()
        tapObserver.cancelsTouchesInView = false
        tapObserver.delaysTouchesBegan = false
        tapObserver.delaysTouchesEnded = false
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(keyboardChanged(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(
            self, selector: #selector(keyboardHidden(_:)),
            name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    /// Stops watching the keyboard.
    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Notes where the keyboard is going to be.
    @objc private func keyboardChanged(_ note: Notification) {
        if let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue {
            keyboardFrame = value.cgRectValue
        }
    }

    /// Notes that the keyboard is gone.
    @objc private func keyboardHidden(_ note: Notification) {
        keyboardFrame = .zero
    }

    /// Marks `view` (and everything inside it) as safe to show its text in replay. Main thread only. A view
    /// without an accessibilityIdentifier gets "ms-unmask"; one that has its own keeps it (UI tests may use it)
    /// and is remembered here instead (weakly: it goes away with the view).
    static func markUnmasked(_ view: UIView) {
        if let id = view.accessibilityIdentifier, !id.isEmpty {
            if !id.hasPrefix(marker) { unmaskedViews.add(view) }
        } else {
            view.accessibilityIdentifier = marker
        }
    }

    /// Marks `view` (and everything inside it) as private. Main thread only. It is remembered
    /// here (weakly); one without an accessibilityIdentifier of its own also gets "ms-private", for UI tests.
    static func markPrivate(_ view: UIView) {
        privateViews.add(view)
        let id = view.accessibilityIdentifier ?? ""
        if id.isEmpty || id.hasPrefix(marker) { view.accessibilityIdentifier = privateMarker }
    }

    /// The screen under a finger that just went down in `window`, with no text read; nil when nothing is being
    /// recorded, and when another window is in front by now: the finger's place says nothing about that one.
    func screenForTap(in window: UIWindow?) -> ReplaySnapshot? {
        guard let last = lastFrameAt, abs(last.timeIntervalSinceNow) < Self.recordingFor,
              let window = window, let app = Self.application(), app.applicationState == .active,
              window === Self.keyWindow(app)
        else { return nil }
        return read(window: window, maskText: true, outlines: lastOutlines)
    }

    /// The current screen for a frame (see `read`), noting that replay is recording.
    func snapshot(maskText: Bool, outlines: Bool) -> ReplaySnapshot? {
        lastFrameAt = Date()
        lastOutlines = outlines
        return read(maskText: maskText, outlines: outlines)
    }

    /// The current screen, or nil when the app isn't in the foreground or has no key window. Main thread only.
    /// `maskText` true means no text is read at all; `outlines` true shows SwiftUI areas as outlines. Also (re)attaches the tap observer to the key
    /// window, so taps are seen while replay records.
    private func read(maskText: Bool, outlines: Bool) -> ReplaySnapshot? {
        guard let app = Self.application(), app.applicationState == .active, let window = Self.keyWindow(app)
        else { return nil }
        if tapObserver.view !== window {
            tapObserver.view?.removeGestureRecognizer(tapObserver)
            window.addGestureRecognizer(tapObserver)
        }
        return read(window: window, maskText: maskText, outlines: outlines)
    }

    /// What `window` shows. Main thread only; separate from the function above so tests can pass a window of their own.
    func read(window: UIWindow, maskText: Bool, outlines: Bool = false) -> ReplaySnapshot {
        let walk = Walk(window: window, maskText: maskText, outlines: outlines)
        visit(window, walk: walk, clip: window.bounds, unmaskedAbove: false)
        let whole = !walk.full
        if walk.full {
            // What wasn't looked at may be private, and half a keypad can't be recognised.
            walk.nodes.removeAll()
            add(walk, .grey, window.bounds)
        }
        if !keyboardFrame.isEmpty {
            let rect = window.convert(keyboardFrame, from: window.screen.coordinateSpace)
                .intersection(window.bounds)
            if !rect.isNull && !rect.isEmpty {
                add(walk, .grey, rect)
            }
        }
        let size = window.windowScene?.screen.bounds.size ?? window.bounds.size
        return ReplaySnapshot(
            nodes: walk.nodes, width: Double(size.width), height: Double(size.height), whole: whole,
            outlines: walk.done, unseen: walk.unseen)
    }

    /// The app object, looked up by name so this file also builds into app extensions (where
    /// `UIApplication.shared` may not be used); nil there.
    private static func application() -> UIApplication? {
        UIApplication.value(forKey: "sharedApplication") as? UIApplication
    }

    /// The window the person sees: the key window of the foreground scene.
    private static func keyWindow(_ app: UIApplication) -> UIWindow? {
        for scene in app.connectedScenes where scene.activationState == .foregroundActive {
            if let windows = (scene as? UIWindowScene)?.windows, let key = windows.first(where: { $0.isKeyWindow }) {
                return key
            }
        }
        return nil
    }

    /// Adds `view` and, unless it is a leaf kind, its subviews in drawing order (back to front). `clip` is the
    /// visible area left by clipping ancestors, in window points.
    func visit(_ view: UIView, walk: Walk, clip: CGRect, unmaskedAbove: Bool) {
        if walk.full { return }
        walk.visits += 1
        if let until = walk.drawing?.until, Self.outlineClock() > until { walk.drawing?.late = true }
        if view.isHidden || view.alpha < 0.01 { return }
        if let mark = view as? ReplayMark {
            let all = view.convert(view.bounds, to: walk.window)
            let place = PrivatePlace(shows: all.intersection(clip), whole: all)
            if walk.drawing != nil {
                walk.drawing?.marks.append((mark.words, place)) // used when the outline is finished
            } else if mark.words == nil, !place.shows.isNull, !place.shows.isEmpty {
                // It lies on top of what it hides, so that was added already. A grey area hides all of them at its end.
                if walk.inGreyArea { walk.secret.append(place) } else { Self.hide([place], in: walk) }
            }
            return
        }
        if Self.isPrivate(view) {
            let area = areaCovered(by: view, walk: walk).intersection(clip)
            if !area.isNull && !area.isEmpty { add(walk, .grey, area) }
            return
        }
        let full = view.convert(view.bounds, to: walk.window)
        let rect = full.intersection(clip)
        let unmasked = unmaskedAbove || Self.hasMarker(view)
        let classKind = Self.kind(of: view)
        if rect.isNull || rect.isEmpty {
            // Nothing of it shows, but its subviews may stick out of it.
            if view.clipsToBounds || classKind == .grey || Self.isLeaf(view) { return }
            if walk.drawing != nil && !(view is UIControl) {
                // SwiftUI may hold content, and marks, in a view with no size of its own.
                visitSublayers(of: view.layer, in: view, walk: walk, clip: clip, unmasked: unmasked)
            } else {
                visitSubviews(of: view, walk: walk, clip: clip, unmasked: unmasked)
            }
            return
        }
        if classKind == .grey {
            add(walk, .grey, rect)
            return
        }
        // Text entry first, before the SwiftUI cases: SwiftUI's TextField is a UITextField subclass of its own, and
        // walking into a field would reach the label that shows what was typed.
        if let field = view as? UITextField {
            // Anything typed (and the placeholder) is never sent, whatever the marker says.
            let place = fieldRect(rect, full, walk, oneLine: true)
            add(walk, field.isSecureTextEntry ? .secure : .input, place, of: full, bg: colour(of: view), r: radius(of: view))
            return
        }
        if let textView = view as? UITextView {
            if textView.isSecureTextEntry {
                add(walk, .secure, fieldRect(rect, full, walk, oneLine: false), of: full, bg: colour(of: view))
            } else if textView.isEditable {
                add(walk, .input, fieldRect(rect, full, walk, oneLine: false), of: full, bg: colour(of: view))
            } else {
                let text: String? = unmasked && !walk.maskText ? textView.text : nil
                add(walk, .text, rect, of: full, bg: colour(of: view), fg: hex(textView.textColor, for: view),
                    fs: textView.font.map { Double($0.pointSize) }, tx: text)
            }
            return
        }
        if Self.drawsItself(view) {
            // One key of a keypad, or a whole one: what it shows can't be told. Only to judge taps, never sent.
            let big = full.width > Self.canvas && full.height > Self.canvas
            add(walk, big ? .grey : .box, rect, of: full, unseen: true)
        }
        if walk.drawing != nil {
            outlineInside(view, walk: walk, rect: rect, clip: clip, unmasked: unmasked)
            return
        }
        if classKind == .swiftUIHost {
            let outer = walk.inGreyArea
            if walk.outlines, !outer, outline(view, walk: walk, rect: rect, clip: clip, unmasked: unmasked) { return }
            let found = walk.secret.count
            walk.inGreyArea = true
            add(walk, .grey, rect)
            visitSubviews(of: view, walk: walk, clip: view.clipsToBounds ? rect : clip, unmasked: unmasked)
            walk.inGreyArea = outer
            // At the end, so also what SwiftUI put above a mark is hidden. Too many to compare: all of the area is one.
            var secret = Array(walk.secret[found...])
            if secret.count > Self.maxMarks { secret = [PrivatePlace(shows: rect, whole: full)] }
            if !secret.isEmpty { Self.hide(secret, in: walk) }
            return
        }
        if classKind == .swiftUIPrivate {
            visitSubviews(of: view, walk: walk, clip: view.clipsToBounds ? rect : clip, unmasked: unmasked)
            return
        }
        if let label = view as? UILabel {
            let text: String? = unmasked && !walk.maskText ? label.text : nil
            add(walk, .text, rect, of: full, bg: colour(of: view), fg: hex(label.textColor, for: view),
                fs: Double(label.font.pointSize), tx: text)
            return
        }
        if view is UIImageView {
            add(walk, .image, rect, r: radius(of: view))
            return
        }
        let bg = colour(of: view)
        let border = view.layer.borderWidth > 0 && (view.layer.borderColor.map { $0.alpha > 0 } ?? false)
        if bg != nil || border {
            add(walk, .box, rect, of: full, bg: bg, r: radius(of: view))
        }
        visitSubviews(of: view, walk: walk, clip: view.clipsToBounds ? rect : clip, unmasked: unmasked)
    }

    /// True for a view that is one node by itself: what is inside it is never looked at.
    private static func isLeaf(_ view: UIView) -> Bool {
        view is UITextField || view is UITextView || view is UILabel || view is UIImageView
    }

    /// True for a view with nothing in it whose class, not one of the phone's own, draws it.
    private static func drawsItself(_ view: UIView) -> Bool {
        guard view.subviews.isEmpty else { return false }
        let cls: AnyClass = type(of: view)
        let key = ObjectIdentifier(cls)
        if let known = drawsCache[key] { return known }
        var found = false
        if Bundle(for: cls).bundleIdentifier?.hasPrefix("com.apple.") != true {
            let own = [#selector(UIView.draw(_:)), #selector(UIView.draw(_:in:)), #selector(CALayerDelegate.display(_:))]
            found = own.contains {
                class_getMethodImplementation(cls, $0) != class_getMethodImplementation(UIView.self, $0)
            }
        }
        drawsCache[key] = found
        return found
    }

    /// The window area `view` and everything visible in it covers. A subview may stick out of its parent, or the
    /// parent may have no size of its own, so the view's own box isn't enough to hide a private area.
    private func areaCovered(by view: UIView, walk: Walk) -> CGRect {
        var area = view.convert(view.bounds, to: walk.window)
        if view.clipsToBounds { return area }
        for sub in view.subviews where !sub.isHidden && sub.alpha >= 0.01 {
            if walk.visits >= Self.maxVisits { return walk.window.bounds }
            walk.visits += 1
            let inner = areaCovered(by: sub, walk: walk)
            if inner.isEmpty { continue }
            area = area.isEmpty ? inner : area.union(inner)
        }
        return area
    }

    /// Where a field that shows at `rect` and is `whole` in all is drawn: there, or in an outline a box that looks the same
    /// empty and full.
    private func fieldRect(_ rect: CGRect, _ whole: CGRect, _ walk: Walk, oneLine: Bool) -> CGRect {
        guard let drawing = walk.drawing else { return rect }
        return Self.fieldRect(whole, in: drawing.area, oneLine: oneLine)
    }

    /// Visits `view`'s subviews in drawing order, stopping at the caps.
    private func visitSubviews(of view: UIView, walk: Walk, clip: CGRect, unmasked: Bool) {
        for sub in view.subviews {
            if walk.full { return }
            visit(sub, walk: walk, clip: clip, unmaskedAbove: unmasked)
        }
    }

    /// Appends one node (numbers are rounded and text cut again by ReplayController). `rect` is what shows of it, `whole`
    /// all of it.
    func add(
        _ walk: Walk, _ kind: ReplayNodeKind, _ rect: CGRect, of whole: CGRect? = nil, bg: String? = nil,
        fg: String? = nil, r: Double? = nil, fs: Double? = nil, tx: String? = nil, unseen: Bool = false
    ) {
        if (unseen ? walk.unseen : walk.nodes).count >= Self.maxNodes { return }
        let real = rect
        var rect = rect
        if walk.drawing != nil, !unseen, tx == nil, [.box, .text, .image, .grey].contains(kind) {
            rect = Self.onGrid(real, in: walk.window.bounds)
        }
        var node = ReplayNode(
            kind: kind, x: Double(rect.minX), y: Double(rect.minY), w: Double(rect.width), h: Double(rect.height))
        if let all = whole ?? (rect == real ? nil : real), all != rect {
            node.uncut = [Double(all.minX), Double(all.minY), Double(all.width), Double(all.height)]
        }
        node.bg = bg
        node.fg = fg
        node.r = r
        node.fs = fs
        if kind == .text, let tx = tx, !tx.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            node.tx = ReplayController.cut(tx, Self.maxText)
        }
        if unseen {
            walk.unseen.append(node)
        } else {
            walk.nodes.append(node)
        }
    }

    /// True when the view carries the unmask marker (its accessibilityIdentifier starts "ms-unmask", or
    /// `Analytics.unmask` remembered it).
    private static func hasMarker(_ view: UIView) -> Bool {
        if let id = view.accessibilityIdentifier, id.hasPrefix(marker) { return true }
        return unmaskedViews.contains(view)
    }

    /// True when the view is marked private (its accessibilityIdentifier starts "ms-private", or
    /// `Analytics.markPrivate` remembered it).
    private static func isPrivate(_ view: UIView) -> Bool {
        if let id = view.accessibilityIdentifier, id.hasPrefix(privateMarker) { return true }
        return privateViews.contains(view)
    }

    /// What `view`'s class is (see `ClassKind`), from its class names and its layer's; cached per class, except a
    /// video or camera sublayer, which is looked for on each plain view (a player view hosts its layer that way).
    private static func kind(of view: UIView) -> ClassKind {
        let key = ObjectIdentifier(type(of: view))
        let known: ClassKind
        if let cached = kindCache[key] {
            known = cached
        } else {
            known = classify(view)
            kindCache[key] = known
        }
        if known == .plain, hasGreySublayer(view) { return .grey }
        return known
    }

    /// Works out a view's `ClassKind` from the names of its class and superclasses and its layer's class.
    private static func classify(_ view: UIView) -> ClassKind {
        let names = classNames(of: type(of: view))
        if names.contains(where: { greyViews.contains($0) }) { return .grey }
        if classNames(of: type(of: view.layer)).contains(where: { greyLayers.contains($0) }) { return .grey }
        // SwiftUI's classes are generic Swift classes with mangled names ("_TtGC7SwiftUI14_UIHostingView...").
        if names.contains(where: { $0.contains("UIHostingView") }) { return .swiftUIHost }
        // SwiftUI's own views: "SwiftUI.Name", or a mangled Swift class name in the SwiftUI module.
        let own = NSStringFromClass(type(of: view))
        if own.hasPrefix("SwiftUI.") || own.hasPrefix("_TtC7SwiftUI") || own.hasPrefix("_TtGC7SwiftUI") {
            return .swiftUIPrivate
        }
        return .plain
    }

    /// True when one of the view's first few direct sublayers is video, camera or GPU drawing.
    private static func hasGreySublayer(_ view: UIView) -> Bool {
        guard let sublayers = view.layer.sublayers else { return false }
        for layer in sublayers.prefix(8) where greyLayers.contains(shortName(of: type(of: layer))) {
            return true
        }
        return false
    }

    /// The names of `cls` and its superclasses (without a Swift module prefix), up to NSObject.
    private static func classNames(of cls: AnyClass) -> [String] {
        var names: [String] = []
        var current: AnyClass? = cls
        while let c = current, c != NSObject.self {
            names.append(shortName(of: c))
            current = class_getSuperclass(c)
        }
        return names
    }

    /// The class's name without a Swift module prefix ("SwiftUI.Foo" becomes "Foo"; mangled names stay whole).
    static func shortName(of cls: AnyClass) -> String {
        let name = NSStringFromClass(cls)
        if name.hasPrefix("_Tt") { return name }
        return name.split(separator: ".").last.map(String.init) ?? name
    }

    /// The view's background colour as "#rrggbb" / "#rrggbbaa", or nil when it has none (or it is transparent).
    private func colour(of view: UIView) -> String? {
        if let c = view.backgroundColor { return hex(c, for: view) }
        if let cg = view.layer.backgroundColor { return hex(UIColor(cgColor: cg), for: view) }
        return nil
    }

    /// The view's corner radius in points, or nil.
    private func radius(of view: UIView) -> Double? {
        let r = view.layer.cornerRadius
        return r > 0 ? Double(r) : nil
    }

    /// `colour` (resolved for the view's light or dark appearance) as "#rrggbb", or "#rrggbbaa" when it is not
    /// fully opaque; nil when transparent or unreadable.
    func hex(_ colour: UIColor?, for view: UIView) -> String? {
        guard let colour = colour?.resolvedColor(with: view.traitCollection) else { return nil }
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard colour.getRed(&r, green: &g, blue: &b, alpha: &a), a > 0.004 else { return nil }
        let byte = { (v: CGFloat) -> Int in max(0, min(255, Int((v * 255).rounded()))) }
        let rgb = String(format: "#%02x%02x%02x", byte(r), byte(g), byte(b))
        return byte(a) >= 255 ? rgb : rgb + String(format: "%02x", byte(a))
    }
}

/// A gesture recognizer that only watches: it notes where a short touch (a tap) began and then fails, so it never
/// takes a touch from the app, never delays one and can't be prevented by or prevent another gesture.
final class TapObserver: UIGestureRecognizer {
    /// Reads the screen of the touched window as the finger goes down; tests pass their own.
    var readScreen: (UIWindow?) -> ReplaySnapshot? = { ReplayCapture.shared.screenForTap(in: $0) }
    /// Where the first finger went down, in window points; nil when no touch is being watched.
    private var start: CGPoint?
    /// When it went down (ms epoch), and the screen at that moment (nil: nothing is being recorded).
    private var startedAt: Int64 = 0
    private var screen: ReplaySnapshot?

    /// Notes where the first finger went down, and the screen before the app reacts to it.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        if start == nil, let touch = touches.first {
            start = touch.location(in: nil)
            startedAt = Int64(Date().timeIntervalSince1970 * 1000)
            screen = readScreen(view as? UIWindow)
        }
    }

    /// A touch that ends close to where it began (under 10 points away) is a tap. Then the recognizer fails, so
    /// it never recognizes anything.
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        if let s = start, let screen = screen, let touch = touches.first {
            let p = touch.location(in: nil)
            let dx = Double(p.x - s.x)
            let dy = Double(p.y - s.y)
            if dx * dx + dy * dy < 100 { ReplayCapture.onTap?(Double(s.x), Double(s.y), startedAt, screen) }
        }
        start = nil
        screen = nil
        state = .failed
    }

    /// A cancelled touch is not a tap.
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        start = nil
        screen = nil
        state = .failed
    }

    /// Forgets the touch when UIKit resets the recognizer.
    override func reset() {
        super.reset()
        start = nil
        screen = nil
    }

    /// Never stops another gesture.
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    /// Never stopped by another gesture (so taps on buttons with their own gestures are still seen).
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
#endif
