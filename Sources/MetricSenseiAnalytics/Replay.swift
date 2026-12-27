// Session replay's logic without UIKit in it: the site's replay settings, the person's consent, sampling, cutting
// frames into chunks, the in-memory buffer and uploading chunks to POST {host}/v1/app/replay (wire contract wv 1).
//
// ReplayCapture.swift (iOS only) turns the screen into a list of nodes; this file decides whether a frame is
// wanted at all and what happens to it. It is plain Foundation, so `swift test` runs it on a Mac with a fake clock,
// a fake capture and a fake network. The same logic exists in the React Native (src/replay.ts) and Flutter
// (lib/src/replay_controller.dart) SDKs; keep the three in step.
//
// Recording data (frames, taps, chunks) only ever lives in memory here and is never written to disk. Only the
// site's replay settings and the consent flag are kept (in UserDefaults).

import Foundation

// MARK: - Settings and sampling

/// The replay settings a /v1/app answer carries:
/// `"replay": {"on": bool, "sample": 0-100, "maskText": bool, "outlines": bool}`.
/// An answer without the field means replay is off.
struct ReplaySettings: Equatable {
    /// True when the site records sessions.
    var on: Bool
    /// The share of sessions recorded, 0 to 100.
    var sample: Double
    /// True when the site wants all text masked, even text the app unmasked.
    var maskText: Bool
    /// True when SwiftUI areas are recorded as outlines instead of one grey box. Off unless the answer says so.
    var outlines = false

    /// Reads the `replay` field of a /v1/app answer. Returns nil (replay off) when it is absent or not an object.
    /// A sample outside 0-100 is clamped and a missing or wrong one counts as 0; a missing or wrong maskText counts
    /// as true, so an odd answer never records more than the site asked for.
    static func parse(_ raw: Any?) -> ReplaySettings? {
        guard let object = raw as? [String: Any] else { return nil }
        var sample = 0.0
        if let d = object["sample"] as? Double {
            sample = d
        } else if let i = object["sample"] as? Int {
            sample = Double(i)
        }
        if !sample.isFinite { sample = 0 }
        sample = min(100, max(0, sample))
        return ReplaySettings(
            on: (object["on"] as? Bool) == true,
            sample: sample,
            maskText: (object["maskText"] as? Bool) ?? true,
            outlines: (object["outlines"] as? Bool) == true
        )
    }
}

/// The sampling hash shared by the web tag, the server (ms-analytics `replay.bucket`) and every SDK. Test vectors:
/// ms-analytics tests/data/app_sdk/hash_vectors.json (copied into this package's tests).
enum ReplaySampling {
    /// A stable number from 0 to 99 for `text`: h starts at 0 and, for each UTF-16 code unit c (a JavaScript
    /// "charCode"), becomes (h * 31 + c) kept to 32 bits; the result is h % 100. `&*` and `&+` wrap around at
    /// 2^32, which is exactly "keep the low 32 bits".
    static func bucket(_ text: String) -> Int {
        var h: UInt32 = 0
        for unit in text.utf16 {
            h = h &* 31 &+ UInt32(unit)
        }
        return Int(h % 100)
    }

    /// True when the session `sid` is recorded on a site whose sample is `sample` percent:
    /// bucket("r" + sid) < sample. A sample outside 0-100 is clamped; one that is not a finite number records nothing.
    static func isSampled(sid: String, sample: Double) -> Bool {
        guard sample.isFinite else { return false }
        let pct = min(100, max(0, sample))
        return Double(bucket("r" + sid)) < pct
    }
}

// MARK: - Nodes, snapshots and answers

/// The kinds of node the contract allows.
enum ReplayNodeKind: String {
    /// Any view with a visible background or border.
    case box
    /// A label. Its text is sent only when the app unmasked it and the site's maskText is off.
    case text
    /// An image placeholder (never pixels).
    case image
    /// Any editable text view. Never carries text.
    case input
    /// A password or other secure field. Never carries text.
    case secure
    /// Something that can't be read or may be private: web view, map, video, camera, keyboard, SwiftUI content.
    case grey
}

/// A SwiftUI area shown as an outline: its place, what the outline shows in it, and where something is drawn that the
/// outline can't tell (a big picture, a canvas), so what a tap there means isn't known.
struct ReplayOutline {
    /// The area.
    var area: ReplayNode
    /// The outline's nodes.
    var nodes: [ReplayNode]
    /// Places where no tap may be kept.
    var unknown: [ReplayNode]
    /// What a tap is judged by when that is more than `nodes`: also what was taken out around private places. Never sent.
    var judged: [ReplayNode]?
}

/// One wireframe node: a rectangle in absolute screen points, back to front, with optional colours, corner radius,
/// font size and text. Equatable, so two frames can be compared to skip a frame that shows nothing new.
struct ReplayNode: Equatable {
    /// What the node is.
    var kind: ReplayNodeKind
    /// Left edge, in points from the screen's left.
    var x: Double
    /// Top edge, in points from the screen's top.
    var y: Double
    /// Width in points.
    var w: Double
    /// Height in points.
    var h: Double
    /// Background colour, "#rrggbb" or "#rrggbbaa".
    var bg: String? = nil
    /// Text colour, "#rrggbb" or "#rrggbbaa".
    var fg: String? = nil
    /// Corner radius in points.
    var r: Double? = nil
    /// Font size in points.
    var fs: Double? = nil
    /// The text (only on "text" nodes that may show it).
    var tx: String? = nil
    /// The whole box (left, top, width, height) when only a part of it shows, or when an outline shows it wider than it
    /// is; never sent. A key that is partly scrolled away has the size of the others here.
    var uncut: [Double]? = nil

    /// Where it really shows: an outline draws texts, buttons and fields wider than they are.
    var real: [Double] {
        guard let all = uncut else { return [x, y, w, h] }
        let left = max(x, all[0])
        let top = max(y, all[1])
        return [left, top, max(0, min(x + w, all[0] + all[2]) - left), max(0, min(y + h, all[1] + all[3]) - top)]
    }

    /// The node without what is never sent, so a frame isn't new because of it.
    var sent: ReplayNode {
        var node = self
        node.uncut = nil
        return node
    }

    /// The node as the JSON object the contract describes (only the fields it has).
    var json: [String: Any] {
        var o: [String: Any] = ["k": kind.rawValue, "x": x, "y": y, "w": w, "h": h]
        if let bg = bg { o["bg"] = bg }
        if let fg = fg { o["fg"] = fg }
        if let r = r { o["r"] = r }
        if let fs = fs { o["fs"] = fs }
        if let tx = tx { o["tx"] = tx }
        return o
    }
}

/// What one capture of the screen gives: its nodes and the screen's size in points.
struct ReplaySnapshot {
    /// The screen's nodes, back to front.
    var nodes: [ReplayNode]
    /// The screen's width in points ("sw").
    var width: Double
    /// The screen's height in points ("sh").
    var height: Double
    /// False when a limit cut the walk short: a keypad or a private area may be missing, so no tap may be judged by it.
    var whole: Bool = true
    /// The SwiftUI areas in `nodes` that are outlines instead of one grey box.
    var outlines: [ReplayOutline] = []
    /// What is drawn in a way that can't be told (a view that draws itself): only to judge taps by, never sent.
    var unseen: [ReplayNode] = []
}

/// What /v1/app/replay answered: the HTTP status and the Retry-After wait in milliseconds, when it gave one.
struct ReplayAnswer {
    /// The HTTP status code.
    var code: Int
    /// The service's Retry-After, turned into milliseconds; nil when it gave none.
    var retryAfterMs: Int64? = nil
}

// MARK: - Saved settings

/// Keeps the two small replay values between app runs. Never used for recording data.
protocol ReplayPrefs: AnyObject {
    /// The settings saved by an earlier run, or nil (none known: replay off).
    func loadSettings() -> ReplaySettings?
    /// Saves the latest settings (nil removes them).
    func saveSettings(_ settings: ReplaySettings?)
    /// The consent flag saved by an earlier run (false when never given).
    func loadConsent() -> Bool
    /// Saves the consent flag.
    func saveConsent(_ consent: Bool)
}

/// `ReplayPrefs` in the app's UserDefaults, next to the visitor ID.
final class UserDefaultsReplayPrefs: ReplayPrefs {
    /// Where the settings are kept: a small dictionary of three values.
    static let settingsKey = "msa_replay_settings"
    /// Where the consent flag is kept.
    static let consentKey = "msa_replay_consent"

    private let defaults: UserDefaults

    /// Keeps the values in `defaults`.
    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Reads the saved settings back (nil when there are none or they can't be read).
    func loadSettings() -> ReplaySettings? {
        ReplaySettings.parse(defaults.dictionary(forKey: Self.settingsKey))
    }

    /// Saves `settings` (built by subscript, not a literal: this copy is kept on the phone, never sent).
    func saveSettings(_ settings: ReplaySettings?) {
        guard let s = settings else {
            defaults.removeObject(forKey: Self.settingsKey)
            return
        }
        var saved = [String: Any]()
        saved["on"] = s.on
        saved["sample"] = s.sample
        saved["maskText"] = s.maskText
        saved["outlines"] = s.outlines
        defaults.set(saved, forKey: Self.settingsKey)
    }

    /// Reads the consent flag (false when never given).
    func loadConsent() -> Bool {
        defaults.bool(forKey: Self.consentKey)
    }

    /// Saves the consent flag; false removes it.
    func saveConsent(_ consent: Bool) {
        if consent {
            defaults.set(true, forKey: Self.consentKey)
        } else {
            defaults.removeObject(forKey: Self.consentKey)
        }
    }
}

// MARK: - Controller

/// The things a `ReplayController` needs from the app; tests pass fakes.
struct ReplayDependencies {
    /// Milliseconds since the epoch.
    var clock: () -> Int64
    /// Captures the screen (on the main thread, in the app) and calls `done` back on the controller's queue with
    /// the snapshot, or nil when there is nothing to capture (the app is not on screen). `maskText` true means the
    /// capture must read no text at all.
    var capture: (_ maskText: Bool, _ outlines: Bool, _ done: @escaping (ReplaySnapshot?) -> Void) -> Void
    /// POSTs a JSON body and calls `done` back on the controller's queue with the answer, or nil when there was
    /// none (offline, timeout).
    var send: (_ url: URL, _ body: Data, _ done: @escaping (ReplayAnswer?) -> Void) -> Void
    /// The events' current session ID ("" when there is none) and visitor ID. Replay records under these.
    var session: () -> (sid: String, vid: String)
    /// Where the settings and the consent flag are kept.
    var prefs: ReplayPrefs
    /// "iOS" (sent as "os").
    var os: String
    /// `count` random hexadecimal characters (the launch's "tab" ID).
    var randomHex: (_ count: Int) -> String
}

/// Records and uploads session replay; see the file comment.
///
/// Not thread-safe on its own: every method must be called on one serial queue (the SDK's queue), and the
/// dependencies call their `done` callbacks back on that same queue. Tests call everything on the test's thread.
final class ReplayController {
    /// The least time between two captures, in milliseconds.
    static let captureMs: Int64 = 1000
    /// A chunk is closed and sent this long after its first frame...
    static let chunkMs: Int64 = 10_000
    /// ...or once it holds this many frames.
    static let maxFrames = 30
    /// Unsent chunks kept in memory; the oldest is dropped beyond this.
    static let maxUnsent = 3
    /// Chunks per recording: seq runs 0...299, then the recording stops.
    static let maxSeq = 300
    /// The largest body /v1/app/replay takes, in bytes.
    static let maxBody = 256 * 1024
    /// Bytes kept free in a chunk for its other fields and its taps.
    static let headerRoom = 16 * 1024
    /// Taps kept per chunk (more taps in 10 seconds are dropped, keeping the body small).
    static let maxTaps = 200
    /// Nodes per frame (contract).
    static let maxNodes = 400
    /// Characters per text (contract).
    static let maxText = 200
    /// The longest screen name sent (contract).
    static let maxScreen = 100
    /// The wait before the one retry of a chunk that got no answer, 408, 429 or 5xx.
    static let retryMs: Int64 = 10_000
    /// The longest Retry-After honoured (an hour).
    static let maxRetryAfterMs: Int64 = 60 * 60 * 1000

    /// A chunk waiting to be uploaded: its JSON body, the session it records and its retry state. A class, so the
    /// answer of an upload can find its chunk again even after the buffer changed.
    private final class Outgoing {
        /// The encoded body sent to /v1/app/replay.
        let body: Data
        /// The session this chunk records ("sid"), for a 410 answer.
        let sid: String
        /// How often it was tried and failed in a way worth one retry (0 or 1).
        var tries = 0
        /// Not tried again before this time (ms epoch).
        var notBefore: Int64 = 0

        /// Makes a chunk from its encoded `body` and the session `sid` it records.
        init(body: Data, sid: String) {
            self.body = body
            self.sid = sid
        }
    }

    /// The chunk being filled: its frames and taps (already as JSON), when its first frame was taken and its size.
    private final class OpenChunk {
        /// The frames, each `{"at", "s", "n"}`.
        var frames: [[String: Any]] = []
        /// The taps, each `{"at", "x", "y"}`.
        var taps: [[String: Any]] = []
        /// When the first frame was taken (ms epoch).
        let started: Int64
        /// The frames' size as JSON, in bytes.
        var bytes = 0

        /// Makes an empty chunk whose first frame was taken at `started`.
        init(started: Int64) {
            self.started = started
        }
    }

    /// The recording of one session in this app run: its IDs, its start ("st") and the next chunk's "seq". It is
    /// kept when the buffer is dropped, so if capture of the same session starts again (consent given again, say)
    /// its chunks go on with the next seq instead of repeating seq 0.
    private struct Recording {
        /// The session ("sid").
        let sid: String
        /// The visitor ("vid").
        let vid: String
        /// Recording start, ms epoch ("st").
        let st: Int64
        /// The next chunk's sequence number ("seq").
        var seq: Int
    }

    /// The last frame kept, and the settings it was last seen with.
    private struct StillFrame {
        /// The frame as sent: `{"at", "s", "n"}` and, with outlines, `"ol"`.
        let frame: [String: Any]
        /// The frame's size as JSON, in bytes.
        let bytes: Int
        /// When it was taken (ms epoch).
        let at: Int64
        /// The settings it was last seen with: under others the screen may look different.
        var settings: ReplaySettings
    }

    private let deps: ReplayDependencies
    /// This app launch's "tab" ID: 8 hexadecimal characters.
    let tab: String
    private var site = ""
    private var app = ""
    private var endpoint: URL?
    /// The settings in force: the latest /v1/app answer's, or the ones saved by an earlier run. nil: replay off.
    private(set) var settings: ReplaySettings?
    /// True once the person agreed to replay (in this app run or an earlier one).
    /// True once the site answered in this run: settings kept from an earlier one don't allow taps.
    private var answered = false
    private(set) var consent: Bool
    private var optedOut = false
    /// True after a 404: the route is off, so nothing more is recorded in this app run.
    private var stoppedForRun = false
    /// Sessions a 410 answer (or the 300-chunk limit) stopped.
    private var stoppedSessions = Set<String>()
    /// True while the app is on screen; capture pauses in the background.
    private var active = true
    private var screenName = ""
    private var screenW = 0.0
    private var screenH = 0.0
    private var recording: Recording?
    private var open: OpenChunk?
    private var unsent: [Outgoing] = []
    /// When the last capture was asked for (nil: never).
    private var lastCapture: Int64?
    /// The last frame kept (screen name and nodes), to skip a frame when nothing changed.
    private var lastScreen: String?
    private var lastNodes: [ReplayNode]?
    /// The same frame as it was sent, for a tap on a screen that has stood still since its chunk was closed.
    private var still: StillFrame?
    /// True while a capture is on its way (the main thread may be slow; captures never overlap).
    private var capturing = false
    /// True while a chunk is on its way; chunks go one at a time, in order.
    private var uploading = false
    /// Bumped whenever the buffer is dropped, so a capture or upload in flight can tell its result is stale.
    private var generation = 0
    /// Called once nothing is being uploaded (the background send, tests).
    private var idleWaiters: [() -> Void] = []

    /// Makes a controller that records nothing until configured, consented and switched on by the site. Reads the
    /// settings and consent saved by earlier app runs.
    init(deps: ReplayDependencies) {
        self.deps = deps
        self.tab = deps.randomHex(8)
        self.settings = deps.prefs.loadSettings()
        // Text stays hidden, and SwiftUI grey, until the site answers in this run: it may have been switched off since.
        self.settings?.maskText = true
        self.settings?.outlines = false
        self.consent = deps.prefs.loadConsent()
    }

    /// Number of chunks waiting to be uploaded (for tests).
    var unsentChunks: Int { unsent.count }

    /// Sets (or changes) the site, app and host. A different site or app drops what was recorded for the old one.
    func configure(site: String, app: String, host: String) {
        if !self.site.isEmpty && (site != self.site || app != self.app) { drop() }
        if site != self.site {
            // The old site's settings don't say what this one shows.
            answered = false
            settings?.maskText = true
            settings?.outlines = false
        }
        self.site = site
        self.app = app
        endpoint = URL(string: host + "/v1/app/replay")
    }

    /// True when replay could record now (configured, consent given, settings on, not opted out or stopped). The
    /// SDK runs its one-second timer only while this is true.
    var wanted: Bool {
        !site.isEmpty && consent && !optedOut && !stoppedForRun && settings?.on == true
    }

    /// Takes the `replay` field of a 2xx /v1/app answer (nil when the field is absent): keeps it in memory and in
    /// UserDefaults. Off (or absent) stops recording at once and drops what wasn't sent; so does a new sample that
    /// leaves out the session being recorded.
    func applySettings(_ raw: Any?) {
        let next = ReplaySettings.parse(raw)
        settings = next
        answered = true
        deps.prefs.saveSettings(next)
        guard let s = next, s.on else {
            drop()
            return
        }
        if let rec = recording, !ReplaySampling.isSampled(sid: rec.sid, sample: s.sample) { drop() }
    }

    /// The app's consent: true allows recording (kept between runs); false stops it at once and drops the buffer.
    func setConsent(_ consent: Bool) {
        self.consent = consent
        deps.prefs.saveConsent(consent)
        if !consent { drop() }
    }

    /// The person's opt-out: true stops recording at once and drops the buffer; false allows it again (consent and
    /// the site's settings still apply).
    func setOptedOut(_ out: Bool) {
        optedOut = out
        if out { drop() }
    }

    /// The SDK's reset(): drops the buffer. The next session (reset() also ends the session) gets a new recording.
    func reset() {
        drop()
    }

    /// The screen the app shows now (the name passed to `Analytics.screen`), cut to 100 characters.
    func setScreen(_ name: String) {
        screenName = Self.cut(name, Self.maxScreen)
    }

    /// The screen's size in points ("sw", "sh"). Each snapshot also sets it.
    func setScreenSize(width: Double, height: Double) {
        screenW = Self.num(width) ?? 0
        screenH = Self.num(height) ?? 0
    }

    /// True while the app is on screen; capture pauses in the background.
    func setActive(_ active: Bool) {
        self.active = active
    }

    /// A finger that went down at (x, y) screen points at time `at` (ms epoch), with `screen` as it was at that
    /// moment. Kept only while a chunk is being recorded and only when it can't give away what was typed: a tap on
    /// anything grey (a keypad, a private area, a web view), or on a screen that was cut short, is dropped.
    func addTap(x: Double, y: Double, at: Int64, screen: ReplaySnapshot) {
        let outlined = !screen.outlines.isEmpty
        guard answered, !outlined || settings?.outlines == true, ReplayPrivacy.tapAllowed(screen, x: x, y: y)
        else { return }
        let before = open
        guard let px = Self.num(x), let py = Self.num(y), recordingNow() else { return }
        // recordingNow() may have closed the open chunk (a new session): only add to the chunk still open.
        guard self.open === before else { return }
        // A tap from before this recording began belongs to no chunk of it.
        guard let start = recording?.st, at >= start, let open = before ?? reopen(at: at) else { return }
        guard open.taps.count < Self.maxTaps else { return }
        var tap: [String: Any] = ["at": at, "x": px, "y": py]
        // Marks a tap judged by an outline: its frame may be in an earlier chunk.
        if outlined { tap["ol"] = 1 }
        open.taps.append(tap)
    }

    /// The timer's step (about once a second): closes a chunk that is due, uploads what may be uploaded, then asks
    /// for a frame when a second has passed since the last one.
    func tick() {
        let now = deps.clock()
        if let open = open, open.frames.count >= Self.maxFrames || now - open.started >= Self.chunkMs {
            close()
        }
        upload()
        if active && !capturing {
            let due = lastCapture.map { deps.clock() - $0 >= Self.captureMs } ?? true
            if due { captureFrame() }
        }
    }

    /// Going to the background (or the app's flush()): closes the open chunk and uploads what may be uploaded now.
    func flush() {
        close()
        upload()
    }

    /// Runs `body` once nothing is being uploaded (at once when nothing is).
    func whenIdle(_ body: @escaping () -> Void) {
        if uploading { idleWaiters.append(body) } else { body() }
    }

    // MARK: internals

    /// Drops every unsent frame, tap and chunk. A capture or upload on its way finds out by `generation`.
    private func drop() {
        generation += 1
        open = nil
        unsent.removeAll()
        lastScreen = nil
        lastNodes = nil
        still = nil
    }

    /// True when the session the events are in now may be recorded; starts its recording when it is new.
    private func recordingNow() -> Bool {
        guard wanted, let s = settings else { return false }
        let ids = deps.session()
        guard !ids.sid.isEmpty, !ids.vid.isEmpty, !stoppedSessions.contains(ids.sid),
              ReplaySampling.isSampled(sid: ids.sid, sample: s.sample)
        else { return false }
        if recording?.sid != ids.sid {
            // A new session: what was recorded under the last one is still sent under it.
            close()
            recording = Recording(sid: ids.sid, vid: ids.vid, st: deps.clock(), seq: 0)
            lastScreen = nil
            lastNodes = nil
            still = nil
        }
        return true
    }

    /// Asks for a frame and keeps it, when it comes back, if the screen changed.
    private func captureFrame() {
        guard recordingNow(), let s = settings else { return }
        let gen = generation
        lastCapture = deps.clock()
        capturing = true
        deps.capture(s.maskText, s.outlines) { [weak self] snapshot in
            guard let self = self else { return }
            self.capturing = false
            self.addSnapshot(snapshot, generation: gen)
        }
    }

    /// Adds a captured frame. Thrown away when the buffer was dropped while the screen was being read (consent
    /// withdrawn, opted out, reset) or recording isn't allowed any more; skipped when nothing changed.
    private func addSnapshot(_ snapshot: ReplaySnapshot?, generation gen: Int) {
        guard let snapshot = snapshot, gen == generation, recordingNow(), let s = settings else { return }
        if !snapshot.outlines.isEmpty && !s.outlines { return } // switched off meanwhile
        if snapshot.width > 0 && snapshot.height > 0 { setScreenSize(width: snapshot.width, height: snapshot.height) }
        // Too much on it to look for keypads: one grey box, like a screen that was cut short.
        let shown = ReplayPrivacy.hideKeypads(Self.clean(snapshot.nodes, maskText: s.maskText))
            ?? [ReplayNode(kind: .grey, x: 0, y: 0, w: snapshot.width, h: snapshot.height)]
        let nodes = shown.map { $0.sent }
        if lastScreen == screenName && lastNodes == nodes {
            still?.settings = s // it looks the same under these
            return
        }
        lastScreen = screenName
        lastNodes = nodes
        still = nil
        let at = deps.clock()
        var frame: [String: Any] = ["at": at, "s": screenName, "n": nodes.map { $0.json }]
        // Marks a frame with outlines, so the server can make it grey when the site has turned them off since.
        if !snapshot.outlines.isEmpty { frame["ol"] = 1 }
        guard let encoded = try? JSONSerialization.data(withJSONObject: frame) else { return }
        let bytes = encoded.count + 1
        let room = Self.maxBody - Self.headerRoom
        if bytes > room { return } // one frame bigger than a chunk may be: skipped
        if let open = open, open.bytes + bytes > room { close() }
        guard recording != nil else { return }
        let chunk: OpenChunk
        if let existing = open {
            chunk = existing
        } else {
            chunk = OpenChunk(started: deps.clock())
            open = chunk
        }
        chunk.frames.append(frame)
        chunk.bytes += bytes
        still = StillFrame(frame: frame, bytes: bytes, at: at, settings: s)
        if chunk.frames.count >= Self.maxFrames { close() }
    }

    /// Opens a chunk for a tap at time `at` on a screen that hasn't changed since its chunk was closed: it starts with
    /// that same frame again, because a chunk needs one. nil when there is none, or when the app has gone to another
    /// screen or the site changed its settings since (the next frame isn't taken yet).
    private func reopen(at: Int64) -> OpenChunk? {
        guard let still = still, at >= still.at, still.settings == settings, lastScreen == screenName else { return nil }
        let chunk = OpenChunk(started: deps.clock())
        var frame = still.frame
        frame["at"] = at
        chunk.frames.append(frame)
        chunk.bytes = still.bytes
        open = chunk
        return chunk
    }

    /// Turns the open chunk into an upload, keeping at most `maxUnsent`; stops the recording after seq 299.
    private func close() {
        guard let chunk = open else { return }
        open = nil
        guard var rec = recording, !chunk.frames.isEmpty, rec.seq < Self.maxSeq else { return }
        let seq = rec.seq
        rec.seq += 1
        recording = rec
        if rec.seq >= Self.maxSeq { stoppedSessions.insert(rec.sid) }
        let body: [String: Any] = [
            "wv": 1, "site": site, "app": app, "sid": rec.sid, "vid": rec.vid, "tab": tab, "seq": seq, "st": rec.st,
            "os": deps.os, "lib": "ios", "sv": "1.6.0", "sw": screenW, "sh": screenH,
            "frames": chunk.frames, "taps": chunk.taps,
        ]
        guard JSONSerialization.isValidJSONObject(body), let data = try? JSONSerialization.data(withJSONObject: body),
              data.count <= Self.maxBody
        else { return }
        unsent.append(Outgoing(body: data, sid: rec.sid))
        while unsent.count > Self.maxUnsent { unsent.removeFirst() }
    }

    /// Uploads the first waiting chunk when it may be tried now; its answer (`finish`) goes on with the next.
    private func upload() {
        guard !uploading, let item = unsent.first, let url = endpoint else { return }
        let now = deps.clock()
        guard now >= item.notBefore else { return }
        uploading = true
        let gen = generation
        deps.send(url, item.body) { [weak self] answer in
            self?.finish(item, answer: answer, sentAt: now, generation: gen)
        }
    }

    /// Handles one chunk's answer. 2xx: done. 410: stop this session and drop the buffer. 404: stop for this app
    /// run. No answer, 408, 429 or 5xx: retry once after 10 s (or the Retry-After, at most an hour), then drop.
    /// 400, 413 and any other answer: drop the chunk. Then the next chunk goes, if it may.
    private func finish(_ item: Outgoing, answer: ReplayAnswer?, sentAt: Int64, generation gen: Int) {
        uploading = false
        defer {
            if !uploading {
                let waiting = idleWaiters
                idleWaiters = []
                waiting.forEach { $0() }
            }
        }
        // The buffer was dropped while this chunk was on its way: only what was recorded since is left.
        guard gen == generation else {
            upload()
            return
        }
        let code = answer?.code
        if code == 410 {
            stoppedSessions.insert(item.sid)
            drop()
            return
        }
        if code == 404 {
            stoppedForRun = true
            drop()
            return
        }
        let retryable = code.map { $0 == 408 || $0 == 429 || $0 >= 500 } ?? true
        if retryable && item.tries == 0 {
            item.tries = 1
            let asked = min(max(answer?.retryAfterMs ?? 0, 0), Self.maxRetryAfterMs)
            item.notBefore = sentAt + max(Self.retryMs, asked)
            return
        }
        // Done (2xx), refused (400, 413, other 4xx) or failed twice: this chunk is finished either way.
        if let i = unsent.firstIndex(where: { $0 === item }) { unsent.remove(at: i) }
        upload()
    }

    /// Keeps only what the contract allows and enforces the privacy rules a second time: finite numbers rounded to
    /// one decimal, positive sizes, valid colours, text only on "text" nodes, only when `maskText` is off, at most
    /// 200 characters; at most 400 nodes.
    static func clean(_ nodes: [ReplayNode], maskText: Bool) -> [ReplayNode] {
        var out: [ReplayNode] = []
        for node in nodes {
            if out.count >= maxNodes { break }
            guard let x = num(node.x), let y = num(node.y), let w = num(node.w), let h = num(node.h), w > 0, h > 0
            else { continue }
            var n = ReplayNode(kind: node.kind, x: x, y: y, w: w, h: h)
            n.uncut = node.uncut
            if let bg = node.bg, isColour(bg) { n.bg = bg }
            if let fg = node.fg, isColour(fg) { n.fg = fg }
            if let r = node.r.flatMap(num), r > 0 { n.r = r }
            if let fs = node.fs.flatMap(num), fs > 0 { n.fs = fs }
            if node.kind == .text, !maskText, let tx = node.tx, !tx.isEmpty { n.tx = cut(tx, maxText) }
            out.append(n)
        }
        return out
    }

    /// `v` rounded to one decimal place, or nil when it isn't a finite number.
    static func num(_ v: Double) -> Double? {
        guard v.isFinite else { return nil }
        return (v * 10).rounded() / 10
    }

    /// True for a colour the contract allows: "#rrggbb" or "#rrggbbaa".
    static func isColour(_ s: String) -> Bool {
        let chars = Array(s.utf8)
        guard chars.count == 7 || chars.count == 9, chars[0] == UInt8(ascii: "#") else { return false }
        // ASCII 0-9 are 48-57, a-f 97-102, A-F 65-70.
        let digits: ClosedRange<UInt8> = 48...57
        let lower: ClosedRange<UInt8> = 97...102
        let upper: ClosedRange<UInt8> = 65...70
        return chars.dropFirst().allSatisfy { digits.contains($0) || lower.contains($0) || upper.contains($0) }
    }

    /// `text` cut to at most `n` characters (Unicode code points, as the service counts them).
    static func cut(_ text: String, _ n: Int) -> String {
        let scalars = text.unicodeScalars
        if scalars.count <= n { return text }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars.prefix(n))
        return String(view)
    }
}
