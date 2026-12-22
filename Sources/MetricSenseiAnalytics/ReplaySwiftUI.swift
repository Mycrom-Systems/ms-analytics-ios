// Session replay's outline of a SwiftUI area: boxes where its texts, pictures, buttons and fields are. Used only when
// the site turned it on for the app; otherwise the area stays one grey box.
//
// SwiftUI draws most of a screen without UIKit views, but everything on the screen is a layer, and a layer's place,
// background colour, border and corners are public. So this file walks the layers of a SwiftUI area, back to front.
// It never reads what a layer shows (only that it shows something), its name, a path or an accessibility label:
//   - A layer with something drawn in it is a bar ("text"), or a picture when it is big and not wide. A bar's two ends
//     are moved out to a grid, so it doesn't give the text away. No character is read: words show only where the app
//     wrote them again with `.msUnmask("...")`. Anything drawn that is higher than a line of text could be a keypad, so
//     no tap on it is kept.
//   - UIKit views inside SwiftUI follow ReplayCapture.swift's rules before their layers are looked at, so a field
//     someone types in is one empty box and nothing in it is seen. The box is as wide as the SwiftUI area and always as
//     high, because a field may grow with what is typed. A switch, slider or picker is one plain box.
//   - `.msPrivate()` is one grey box, and what is drawn there is left out, also when the area is one grey box itself.
//   - An area with too much in it, or that takes too long, is one grey box as before.

#if canImport(UIKit) && os(iOS)
import SwiftUI
import UIKit

extension View {
    /// Hides this view and everything in it in session replay: one grey box, and no tap on it is recorded. For PIN
    /// pads, card and health details, and screens where a choice itself is personal. Content drawn outside the view's
    /// own frame isn't covered.
    public func msPrivate() -> some View {
        overlay(ReplayMarkView(words: nil).allowsHitTesting(false).accessibilityHidden(true))
    }

    /// Shows `words` in session replay where this view is, for example `Text("Checkout").msUnmask("Checkout")`. Only
    /// fixed words can be given: never a name, a message or account details. The site's "hide all text" setting
    /// overrides it.
    public func msUnmask(_ words: StaticString) -> some View {
        overlay(ReplayMarkView(words: "\(words)").allowsHitTesting(false).accessibilityHidden(true))
    }
}

/// Puts a `ReplayMark` over a SwiftUI view, with that view's frame.
private struct ReplayMarkView: UIViewRepresentable {
    /// See `ReplayMark.words`.
    let words: String?

    /// Makes the mark.
    func makeUIView(context: Context) -> ReplayMark {
        let mark = ReplayMark()
        mark.isUserInteractionEnabled = false
        mark.words = words
        return mark
    }

    /// Keeps the mark's words current.
    func updateUIView(_ mark: ReplayMark, context: Context) { mark.words = words }
}

/// An empty view that tells the walk about the SwiftUI view under it.
final class ReplayMark: UIView {
    /// The fixed words to show there, or nil when the place is private.
    var words: String?
}

/// A place marked `.msPrivate()`: the part of it that shows, and all of it.
struct PrivatePlace {
    var shows: CGRect
    var whole: CGRect
}

/// The outline of one SwiftUI area while it is being made.
struct OutlineDrawing {
    /// How many nodes the walk had before it.
    let start: Int
    /// The visible part of the area.
    let area: CGRect
    /// When it must be finished (`ReplayCapture.outlineClock` seconds).
    let until: CFTimeInterval
    /// The marks found: their words (nil: private) and place.
    var marks: [(words: String?, place: PrivatePlace)] = []
    /// Places where something is drawn that can't be told (see `ReplayOutline.unknown`).
    var unknown: [CGRect] = []
    /// True once it took too long.
    var late = false
}

extension ReplayCapture {
    /// The longest all outlines of one capture may take, in seconds: the main thread belongs to the app.
    static let outlineSeconds = 0.008
    /// The most marks in one area: each is compared with every node in it.
    static let maxMarks = 200
    /// Everything in an outline begins and ends at a multiple of this many points.
    private static let barStep: CGFloat = 16
    /// How high every field in an outline is, in points.
    private static let fieldHeight: CGFloat = 48
    /// Something drawn that is higher than this, in points, and not wide, is a picture instead of a text.
    private static let pictureHeight: CGFloat = 44
    /// The colour of a switch, slider or picker: its own colour could tell what was chosen.
    private static let controlColour = "#e4e8ee"
    /// The time in seconds; tests set their own.
    static var outlineClock: () -> CFTimeInterval = CACurrentMediaTime

    /// Adds the outline of the SwiftUI hosting view `host`, whose visible part is `rect`. False, with nothing added,
    /// when there is too much in it or it takes too long: the area is then one grey box.
    func outline(_ host: UIView, walk: Walk, rect: CGRect, clip: CGRect, unmasked: Bool) -> Bool {
        let visits = walk.visits
        let unseen = walk.unseen.count
        let began = Self.outlineClock()
        // An area may be as wide as the one text in it.
        let area = Self.onGrid(rect, in: walk.window.bounds)
        let drawing = OutlineDrawing(start: walk.nodes.count, area: area, until: began + walk.outlineLeft)
        walk.drawing = drawing
        defer { walk.outlineLeft -= Self.outlineClock() - began }
        // The area's own background first; it isn't something the outline shows.
        let background = host.layer.backgroundColor.flatMap { hex(UIColor(cgColor: $0), for: host) }
        add(walk, .box, rect, bg: background ?? "#ffffff")
        visitSublayers(of: host.layer, in: host, walk: walk, clip: host.clipsToBounds ? rect : clip, unmasked: unmasked)
        let made = walk.drawing ?? drawing
        walk.drawing = nil
        let read = !walk.full && !made.late && made.marks.count <= Self.maxMarks
        var inside: (kept: [ReplayNode], gone: [ReplayNode], all: [ReplayNode]) = (kept: [], gone: [], all: [])
        if read { inside = Self.applying(made.marks, to: Array(walk.nodes[(drawing.start + 1)...]), walk: walk) }
        guard read, drawing.start + 1 + inside.kept.count < Self.maxNodes else {
            walk.nodes.removeSubrange(drawing.start...)
            walk.unseen.removeSubrange(unseen...)
            walk.visits = visits
            return false
        }
        walk.nodes.replaceSubrange((drawing.start + 1)..., with: inside.kept)
        // No tap on anything that was grey or could be a key, also when it isn't sent.
        walk.unseen.append(contentsOf: inside.gone)
        walk.done.append(ReplayOutline(
            area: walk.nodes[drawing.start], nodes: inside.kept, unknown: made.unknown.map { Self.node(.grey, $0) },
            judged: inside.all))
        return true
    }

    /// Adds a view inside a SwiftUI area that isn't private, a field or a grey kind (`visit` handled those).
    func outlineInside(_ view: UIView, walk: Walk, rect: CGRect, clip: CGRect, unmasked: Bool) {
        if let label = view as? UILabel {
            let text: String? = unmasked && !walk.maskText ? label.text : nil
            let whole = view.convert(view.bounds, to: walk.window)
            // Its real place is kept beside the bar for the keypad search only, never sent.
            add(walk, .text, rect, of: whole, fg: hex(label.textColor, for: view), fs: Double(label.font.pointSize),
                tx: text)
        } else if view is UIImageView {
            addPicture(walk, rect, of: view.convert(view.bounds, to: walk.window), r: Double(view.layer.cornerRadius))
        } else if view is UIPickerView || (view is UIControl && !(view is UIButton)) {
            add(walk, .box, rect, of: view.convert(view.bounds, to: walk.window), bg: Self.controlColour, r: 8)
        } else {
            draw(view.layer, in: view, walk: walk, rect: rect)
            visitSublayers(
                of: view.layer, in: view, walk: walk, clip: view.clipsToBounds ? rect : clip, unmasked: unmasked)
        }
    }

    /// Visits what is in `layer`, back to front: views by `visit`, other layers here. `view` is the view it is in.
    func visitSublayers(of layer: CALayer, in view: UIView, walk: Walk, clip: CGRect, unmasked: Bool) {
        for sub in layer.sublayers ?? [] {
            if walk.full || walk.drawing?.late != false { return }
            if let own = sub.delegate as? UIView, own.layer === sub {
                visit(own, walk: walk, clip: clip, unmaskedAbove: unmasked)
            } else {
                visitLayer(sub, in: view, walk: walk, clip: clip, unmasked: unmasked)
            }
        }
    }

    /// Adds a layer without a view of its own, and what is in it.
    private func visitLayer(_ layer: CALayer, in view: UIView, walk: Walk, clip: CGRect, unmasked: Bool) {
        walk.visits += 1
        if Self.outlineClock() > (walk.drawing?.until ?? 0) { walk.drawing?.late = true }
        if layer.isHidden || layer.opacity < 0.01 { return }
        let rect = layer.convert(layer.bounds, to: walk.window.layer).intersection(clip)
        let shows = !rect.isNull && !rect.isEmpty
        if Self.greyLayers.contains(Self.shortName(of: type(of: layer))) {
            if shows { add(walk, .grey, rect) }
            return
        }
        if shows { draw(layer, in: view, walk: walk, rect: rect) }
        if layer.masksToBounds && !shows { return }
        visitSublayers(of: layer, in: view, walk: walk, clip: layer.masksToBounds ? rect : clip, unmasked: unmasked)
    }

    /// Adds what `layer` itself shows at `rect`: a box for a colour or border, and a bar or picture for something
    /// drawn. A layer that shows nothing this can see, and has nothing in it, is a place no tap is kept.
    private func draw(_ layer: CALayer, in view: UIView, walk: Walk, rect: CGRect) {
        var fill = layer.backgroundColor
        if let shape = layer as? CAShapeLayer { fill = shape.fillColor ?? fill }
        if let gradient = layer as? CAGradientLayer, let first = gradient.colors?.first {
            // `colors` is untyped, and a CGColor can't be checked with `as?`.
            if CFGetTypeID(first as CFTypeRef) == CGColor.typeID { fill = (first as! CGColor) }
        }
        // All of it, also what is scrolled out of view: a keypad is told by keys of one size.
        let whole = layer.convert(layer.bounds, to: walk.window.layer)
        let bg = fill.flatMap { hex(UIColor(cgColor: $0), for: view) }
        let border = layer.borderWidth > 0 && (layer.borderColor.map { $0.alpha > 0 } ?? false)
        if bg != nil || border {
            add(walk, .box, rect, of: whole, bg: bg, r: layer.cornerRadius > 0 ? Double(layer.cornerRadius) : nil)
        }
        if layer.contents != nil {
            if whole.height > Self.pictureHeight && whole.width <= 3 * whole.height {
                addPicture(walk, rect, of: whole)
            } else {
                add(walk, .text, rect, of: whole)
                if Double(whole.height) > ReplayPrivacy.rowHeight { walk.drawing?.unknown.append(rect) }
            }
        } else if bg == nil && !border && !(layer.sublayers ?? []).contains(where: { !$0.bounds.isEmpty }) {
            walk.drawing?.unknown.append(rect)
        }
    }

    /// Adds a picture that shows at `rect` and is `whole` in all. It may be one key of a keypad, so it is also a box to
    /// judge taps by; a picture higher than a key may be a whole keypad.
    private func addPicture(_ walk: Walk, _ rect: CGRect, of whole: CGRect, r: Double = 0) {
        add(walk, .image, rect, of: whole, r: r > 0 ? r : nil)
        add(walk, .box, rect, of: whole, unseen: true)
        if Double(whole.height) > ReplayPrivacy.rowHeight { walk.drawing?.unknown.append(rect) }
    }

    /// `rect` with its left and right moved out to the grid, but not out of `window`: a text's width, or that of a button
    /// around it, would give the text away. Where it really is stays in `uncut`, which is never sent.
    static func onGrid(_ rect: CGRect, in window: CGRect) -> CGRect {
        let left = max((rect.minX / barStep).rounded(.down) * barStep, min(window.minX, rect.minX))
        let right = min((rect.maxX / barStep).rounded(.up) * barStep, max(window.maxX, rect.maxX))
        return CGRect(x: left, y: rect.minY, width: right - left, height: rect.height)
    }

    /// Where the outline shows a field that is at `whole`: as wide as the SwiftUI area and always as high, so it looks the
    /// same whatever is in it. One line stays around its middle (SwiftUI makes it a point higher once something is
    /// typed); an editor keeps its top.
    static func fieldRect(_ whole: CGRect, in area: CGRect, oneLine: Bool) -> CGRect {
        let top = oneLine ? whole.midY.rounded() - fieldHeight / 2 : whole.minY
        return CGRect(x: area.minX, y: top, width: area.width, height: fieldHeight)
    }

    /// Hides the `secret` places, marked `.msPrivate()`: one grey box on top of each, and nothing of what is there. What
    /// is taken out still counts when a tap is judged.
    static func hide(_ secret: [PrivatePlace], in walk: Walk) {
        let (kept, gone) = without(secret, walk.nodes)
        walk.nodes = kept + outermost(secret).map { grey($0, in: walk) }
        walk.unseen.append(contentsOf: gone)
    }

    /// True when `inner` lies in `outer`, give or take half a point: places are thirds of a point on many phones, and don't
    /// come out of a sum exactly as they went in.
    private static func holds(_ outer: CGRect, _ inner: CGRect) -> Bool {
        outer.insetBy(dx: -0.5, dy: -0.5).contains(inner)
    }

    /// `secret` without the places that lie in another one: that there is one inside may tell what was chosen.
    private static func outermost(_ secret: [PrivatePlace]) -> [PrivatePlace] {
        var out: [PrivatePlace] = []
        for (i, place) in secret.enumerated() {
            var inside = false
            for (j, other) in secret.enumerated() where j != i && holds(other.shows, place.shows) {
                if j < i || !holds(place.shows, other.shows) { inside = true }
            }
            if !inside { out.append(place) }
        }
        return out
    }

    /// The grey box of a private place, on the grid: it may be as wide as one text.
    private static func grey(_ place: PrivatePlace, in walk: Walk) -> ReplayNode {
        var box = node(.grey, onGrid(place.shows, in: walk.window.bounds))
        let at = place.shows
        box.uncut = [Double(at.minX), Double(at.minY), Double(at.width), Double(at.height)]
        return box
    }

    /// `nodes` parted in what may be sent (`kept`) and what reaches into a `secret` place (`gone`). A box behind it goes too:
    /// it may be the private view's own background (SwiftUI makes that bigger, under a bar or the edge of the screen), and
    /// its colour, or that it is there at all, may tell what was chosen. Only a grey box that is clearly
    /// bigger than the place around it stays.
    private static func without(
        _ secret: [PrivatePlace], _ nodes: [ReplayNode]
    ) -> (kept: [ReplayNode], gone: [ReplayNode]) {
        if secret.isEmpty { return (nodes, []) }
        /// The rectangle of `box` (left, top, width, height).
        func rect(_ box: [Double]) -> CGRect { CGRect(x: box[0], y: box[1], width: box[2], height: box[3]) }
        var kept: [ReplayNode] = []
        var gone: [ReplayNode] = []
        for n in nodes {
            let box = rect(n.real)
            // A field is drawn at its top, also when only its bottom shows.
            let field: CGRect? = n.kind == .input || n.kind == .secure ? rect(n.uncut ?? n.real) : nil
            let hidden = secret.contains { place in
                if box.intersects(place.shows) {
                    return n.kind != .grey || !holds(box, place.shows) || holds(place.shows, box)
                }
                return field?.intersects(place.whole) ?? false
            }
            if hidden { gone.append(n) } else { kept.append(n) }
        }
        return (kept, gone)
    }

    /// `nodes` with every private place replaced by one grey box on top, and the app's fixed words where it gave them
    /// (never when the site hides text): what is sent (`kept`), what was taken out (`gone`) and
    /// both in their order (`all`).
    private static func applying(
        _ marks: [(words: String?, place: PrivatePlace)], to nodes: [ReplayNode], walk: Walk
    ) -> (kept: [ReplayNode], gone: [ReplayNode], all: [ReplayNode]) {
        let shown = marks.filter { !$0.place.shows.isNull && !$0.place.shows.isEmpty }
        let secret = shown.filter { $0.words == nil }.map { $0.place }
        let fixed = walk.maskText ? [] : shown.filter { $0.words != nil }
        var out = fixed.isEmpty ? nodes : nodes.filter { n in
            if n.kind != .text { return true }
            let at = middle(n)
            return !fixed.contains { $0.place.shows.contains(at) }
        }
        for mark in fixed {
            var text = node(.text, mark.place.shows)
            text.tx = ReplayController.cut(mark.words ?? "", maxText)
            out.append(text)
        }
        let greys = outermost(secret).map { grey($0, in: walk) }
        let (kept, gone) = without(secret, out)
        return (kept: kept + greys, gone: gone, all: out + greys)
    }

    /// The middle of `n` where it really is.
    private static func middle(_ n: ReplayNode) -> CGPoint {
        let at = n.real
        return CGPoint(x: at[0] + at[2] / 2, y: at[1] + at[3] / 2)
    }

    /// One node of `kind` at `rect`.
    private static func node(_ kind: ReplayNodeKind, _ rect: CGRect) -> ReplayNode {
        ReplayNode(kind: kind, x: Double(rect.minX), y: Double(rect.minY), w: Double(rect.width), h: Double(rect.height))
    }
}
#endif
