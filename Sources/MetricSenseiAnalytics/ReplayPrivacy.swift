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
    /// A key is at least this wide and high, in points.
    private static let minWidth = 4.0
    private static let minHeight = 8.0
    /// A key is at most this big, in points, or this share of the window when that is more (bigger things are cards).
    private static let maxWidth = 360.0
    private static let maxWidthShare = 0.36
    private static let maxHeight = 160.0
    private static let maxHeightShare = 0.2
    /// Centres this close, in points, are in the same column; in the same row also when they are a quarter key apart.
    private static let near = 8.0
    /// Fewest keys in only two columns that make a keypad: all ten digits, five rows of two.
    private static let minKeysOfTwo = 10
    /// Fewest keys that make a keypad: the digits 1 to 9, less two that are made differently or don't show.
    private static let minKeys = 7
    /// This many keys in one row are a row of digits, a letter keyboard or a calendar.
    private static let longRow = 7
    /// How far, in points, the keys of a pad drawn as one picture may reach past what is drawn.
    private static let unknownMargin = 60.0
    /// Rows of one keypad are at most this far apart, in points, or this share of the window.
    private static let maxPitch = 220.0
    private static let maxPitchShare = 0.3
    /// A key by itself (a 0) this many rows above or below the others still belongs to them.
    private static let loner = 2.5
    /// The most comparisons for one screen: the search runs on the thread the app draws on.
    private static let maxWork = 60_000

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

    /// A key's size, coarse enough that each size is looked at once.
    private struct Size: Hashable {
        var w: Int
        var h: Int
    }

    /// What one search may still spend, and the furthest apart two rows may be.
    private struct Search {
        var work: Int
        let pitch: Double

        /// Counts `n` comparisons. False once there were too many: the search is given up.
        mutating func spend(_ n: Int) -> Bool {
            work -= n
            return work >= 0
        }
    }

    /// The highest thing in an outline a tap is kept on, in points: a key, a button or a row of a list. Anything higher
    /// could be a keypad drawn as one thing.
    static let rowHeight = 72.0

    /// `nodes` with every keypad replaced by one grey box, on top. The same list when there is none. Nil when there was
    /// too much to search: a keypad may be there, so the screen must be treated as one that couldn't be read whole.
    static func hideKeypads(_ nodes: [ReplayNode]) -> [ReplayNode]? {
        guard let areas = keypads(nodes) else { return nil }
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
    /// cut short, on anything grey, and in an outlined area where the front thing under the finger isn't known or is
    /// higher than a key or a row: what is drawn there could be a keypad.
    static func tapAllowed(_ screen: ReplaySnapshot, x: Double, y: Double) -> Bool {
        guard screen.whole, let nodes = hideKeypads(screen.nodes + screen.unseen), tapAllowed(nodes, x: x, y: y)
        else { return false }
        return screen.outlines.allSatisfy { o in
            // By where things really are: what an outline adds to their sides isn't theirs.
            guard isOn(o.area, x, y) else { return true }
            let hit = (o.judged ?? o.nodes).filter { isOn($0, x, y) }
            guard let front = hit.last, max(front.h, front.uncut?[3] ?? 0) <= rowHeight else { return false }
            return o.unknown.allSatisfy { u in
                // A key drawn at its edge reaches further than what is drawn. Close to it a tap is kept only when it
                // is on something of its own, not on the background they share.
                if covers(u, x, y) { return false }
                return !covers(u, x, y, margin: unknownMargin)
                    || hit.contains { !covers($0, u.x + u.w / 2, u.y + u.h / 2) }
            }
        }
    }

    /// True when (x, y) is on `n` where it really is.
    private static func isOn(_ n: ReplayNode, _ x: Double, _ y: Double) -> Bool {
        let at = n.real
        return x >= at[0] && x <= at[0] + at[2] && y >= at[1] && y <= at[1] + at[3]
    }

    /// True when (x, y) is on `n`, or at most `margin` points from it.
    private static func covers(_ n: ReplayNode, _ x: Double, _ y: Double, margin: Double = 0) -> Bool {
        x >= n.x - margin && x <= n.x + n.w + margin && y >= n.y - margin && y <= n.y + n.h + margin
    }

    /// True when a tap at (x, y) may be kept, given the screen as it was when the finger went down (`nodes`, after
    /// `hideKeypads`). False on anything grey (a keypad, a private area, a web view, a map or anything else that can't
    /// be read) and on a password field.
    static func tapAllowed(_ nodes: [ReplayNode], x: Double, y: Double) -> Bool {
        !nodes.contains { ($0.kind == .grey || $0.kind == .secure) && covers($0, x, y) }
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

    /// Every area of `nodes` laid out like a keypad. Only boxes and labels count: a grid of photos isn't one. Nil when
    /// there was too much to look through.
    private static func keypads(_ nodes: [ReplayNode]) -> [Area]? {
        // The window reaches at least as far as what is in it.
        let width = nodes.map { $0.x + $0.w }.max() ?? 0
        let height = nodes.map { $0.y + $0.h }.max() ?? 0
        let widths = minWidth...max(maxWidth, maxWidthShare * width)
        let heights = minHeight...max(maxHeight, maxHeightShare * height)
        var cells: [Cell] = []
        for n in nodes where n.kind == .box || n.kind == .text {
            let box = n.uncut ?? [n.x, n.y, n.w, n.h]
            if widths.contains(box[2]) && heights.contains(box[3]) {
                cells.append(Cell(x: box[0] + box[2] / 2, y: box[1] + box[3] / 2, w: box[2], h: box[3]))
            }
        }
        if cells.count < minKeys { return [] }
        var found: [Area] = []
        var search = Search(work: maxWork, pitch: max(maxPitch, maxPitchShare * height))
        var sizes = Set<Size>()
        var seen = Set<[Int]>()
        for seed in cells {
            // Widths a fifth apart find the same keys, so only one of them is tried.
            let size = Size(w: Int((log(seed.w) / log(1.2)).rounded(.down)), h: Int(seed.h.rounded()))
            if !sizes.insert(size).inserted { continue }
            if !search.spend(cells.count) { return nil }
            // Keys share a height; a label's width depends on its digit ("1" is narrower than "8").
            let alike = cells.indices.filter {
                let c = cells[$0]
                return abs(c.h - seed.h) <= 0.2 * seed.h && c.w >= 0.5 * seed.w && c.w <= 2 * seed.w
            }
            if alike.count < minKeys || !seen.insert(alike).inserted { continue }
            if !addKeypads(in: alike.map { cells[$0] }, to: &found, search: &search) { return nil }
        }
        return found
    }

    /// Adds the keypads among cells of one size to `found`. False when that was too much work.
    private static func addKeypads(in cells: [Cell], to found: inout [Area], search: inout Search) -> Bool {
        let rows = rowsOf(cells)
        let centres = rows.map(columnsOf)
        for (i, row) in rows.enumerated() where centres[i].count >= longRow {
            found.append(around(row, padX: near, padY: row.map { $0.h }.max() ?? 0))
        }
        var tried = Set<[Int]>()
        for template in centres {
            for columns in template.count == 2 ? [template] : evenRuns(template) {
                if !tried.insert(columns.map { Int($0.rounded()) }).inserted { continue }
                if !search.spend(cells.count + rows.count * columns.count) { return false }
                found += gridsIn(rows, centres: centres, columns: columns, pitch: search.pitch)
            }
        }
        return true
    }

    /// The blocks of rows whose keys stand in `columns` and are enough to be a keypad. `centres` are the rows' centres;
    /// rows more than `pitch` apart aren't one block.
    private static func gridsIn(
        _ rows: [[Cell]], centres: [[Double]], columns: [Double], pitch: Double
    ) -> [Area] {
        var found: [Area] = []
        var block: [Int] = []
        var keys = 0
        func finish() {
            if let area = keypadArea(rows, centres: centres, block: block, keys: keys, columns: columns) {
                found.append(area)
            }
            block = []
            keys = 0
        }
        for i in rows.indices {
            let count = matches(centres[i], columns)
            if count < 2 { continue } // a row with one key isn't part of the grid
            if let last = block.last, rows[i][0].y - rows[last][0].y > pitch { finish() }
            block.append(i)
            keys += count
        }
        finish()
        return found
    }

    /// The area of the keypad whose `block` of rows has `keys` keys in `columns`, or nil when they are too few. A key by
    /// itself in its row (the 7 when 8 and 9 don't show, the 0) counts too, but only one: a list below isn't more keys.
    private static func keypadArea(
        _ rows: [[Cell]], centres: [[Double]], block: [Int], keys: Int, columns: [Double]
    ) -> Area? {
        // One fewer here, for the key by itself.
        guard block.count >= 2, keys >= (columns.count == 2 ? minKeysOfTwo : minKeys - 1) else { return nil }
        let top = rows[block[0]][0].y
        let bottom = rows[block[block.count - 1]][0].y
        let pitch = (bottom - top) / Double(block.count - 1)
        let step = (columns[columns.count - 1] - columns[0]) / Double(columns.count - 1)
        let reach = loner * pitch
        let alone = rows.indices.filter { i in
            let y = rows[i][0].y
            return y >= top - reach && y <= bottom + reach && matches(centres[i], columns) == 1
        }
        if keys + min(alone.count, 1) < minKeys { return nil }
        let pad = around(cellsIn(block.map { rows[$0] }, columns), padX: step / 2, padY: pitch)
        return pad.with(around(cellsIn(alone.map { rows[$0] }, columns), padX: near, padY: near))
    }

    /// How many of `columns` have a centre of `xs` in them; both are sorted. A plain loop: it runs for every row and grid.
    private static func matches(_ xs: [Double], _ columns: [Double]) -> Int {
        var count = 0
        var i = 0
        for column in columns {
            while i < xs.count && xs[i] < column - near { i += 1 }
            if i < xs.count && xs[i] <= column + near { count += 1 }
        }
        return count
    }

    /// The cells of `rows` that stand in one of `columns`.
    private static func cellsIn(_ rows: [[Cell]], _ columns: [Double]) -> [Cell] {
        rows.flatMap { row in row.filter { c in columns.contains { abs(c.x - $0) <= near } } }
    }

    /// Groups `cells` into rows by the height of their centres, top to bottom; each row is sorted left to right.
    private static func rowsOf(_ cells: [Cell]) -> [[Cell]] {
        var rows: [[Cell]] = []
        for c in cells.sorted(by: { $0.y < $1.y }) {
            if let last = rows.last, c.y - last[0].y <= max(near, last[0].h / 4) {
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
