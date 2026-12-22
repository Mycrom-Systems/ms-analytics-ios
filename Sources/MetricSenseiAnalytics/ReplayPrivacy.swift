// What replay hides because of where it is on the screen: number pads the app draws itself, and taps that could give
// away what was typed on one.
//
// The phone's own keyboard is another window, so its keys never reach the SDK. A PIN pad drawn by the app is made of
// ordinary buttons: with their places known, tap positions spell the PIN. So a group of boxes laid out like a keypad
// is sent as one grey box, and a tap that lands on anything grey (a keypad, a private area, a web view, a map) is
// never kept. When in doubt the tap is dropped.
//
// The rules are the same in all four SDKs (React Native `privacy.ts`, Android `ReplayPrivacy.kt`, Flutter
// `replay_privacy.dart`), checked by the shared cases in `tap_vectors.json`: change them together.

import Foundation

/// Finds keypads in a wireframe and decides which taps may be kept; see the file comment.
enum ReplayPrivacy {
    /// A key is at least and at most this wide, in points (bigger things are cards or photos).
    private static let keyWidths = 4.0...360.0
    /// A key is at least and at most this high, in points.
    private static let keyHeights = 8.0...160.0
    /// Centres this close, in points, are in the same row or column.
    private static let near = 8.0
    /// Fewest keys that make a keypad: the digits 1 to 9, less one that is made differently (a 1 without letters).
    private static let minKeys = 8
    /// This many keys in one row are a row of digits, a letter keyboard or a calendar.
    private static let longRow = 7
    /// How far, in points, the keys of a pad drawn as one picture may reach past what is drawn.
    private static let unknownMargin = 60.0
    /// Rows of one keypad are at most this far apart, in points.
    private static let maxPitch = 220.0

    /// A rectangle in screen points: left, top, right and bottom.
    private struct Area {
        var l: Double
        var t: Double
        var r: Double
        var b: Double

        /// True when this and `o` share a point.
        func touches(_ o: Area) -> Bool { l <= o.r && o.l <= r && t <= o.b && o.t <= b }

        /// The rectangle around this and `o`.
        func with(_ o: Area) -> Area { Area(l: min(l, o.l), t: min(t, o.t), r: max(r, o.r), b: max(b, o.b)) }
    }

    /// One possible key: its centre and size.
    private struct Cell {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
    }

    /// A key's size in whole points, so each size is looked at once.
    private struct Size: Hashable {
        var w: Int
        var h: Int
    }

    /// `nodes` with every keypad replaced by one grey box, on top. The same list when there is none.
    static func hideKeypads(_ nodes: [ReplayNode]) -> [ReplayNode] {
        let areas = keypads(nodes)
        if areas.isEmpty { return nodes }
        // One box around areas that overlap, so the same pad found twice (keys and their labels) is one box.
        var merged: [Area] = []
        for area in areas {
            var a = area
            // The bigger box may reach one that was passed over, so look again after each join.
            while let at = merged.firstIndex(where: { $0.touches(a) }) { a = a.with(merged.remove(at: at)) }
            merged.append(a)
        }
        return nodes.filter { n in !merged.contains { within(n, $0) } } + merged.map {
            ReplayNode(kind: .grey, x: tenth($0.l), y: tenth($0.t), w: tenth($0.r - $0.l), h: tenth($0.b - $0.t))
        }
    }

    /// True when a tap at (x, y) may be kept, given `screen` as it was when the finger went down. False when it was
    /// cut short, on anything grey, and in an outlined area where the tap meets nothing the outline shows or something
    /// it can't tell: what is drawn there could be a keypad.
    static func tapAllowed(_ screen: ReplaySnapshot, x: Double, y: Double) -> Bool {
        guard screen.whole, tapAllowed(hideKeypads(screen.nodes), x: x, y: y) else { return false }
        return screen.outlines.allSatisfy { o in
            guard covers(o.area, x, y) else { return true }
            let hit = o.nodes.filter { covers($0, x, y) }
            return !hit.isEmpty && o.unknown.allSatisfy { u in
                // A key drawn at its edge reaches further than what is drawn. Close to it a tap is kept only when it
                // is on something of its own, not on the background they share.
                if covers(u, x, y) { return false }
                return !covers(u, x, y, margin: unknownMargin)
                    || hit.contains { !covers($0, u.x + u.w / 2, u.y + u.h / 2) }
            }
        }
    }

    /// True when (x, y) is on `n`, or at most `margin` points from it.
    private static func covers(_ n: ReplayNode, _ x: Double, _ y: Double, margin: Double = 0) -> Bool {
        x >= n.x - margin && x <= n.x + n.w + margin && y >= n.y - margin && y <= n.y + n.h + margin
    }

    /// True when a tap at (x, y) may be kept, given the screen as it was when the finger went down (`nodes`, after
    /// `hideKeypads`). False on anything grey: a keypad, a private area, a web view, a map or anything else that
    /// can't be read.
    static func tapAllowed(_ nodes: [ReplayNode], x: Double, y: Double) -> Bool {
        !nodes.contains { $0.kind == .grey && covers($0, x, y) }
    }

    /// `v` rounded to one decimal place.
    private static func tenth(_ v: Double) -> Double { (v * 10).rounded() / 10 }

    /// True when `n`'s centre is in `a` and it isn't something bigger behind it (a card, the screen's background).
    private static func within(_ n: ReplayNode, _ a: Area) -> Bool {
        let x = n.x + n.w / 2
        let y = n.y + n.h / 2
        let inside = x >= a.l && x <= a.r && y >= a.t && y <= a.b
        return inside && n.w * n.h <= (a.r - a.l) * (a.b - a.t)
    }

    /// Every area of `nodes` laid out like a keypad. Only boxes and labels count: a grid of photos isn't one.
    private static func keypads(_ nodes: [ReplayNode]) -> [Area] {
        var cells: [Cell] = []
        for n in nodes where n.kind == .box || n.kind == .text {
            if keyWidths.contains(n.w) && keyHeights.contains(n.h) {
                cells.append(Cell(x: n.x + n.w / 2, y: n.y + n.h / 2, w: n.w, h: n.h))
            }
        }
        if cells.count < longRow { return [] }
        var found: [Area] = []
        var seen = Set<Size>()
        for seed in cells where seen.insert(Size(w: Int(seed.w.rounded()), h: Int(seed.h.rounded()))).inserted {
            // Keys share a height; a label's width depends on its digit ("1" is narrower than "8").
            let alike = cells.filter {
                abs($0.h - seed.h) <= 0.2 * seed.h && $0.w >= 0.5 * seed.w && $0.w <= 2 * seed.w
            }
            if alike.count >= longRow { found += keypadsIn(alike) }
        }
        return found
    }

    /// The keypads among cells of one size.
    private static func keypadsIn(_ cells: [Cell]) -> [Area] {
        var found: [Area] = []
        let rows = rowsOf(cells)
        for row in rows where columnsOf(row).count >= longRow {
            found.append(around(row, padX: near, padY: row.map { $0.h }.max() ?? 0))
        }
        for template in rows {
            for columns in evenRuns(columnsOf(template)) { found += gridsIn(rows, columns: columns) }
        }
        return found
    }

    /// The blocks of rows whose cells stand in `columns` and hold enough keys to be a keypad.
    private static func gridsIn(_ rows: [[Cell]], columns: [Double]) -> [Area] {
        var found: [Area] = []
        var block: [[Cell]] = []
        var keys = 0
        func finish() {
            if block.count >= 2 && keys >= minKeys {
                let pitch = (block[block.count - 1][0].y - block[0][0].y) / Double(block.count - 1)
                let step = (columns[columns.count - 1] - columns[0]) / Double(columns.count - 1)
                found.append(around(block.flatMap { $0 }, padX: step / 2, padY: pitch))
            }
            block = []
            keys = 0
        }
        for row in rows {
            let inColumns = row.filter { c in columns.contains { abs(c.x - $0) <= near } }
            let count = columnsOf(inColumns).count
            if count < 2 { continue } // a lone cell isn't part of the grid
            if let last = block.last, row[0].y - last[0].y > maxPitch { finish() }
            block.append(inColumns)
            keys += count
        }
        finish()
        return found
    }

    /// Groups `cells` into rows by the height of their centres, top to bottom; each row is sorted left to right.
    private static func rowsOf(_ cells: [Cell]) -> [[Cell]] {
        var rows: [[Cell]] = []
        for c in cells.sorted(by: { $0.y < $1.y }) {
            if let last = rows.last, c.y - last[0].y <= near {
                rows[rows.count - 1].append(c)
            } else {
                rows.append([c])
            }
        }
        return rows.map { row in row.sorted { $0.x < $1.x } }
    }

    /// The centres of a sorted row, leaving out one drawn on top of another (a button and its label).
    private static func columnsOf(_ row: [Cell]) -> [Double] {
        var xs: [Double] = []
        for c in row {
            if let last = xs.last, c.x - last <= near { continue }
            xs.append(c.x)
        }
        return xs
    }

    /// The runs of three or more evenly spaced centres in `xs` (the columns a keypad could have).
    private static func evenRuns(_ xs: [Double]) -> [[Double]] {
        var runs: [[Double]] = []
        var i = 0
        while i + 2 < xs.count {
            var low = xs[i + 1] - xs[i]
            var high = low
            var end = i + 1
            while end + 1 < xs.count {
                let gap = xs[end + 1] - xs[end]
                if max(high, gap) > 1.35 * min(low, gap) { break }
                low = min(low, gap)
                high = max(high, gap)
                end += 1
            }
            if end - i >= 2 { runs.append(Array(xs[i...end])) }
            i += 1
        }
        return runs
    }

    /// The rectangle around `cells`, grown by `padX` and `padY` a side (so a lone 0 under the 8 is inside).
    private static func around(_ cells: [Cell], padX: Double, padY: Double) -> Area {
        var a = Area(l: .infinity, t: .infinity, r: -.infinity, b: -.infinity)
        for c in cells {
            a = a.with(Area(l: c.x - c.w / 2, t: c.y - c.h / 2, r: c.x + c.w / 2, b: c.y + c.h / 2))
        }
        return Area(l: a.l - padX, t: a.t - padY, r: a.r + padX, b: a.b + padY)
    }
}
