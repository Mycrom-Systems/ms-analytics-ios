// Session replay's outline of a SwiftUI area: boxes where its texts, pictures, buttons and fields are. Used only when
// the site turned it on for the app; otherwise the area stays one grey box.
//
// SwiftUI draws most of a screen without UIKit views, but everything on the screen is a layer, and a layer's place,
// background colour, border and corners are public. So this file walks the layers of a SwiftUI area, back to front.
// It never reads what a layer shows (only that it shows something), its name, a path or an accessibility label:
//   - A layer with something drawn in it is a bar ("text"), or a picture when it is big and not wide. A bar's width is
//     rounded up, so it doesn't give the text away. No character is read: words show only where the app wrote them
//     again with `.msUnmask("...")`.
//   - UIKit views inside SwiftUI follow ReplayCapture.swift's rules before their layers are looked at, so a field
//     someone types in is one empty box and nothing in it is seen. A switch, slider or picker is one plain box.
//   - `.msPrivate()` is one grey box, and what is drawn there is left out.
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

/// The outline of one SwiftUI area while it is being made.
struct OutlineDrawing {
    /// How many nodes the walk had before it.
    let start: Int
    /// When it must be finished (`ReplayCapture.outlineClock` seconds).
    let until: CFTimeInterval
    /// The marks found: their words (nil: private) and place.
    var marks: [(words: String?, rect: CGRect)] = []
    /// Places where something is drawn that can't be told (see `ReplayOutline.unknown`).
    var unknown: [CGRect] = []
    /// True once it took too long.
    var late = false
}

extension ReplayCapture {
    /// The longest one outline may take, in seconds: the main thread belongs to the app.
    private static let outlineSeconds = 0.008
    /// A bar's width is rounded up to a multiple of this many points.
    private static let barStep: CGFloat = 16
    /// Something drawn that is higher than this, in points, and not wide, is a picture instead of a text.
    private static let pictureHeight: CGFloat = 44
    /// Something drawn that is bigger than this both ways, in points, could hold a keypad.
    private static let canvasSize: CGFloat = 160
    /// The colour of a switch, slider or picker: its own colour could tell what was chosen.
    private static let controlColour = "#e4e8ee"
    /// The time in seconds; tests set their own.
    static var outlineClock: () -> CFTimeInterval = CACurrentMediaTime

    /// Adds the outline of the SwiftUI hosting view `host`, whose visible part is `rect`. False, with nothing added,
    /// when there is too much in it or it takes too long: the area is then one grey box.
    func outline(_ host: UIView, walk: Walk, rect: CGRect, clip: CGRect, unmasked: Bool) -> Bool {
        let visits = walk.visits
        let drawing = OutlineDrawing(start: walk.nodes.count, until: Self.outlineClock() + Self.outlineSeconds)
        walk.drawing = drawing
        // The area's own background first; it isn't something the outline shows.
        let background = host.layer.backgroundColor.flatMap { hex(UIColor(cgColor: $0), for: host) }
        add(walk, .box, rect, bg: background ?? "#ffffff")
        visitSublayers(of: host.layer, in: host, walk: walk, clip: host.clipsToBounds ? rect : clip, unmasked: unmasked)
        let made = walk.drawing ?? drawing
        walk.drawing = nil
        guard !walk.full, !made.late else {
            walk.nodes.removeSubrange(drawing.start...)
            walk.visits = visits
            return false
        }
        let inside = Self.applying(made.marks, to: Array(walk.nodes[(drawing.start + 1)...]), maskText: walk.maskText)
        guard drawing.start + 1 + inside.count < Self.maxNodes else {
            walk.nodes.removeSubrange(drawing.start...)
            return false
        }
        walk.nodes.replaceSubrange((drawing.start + 1)..., with: inside)
        walk.done.append(ReplayOutline(
            area: walk.nodes[drawing.start], nodes: inside, unknown: made.unknown.map { Self.node(.grey, $0) }))
        return true
    }

    /// Adds a view inside a SwiftUI area that isn't private, a field or a grey kind (`visit` handled those).
    func outlineInside(_ view: UIView, walk: Walk, rect: CGRect, clip: CGRect, unmasked: Bool) {
        if let label = view as? UILabel {
            let text: String? = unmasked && !walk.maskText ? label.text : nil
            let whole = view.convert(view.bounds, to: walk.window)
            add(walk, .text, rect, of: whole, fg: hex(label.textColor, for: view), fs: Double(label.font.pointSize),
                tx: text)
        } else if view is UIImageView {
            add(walk, .image, rect, r: view.layer.cornerRadius > 0 ? Double(view.layer.cornerRadius) : nil)
        } else if view is UIPickerView || (view is UIControl && !(view is UIButton)) {
            add(walk, .box, rect, bg: Self.controlColour, r: 8)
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
            let wide = whole.width > 3 * whole.height || whole.width < 0.8 * whole.height
            if whole.height > Self.pictureHeight && !wide {
                add(walk, .image, rect)
                if whole.width > Self.canvasSize && whole.height > Self.canvasSize { walk.drawing?.unknown.append(rect) }
            } else {
                /// `r` with its width rounded up.
                func bar(_ r: CGRect) -> CGRect {
                    let width = (r.width / Self.barStep).rounded(.up) * Self.barStep
                    return CGRect(x: r.minX, y: r.minY, width: width, height: r.height)
                }
                add(walk, .text, bar(rect), of: bar(whole))
            }
        } else if bg == nil && !border && !(layer.sublayers ?? []).contains(where: { !$0.bounds.isEmpty }) {
            walk.drawing?.unknown.append(rect)
        }
    }

    /// `nodes` with every private place replaced by one grey box on top, and the app's fixed words where it gave them
    /// (never when the site hides text).
    private static func applying(
        _ marks: [(words: String?, rect: CGRect)], to nodes: [ReplayNode], maskText: Bool
    ) -> [ReplayNode] {
        var out = nodes
        let secret = marks.filter { $0.words == nil && !$0.rect.isNull && !$0.rect.isEmpty }.map { $0.rect }
        for mark in marks where !maskText && !mark.rect.isNull && !mark.rect.isEmpty {
            guard let words = mark.words else { continue }
            out.removeAll { $0.kind == .text && mark.rect.contains(CGPoint(x: $0.x + $0.w / 2, y: $0.y + $0.h / 2)) }
            var text = node(.text, mark.rect)
            text.tx = ReplayController.cut(words, maxText)
            out.append(text)
        }
        // Anything that reaches into a private place goes, except a box behind the whole of it.
        out.removeAll { n in
            let frame = CGRect(x: n.x, y: n.y, width: n.w, height: n.h)
            return secret.contains { frame.intersects($0) && !(n.kind == .box && frame.contains($0)) }
        }
        return out + secret.map { node(.grey, $0) }
    }

    /// One node of `kind` at `rect`.
    private static func node(_ kind: ReplayNodeKind, _ rect: CGRect) -> ReplayNode {
        ReplayNode(kind: kind, x: Double(rect.minX), y: Double(rect.minY), w: Double(rect.width), h: Double(rect.height))
    }
}
#endif
