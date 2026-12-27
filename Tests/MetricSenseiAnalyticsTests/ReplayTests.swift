// Tests for session replay's controller (Replay.swift): when it records (settings, consent, sampling, opt-out),
// cadence and chunking, the chunk body's fields, the in-memory buffer and every upload answer the contract lists.
// A fake clock, a fake screen capture and a fake network stand in for the app, and everything runs on the test's
// thread. They match the React Native SDK's src/__tests__/replay.test.ts case for case, plus the shared sampling
// vectors (Resources/hash_vectors.json, a copy of ms-analytics tests/data/app_sdk/hash_vectors.json).

import XCTest
@testable import MetricSenseiAnalytics

/// Replay's saved settings and consent, in memory.
final class FakeReplayPrefs: ReplayPrefs {
    /// The settings an earlier run "saved", then the latest saved.
    var settings: ReplaySettings?
    /// The consent an earlier run "saved", then the latest saved.
    var consent: Bool
    /// How many times settings were saved.
    var settingsSaves = 0
    /// How many times consent was saved.
    var consentSaves = 0

    /// Starts as if an earlier run had saved `settings` and `consent`.
    init(settings: ReplaySettings?, consent: Bool) {
        self.settings = settings
        self.consent = consent
    }

    /// Returns the saved settings.
    func loadSettings() -> ReplaySettings? { settings }

    /// Saves the settings.
    func saveSettings(_ settings: ReplaySettings?) {
        self.settings = settings
        settingsSaves += 1
    }

    /// Returns the saved consent.
    func loadConsent() -> Bool { consent }

    /// Saves the consent.
    func saveConsent(_ consent: Bool) {
        self.consent = consent
        consentSaves += 1
    }
}

final class ReplayTests: XCTestCase {
    /// Session IDs with known buckets: "0" x 32 is bucket 42, "f" x 32 is bucket 86, "1" x 32 is bucket 54.
    static let sid42 = String(repeating: "0", count: 32)
    static let sid86 = String(repeating: "f", count: 32)
    static let sid54 = String(repeating: "1", count: 32)
    static let vid = String(repeating: "a", count: 32)
    static let on = ReplaySettings(on: true, sample: 100, maskText: false)

    var now: Int64 = 0
    var sid = ""
    var captures = 0
    var counter = 0
    /// What the fake capture returns next; a closure so each capture can differ.
    var frame: () -> ReplaySnapshot? = { nil }
    /// Every body the fake network received, decoded, with its size in bytes.
    var sent: [(url: URL, body: [String: Any], size: Int)] = []
    /// What the fake network answers (nil: no answer, like being offline).
    var answer: ReplayAnswer? = ReplayAnswer(code: 202)
    var prefs: FakeReplayPrefs!
    var replay: ReplayController!

    override func setUp() {
        super.setUp()
        now = 1_700_000_000_000
        sid = Self.sid42
        captures = 0
        counter = 0
        frame = { [unowned self] in self.screen(with: "label \(self.nextNumber())") }
        sent = []
        answer = ReplayAnswer(code: 202)
        replay = make(Self.on, consent: true)
    }

    /// The next number of a counter, so frames built from it always differ.
    func nextNumber() -> Int {
        counter += 1
        return counter
    }

    /// A screen with a white background and one text whose text is `label` (a new label is a changed screen).
    func screen(with label: String) -> ReplaySnapshot {
        ReplaySnapshot(
            nodes: [
                ReplayNode(kind: .box, x: 0, y: 0, w: 390, h: 844, bg: "#ffffff"),
                ReplayNode(kind: .text, x: 16, y: 60, w: 200, h: 20, fg: "#111111", fs: 17, tx: label),
            ],
            width: 390, height: 844)
    }

    /// A controller with this test's fakes, as if `settings` and `consent` were saved by an earlier run.
    func make(_ settings: ReplaySettings?, consent: Bool) -> ReplayController {
        let prefs = FakeReplayPrefs(settings: settings, consent: consent)
        self.prefs = prefs
        let deps = ReplayDependencies(
            clock: { [unowned self] in self.now },
            capture: { [unowned self] _, _, done in
                self.captures += 1
                done(self.frame())
            },
            send: { [unowned self] url, body, done in
                let json = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:]
                self.sent.append((url: url, body: json, size: body.count))
                done(self.answer)
            },
            session: { [unowned self] in (sid: self.sid, vid: ReplayTests.vid) },
            prefs: prefs,
            os: "iOS",
            randomHex: { count in String(repeating: "1", count: count) }
        )
        let r = ReplayController(deps: deps)
        r.configure(site: "MS-APP00001", app: "com.acme.shop", host: "https://h")
        // The site's answer in this run.
        if let s = settings { r.applySettings(["on": s.on, "sample": s.sample, "maskText": s.maskText] as [String: Any]) }
        r.setScreenSize(width: 390, height: 844)
        r.setScreen("Home")
        return r
    }

    /// Runs `seconds` timer ticks, one second apart.
    func run(_ seconds: Int) {
        for _ in 0..<seconds {
            replay.tick()
            now += 1000
        }
    }

    /// The frames of a sent body.
    func frames(_ body: [String: Any]) -> [[String: Any]] {
        (body["frames"] as? [[String: Any]]) ?? []
    }

    /// The "seq" of each body sent so far.
    var seqs: [Int] { sent.compactMap { $0.body["seq"] as? Int } }

    func testAChunkGoesOutAfterTenSecondsWithExactlyTheContractsFields() {
        run(11)
        XCTAssertEqual(sent.count, 1)
        let body = sent[0].body
        XCTAssertEqual(sent[0].url.absoluteString, "https://h/v1/app/replay")
        XCTAssertEqual(
            body.keys.sorted(),
            ["app", "frames", "lib", "os", "seq", "sh", "sid", "site", "st", "sv", "sw", "tab", "taps", "vid", "wv"])
        XCTAssertEqual(body["wv"] as? Int, 1)
        XCTAssertEqual(body["site"] as? String, "MS-APP00001")
        XCTAssertEqual(body["app"] as? String, "com.acme.shop")
        XCTAssertEqual(body["sid"] as? String, Self.sid42)
        XCTAssertEqual(body["vid"] as? String, Self.vid)
        XCTAssertEqual(body["tab"] as? String, "11111111")
        XCTAssertEqual(body["seq"] as? Int, 0)
        XCTAssertEqual((body["st"] as? NSNumber)?.int64Value, 1_700_000_000_000)
        XCTAssertEqual(body["os"] as? String, "iOS")
        XCTAssertEqual(body["lib"] as? String, "ios")
        XCTAssertEqual(body["sv"] as? String, "1.6.0")
        XCTAssertEqual(body["sw"] as? Double, 390)
        XCTAssertEqual(body["sh"] as? Double, 844)
        let f = frames(body)
        XCTAssertEqual(f.count, 10)
        XCTAssertEqual(f[0].keys.sorted(), ["at", "n", "s"])
        XCTAssertEqual(f[0]["s"] as? String, "Home")
        let at0 = (f[0]["at"] as? NSNumber)?.int64Value ?? 0
        let at1 = (f[1]["at"] as? NSNumber)?.int64Value ?? 0
        XCTAssertGreaterThanOrEqual(at1, at0 + 1000)
        let nodes = (f[0]["n"] as? [[String: Any]]) ?? []
        XCTAssertEqual(nodes.first?.keys.sorted(), ["bg", "h", "k", "w", "x", "y"])
        XCTAssertEqual(nodes.last?["tx"] as? String, "label 1")
    }

    func testConsentOffCapturesAndSendsNothing() {
        replay = make(Self.on, consent: false)
        run(30)
        XCTAssertEqual(captures, 0)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertFalse(replay.wanted)
    }

    func testFirstLaunchRecordsNothingUntilAnAnswerSaysOn() {
        replay = make(nil, consent: true)
        run(15)
        XCTAssertEqual(captures, 0)
        let raw: [String: Any] = ["on": true, "sample": 100, "maskText": false]
        replay.applySettings(raw)
        XCTAssertEqual(prefs.settings, Self.on)
        run(11)
        XCTAssertGreaterThan(captures, 0)
        XCTAssertEqual(sent.count, 1)
    }

    func testAnAnswerWithoutReplayOrWithOnFalseStopsAtOnceAndDropsTheBuffer() {
        run(5)
        replay.applySettings(nil)
        XCTAssertNil(prefs.settings)
        XCTAssertEqual(prefs.settingsSaves, 2) // on, then off
        run(20)
        XCTAssertTrue(sent.isEmpty)
        let onRaw: [String: Any] = ["on": true, "sample": 100, "maskText": false]
        replay.applySettings(onRaw)
        run(5)
        let offRaw: [String: Any] = ["on": false, "sample": 100, "maskText": false]
        replay.applySettings(offRaw)
        replay.flush()
        XCTAssertTrue(sent.isEmpty)
    }

    func testWithdrawingConsentStopsAtOnceDropsUnsentChunksAndIsKept() {
        answer = nil // offline: chunks wait in memory
        run(25)
        XCTAssertGreaterThan(replay.unsentChunks, 0)
        replay.setConsent(false)
        XCTAssertFalse(prefs.consent)
        XCTAssertEqual(prefs.consentSaves, 1)
        XCTAssertEqual(replay.unsentChunks, 0)
        let before = captures
        answer = ReplayAnswer(code: 202)
        run(30)
        XCTAssertEqual(captures, before)
        sent = []
        replay.flush()
        XCTAssertTrue(sent.isEmpty)
    }

    func testOptOutAndResetDropTheBuffer() {
        answer = nil
        run(25)
        replay.setOptedOut(true)
        XCTAssertEqual(replay.unsentChunks, 0)
        XCTAssertFalse(replay.wanted)
        let before = captures
        run(5)
        XCTAssertEqual(captures, before)
        replay.setOptedOut(false)
        run(25)
        XCTAssertGreaterThan(replay.unsentChunks, 0)
        replay.reset()
        XCTAssertEqual(replay.unsentChunks, 0)
    }

    func testAFrameWithAnOutlineIsMarkedAndAnyOtherIsNot() {
        replay.applySettings(["on": true, "sample": 100, "maskText": false, "outlines": true] as [String: Any])
        run(1)
        frame = { [unowned self] in
            var screen = self.screen(with: "outlined")
            screen.outlines = [ReplayOutline(area: screen.nodes[0], nodes: [], unknown: [])]
            return screen
        }
        run(1)
        replay.flush()
        let frames = sent.first?.body["frames"] as? [[String: Any]]
        XCTAssertEqual(frames?.map { $0["ol"] as? Int }, [nil, 1])
    }

    func testAFrameCapturedWhileConsentWasWithdrawnIsThrownAway() {
        frame = { [unowned self] in
            self.replay.setConsent(false)
            return self.screen(with: "late")
        }
        run(1)
        replay.setConsent(true)
        frame = { nil }
        replay.flush()
        XCTAssertTrue(sent.isEmpty)
    }

    func testSamplingRecordsASessionOnlyWhenItsBucketIsBelowTheSample() {
        replay = make(ReplaySettings(on: true, sample: 42, maskText: false), consent: true) // bucket 42: not recorded
        run(12)
        XCTAssertEqual(captures, 0)
        replay = make(ReplaySettings(on: true, sample: 43, maskText: false), consent: true)
        run(12)
        XCTAssertEqual(sent.count, 1)
        sent = []
        sid = Self.sid86 // a new session with bucket 86: not recorded at 43
        let before = captures
        run(12)
        XCTAssertEqual(captures, before)
    }

    func testFramesAreKeptAtMostOnceASecondAndOnlyWhenTheScreenChanged() {
        frame = { [unowned self] in self.screen(with: "same") }
        run(11)
        XCTAssertEqual(captures, 11)
        XCTAssertEqual(frames(sent[0].body).count, 1)
        replay.tick() // the same second as the last tick: no capture
        replay.tick()
        XCTAssertEqual(captures, 12)
        replay.setScreen("Cart") // a new screen name is a change even with the same nodes
        now += 1000
        replay.tick()
        replay.flush()
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(frames(sent[1].body).first?["s"] as? String, "Cart")
    }

    func test410StopsThisSessionAndDropsTheBufferANewSessionRecordsAgain() {
        answer = nil
        run(11) // chunk 0 waits for its retry
        answer = ReplayAnswer(code: 410)
        run(11) // the retry gets 410
        XCTAssertEqual(replay.unsentChunks, 0)
        let n = sent.count
        let before = captures
        run(25)
        XCTAssertEqual(captures, before)
        XCTAssertEqual(sent.count, n)
        answer = ReplayAnswer(code: 202)
        sid = Self.sid54
        run(11)
        XCTAssertEqual(sent.count, n + 1)
        XCTAssertEqual(sent[n].body["seq"] as? Int, 0)
        XCTAssertEqual(sent[n].body["sid"] as? String, Self.sid54)
    }

    func test404StopsReplayForThisAppRun() {
        answer = ReplayAnswer(code: 404)
        run(11)
        XCTAssertEqual(sent.count, 1)
        XCTAssertFalse(replay.wanted)
        sid = Self.sid54
        run(30)
        XCTAssertEqual(sent.count, 1)
    }

    func test400And413DropJustThatChunk() {
        answer = ReplayAnswer(code: 413)
        run(11)
        XCTAssertEqual(replay.unsentChunks, 0)
        answer = ReplayAnswer(code: 202)
        run(10)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[1].body["seq"] as? Int, 1)

        answer = ReplayAnswer(code: 400)
        run(10)
        XCTAssertEqual(sent.count, 3)
        XCTAssertEqual(replay.unsentChunks, 0)
        XCTAssertTrue(replay.wanted)
    }

    func testNoAnswer408429Or5xxRetryOnceAfterTenSecondsOrRetryAfterThenDrop() {
        answer = ReplayAnswer(code: 503)
        run(11)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(replay.unsentChunks, 1)
        run(9) // the retry waits 10 s
        XCTAssertEqual(seqs.filter { $0 == 0 }.count, 1)
        run(2)
        XCTAssertEqual(seqs.filter { $0 == 0 }.count, 2) // retried once
        run(30)
        XCTAssertEqual(seqs.filter { $0 == 0 }.count, 2) // and then dropped

        replay = make(Self.on, consent: true)
        sent = []
        answer = ReplayAnswer(code: 429, retryAfterMs: 20_000)
        run(11)
        answer = ReplayAnswer(code: 202)
        run(15)
        XCTAssertEqual(seqs.filter { $0 == 0 }.count, 1) // Retry-After not over yet
        run(10)
        XCTAssertEqual(seqs.filter { $0 == 0 }.count, 2)

        replay = make(Self.on, consent: true)
        sent = []
        answer = ReplayAnswer(code: 408)
        run(11)
        XCTAssertEqual(replay.unsentChunks, 1)
        answer = nil
        run(10)
        XCTAssertEqual(seqs.filter { $0 == 0 }.count, 2)
    }

    func testAtMostThreeUnsentChunksAreKeptTheOldestDropped() {
        answer = ReplayAnswer(code: 503, retryAfterMs: 3_600_000) // the first chunk blocks the line for an hour
        run(60)
        XCTAssertEqual(replay.unsentChunks, ReplayController.maxUnsent)
    }

    func testBackgroundFlushSendsTheOpenChunkAtOnce() {
        run(3)
        XCTAssertTrue(sent.isEmpty)
        replay.setActive(false)
        replay.flush()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(frames(sent[0].body).count, 3)
        let before = captures
        run(5) // paused while in the background
        XCTAssertEqual(captures, before)
    }

    func testTheRecordingStopsAfterSeq299() {
        for _ in 0..<305 {
            run(1)
            replay.flush()
        }
        XCTAssertEqual(seqs.max(), 299)
        XCTAssertEqual(seqs.count, 300)
    }

    func testANewSessionStartsANewRecordingAtSeq0WithItsOwnStartTime() {
        run(11)
        sid = Self.sid54
        let start = now
        run(11)
        let last = sent[sent.count - 1].body
        XCTAssertEqual(last["sid"] as? String, Self.sid54)
        XCTAssertEqual(last["seq"] as? Int, 0)
        XCTAssertEqual((last["st"] as? NSNumber)?.int64Value, start)
    }

    func testTheSameSessionGoesOnWithTheNextSeqAfterConsentIsGivenAgain() {
        run(11)
        XCTAssertEqual(seqs, [0])
        replay.setConsent(false)
        replay.setConsent(true)
        run(11)
        XCTAssertEqual(seqs, [0, 1], "seq 0 is never sent twice for one session and launch")
        XCTAssertEqual((sent[1].body["st"] as? NSNumber)?.int64Value, 1_700_000_000_000)
    }

    /// A finger going down now at (x, y) on `nodes` over a white background.
    func tap(_ x: Double, _ y: Double, on nodes: [ReplayNode] = [], whole: Bool = true) {
        replay.addTap(x: x, y: y, at: now, screen: screen(of: nodes, whole: whole))
    }

    /// A screen of `nodes` over a white background.
    func screen(of nodes: [ReplayNode], whole: Bool = true) -> ReplaySnapshot {
        let back = ReplayNode(kind: .box, x: 0, y: 0, w: 390, h: 844, bg: "#ffffff")
        return ReplaySnapshot(nodes: [back] + nodes, width: 390, height: 844, whole: whole)
    }

    /// A PIN pad: 1 to 9 in three rows and the 0 under the 8; the key `pressed` is darker.
    func pad(pressed: Int? = nil) -> [ReplayNode] {
        (0..<10).map { i in
            let column = i == 9 ? 1 : i % 3
            return ReplayNode(
                kind: .box, x: 45 + Double(column) * 110, y: 400 + Double(i / 3) * 90, w: 80, h: 80,
                bg: i == pressed ? "#999999" : "#eeeeee")
        }
    }

    /// The x of each tap in the first chunk sent.
    func sentTaps() -> [Double] {
        replay.flush()
        let taps = (sent[0].body["taps"] as? [[String: Any]]) ?? []
        return taps.compactMap { $0["x"] as? Double }
    }

    func testTapsOnAPinPadAreDroppedAlsoWhenItOpenedAfterTheLastFrame() {
        run(2)
        tap(85, 440, on: pad())
        tap(195, 710, on: pad()) // the 0
        tap(200, 100, on: pad()) // beside the pad: kept
        XCTAssertEqual(sentTaps(), [200])
    }

    func testATapOnAScreenThatStoodStillPastItsChunkIsKeptWithThatScreen() {
        frame = { [unowned self] in self.screen(of: self.pad()) }
        run(30)
        XCTAssertEqual(sent.count, 1, "a still screen makes one chunk")
        tap(85, 440, on: pad()) // on the pad: dropped, and makes no chunk
        replay.flush()
        XCTAssertEqual(sent.count, 1)
        let at = now
        tap(200, 100, on: pad())
        tap(201, 100, on: pad())
        replay.flush()
        XCTAssertEqual(seqs, [0, 1])
        let again = frames(sent[1].body)
        XCTAssertEqual(again.map { ($0["at"] as? NSNumber)?.int64Value }, [at])
        XCTAssertEqual(again.first?["n"] as? NSArray, frames(sent[0].body).first?["n"] as? NSArray)
        XCTAssertEqual((sent[1].body["taps"] as? [[String: Any]])?.map { $0["x"] as? Double }, [200, 201])
    }

    func testAStillScreenIsNotRepeatedForATapOnAnotherScreenOrUnderOtherSettings() {
        frame = { [unowned self] in self.screen(of: []) }
        run(30)
        replay.setScreen("Next") // its first frame isn't taken yet
        tap(100, 100)
        replay.setScreen("Home")
        replay.applySettings(["on": true, "sample": 100, "maskText": true] as [String: Any])
        tap(101, 100)
        replay.setConsent(false)
        replay.setConsent(true)
        tap(102, 100)
        replay.flush()
        XCTAssertEqual(sent.count, 1)
    }

    func testTapsOnAPrivateAreaACutScreenOrFromBeforeTheRecordingAreDropped() {
        run(2)
        tap(100, 100, on: [ReplayNode(kind: .grey, x: 50, y: 50, w: 100, h: 100)])
        tap(101, 100, whole: false)
        replay.addTap(x: 102, y: 100, at: now - 60_000, screen: screen(of: []))
        tap(103, 100)
        XCTAssertEqual(sentTaps(), [103])
    }

    func testAPinPadIsOneGreyBoxInTheFrameSoAPressedKeyNeverShows() {
        frame = { [unowned self] in self.screen(of: self.pad()) }
        run(2)
        frame = { [unowned self] in self.screen(of: self.pad(pressed: 4)) }
        run(2)
        replay.flush()
        let sentFrames = frames(sent[0].body)
        XCTAssertEqual(sentFrames.count, 1)
        let nodes = (sentFrames.first?["n"] as? [[String: Any]]) ?? []
        XCTAssertEqual(nodes.compactMap { $0["k"] as? String }, ["box", "grey"])
    }

    func testTheSharedCasesOfWhichTapsAreKept() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "tap_vectors", withExtension: "json"))
        let doc = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try XCTUnwrap(doc["cases"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 10)
        /// The number under `key`.
        func number(_ o: [String: Any], _ key: String) throws -> Double {
            try XCTUnwrap(o[key] as? NSNumber).doubleValue
        }
        for c in cases {
            let raw = try XCTUnwrap(c["nodes"] as? [[String: Any]])
            let screen = try raw.map { n in
                ReplayNode(
                    kind: try XCTUnwrap(ReplayNodeKind(rawValue: n["k"] as? String ?? "")),
                    x: try number(n, "x"), y: try number(n, "y"), w: try number(n, "w"), h: try number(n, "h"))
            }
            let nodes = try XCTUnwrap(ReplayPrivacy.hideKeypads(screen))
            for t in try XCTUnwrap(c["taps"] as? [[String: Any]]) {
                let kept = ReplayPrivacy.tapAllowed(nodes, x: try number(t, "x"), y: try number(t, "y"))
                XCTAssertEqual(kept, t["keep"] as? Bool, "\(c["name"] ?? ""): \(t)")
            }
        }
    }

    func testTapsAreKeptOnlyWhileRecordingInTheChunkBeingFilled() {
        tap(10, 10) // no open chunk yet: dropped
        run(2)
        tap(100.04, 200.06)
        replay.flush()
        let taps = (sent[0].body["taps"] as? [[String: Any]]) ?? []
        XCTAssertEqual(taps.count, 1)
        XCTAssertEqual((taps.first?["at"] as? NSNumber)?.int64Value, now)
        XCTAssertEqual(taps.first?["x"] as? Double, 100)
        XCTAssertEqual(taps.first?["y"] as? Double, 200.1)
    }

    func testNoTapIsKeptBeforeTheSiteAnsweredInThisRun() {
        // Settings and consent kept from an earlier run: frames are recorded, taps aren't yet.
        replay = ReplayController(deps: ReplayDependencies(
            clock: { [unowned self] in self.now }, capture: { [unowned self] _, _, done in done(self.frame()) },
            send: { [unowned self] url, body, done in
                let json = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:]
                self.sent.append((url: url, body: json, size: body.count))
                done(self.answer)
            },
            session: { [unowned self] in (sid: self.sid, vid: Self.vid) },
            prefs: FakeReplayPrefs(settings: Self.on, consent: true), os: "iOS",
            randomHex: { String(repeating: "1", count: $0) }))
        replay.configure(site: "MS-APP00001", app: "com.acme.shop", host: "https://h")
        run(2)
        tap(100, 100)
        replay.applySettings(["on": true, "sample": 100, "maskText": false] as [String: Any])
        tap(200, 100)
        replay.flush()
        XCTAssertEqual((sent[0].body["taps"] as? [[String: Any]])?.map { $0["x"] as? Double }, [200])
    }

    /// A screen that is one outline of a button.
    private func outlined() -> ReplaySnapshot {
        let area = ReplayNode(kind: .box, x: 0, y: 0, w: 390, h: 844)
        var key = ReplayNode(kind: .text, x: 80, y: 80, w: 64, h: 40)
        key.uncut = [81, 80, Double(50 + captures), 40]
        return ReplaySnapshot(
            nodes: [area, key], width: 390, height: 844,
            outlines: [ReplayOutline(area: area, nodes: [key], unknown: [])])
    }

    func testAnOutlineAndItsTapsAreMarkedAndStopWithTheSettingAndTheSite() {
        let on: [String: Any] = ["on": true, "sample": 100, "maskText": false, "outlines": true]
        replay = make(Self.on, consent: true)
        frame = { [unowned self] in self.outlined() }
        run(1) // the setting is off: such a frame isn't kept
        replay.applySettings(on)
        run(3) // where a hidden text really ends changes each time, and makes no new frame
        replay.addTap(x: 100, y: 100, at: now, screen: outlined())
        replay.addTap(x: 200, y: 400, at: now, screen: outlined()) // on nothing the outline shows
        replay.applySettings(["on": true, "sample": 100, "maskText": false] as [String: Any])
        replay.addTap(x: 101, y: 100, at: now, screen: outlined())
        replay.flush()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(frames(sent[0].body).map { $0["ol"] as? Int }, [1])
        let taps = sent[0].body["taps"] as? [[String: Any]]
        XCTAssertEqual(taps?.map { $0["x"] as? Double }, [100])
        XCTAssertEqual(taps?.map { $0["ol"] as? Int }, [1])
        // Another site: outlines and text wait for its own answer.
        replay.applySettings(on)
        replay.configure(site: "MS-APP00002", app: "com.acme.shop", host: "https://h")
        run(2)
        replay.flush()
        XCTAssertEqual(sent.count, 1)
    }

    func testAScreenWithTooMuchToLookThroughForKeypadsIsGreyAndKeepsNoTap() {
        // Labels in no order at all: every row asks for another grid, the most work there is.
        var seed = 7
        /// The next of a fixed list of numbers from 0 to 1.
        func next() -> Double {
            seed = (seed * 16807) % 2_147_483_647
            return Double(seed) / 2_147_483_647
        }
        let jumble = (0..<390).map { _ in
            ReplayNode(kind: .text, x: next() * 300, y: next() * 800, w: 10 + next() * 80, h: 16)
        }
        XCTAssertNil(ReplayPrivacy.hideKeypads(jumble))
        let screen = ReplaySnapshot(nodes: jumble, width: 390, height: 844)
        XCTAssertFalse(ReplayPrivacy.tapAllowed(screen, x: 380, y: 840))
        frame = { screen }
        run(2)
        replay.flush()
        let nodes = frames(sent[0].body).first?["n"] as? [[String: Any]]
        XCTAssertEqual(nodes?.map { $0["k"] as? String }, ["grey"])
    }

    func testMaskTextDropsEveryTextAndOnlyTextNodesEverCarryTx() {
        let raw = [
            ReplayNode(kind: .text, x: 0, y: 0, w: 10, h: 10, tx: "Hello"),
            ReplayNode(kind: .input, x: 0, y: 0, w: 10, h: 10, tx: "typed secret"),
            ReplayNode(kind: .secure, x: 0, y: 0, w: 10, h: 10, tx: "password"),
            ReplayNode(kind: .grey, x: 0, y: 0, w: 10, h: 10, tx: "web"),
        ]
        XCTAssertEqual(ReplayController.clean(raw, maskText: false).map { $0.tx }, ["Hello", nil, nil, nil])
        XCTAssertTrue(ReplayController.clean(raw, maskText: true).allSatisfy { $0.tx == nil })
    }

    func testTextStaysHiddenAfterALaunchUntilTheSiteAnswers() {
        let r = ReplayController(deps: ReplayDependencies(
            clock: { 0 }, capture: { _, _, done in done(nil) }, send: { _, _, _ in }, session: { (sid: "", vid: "") },
            prefs: FakeReplayPrefs(settings: ReplaySettings(on: true, sample: 100, maskText: false, outlines: true), consent: true),
            os: "iOS", randomHex: { String(repeating: "1", count: $0) }))
        XCTAssertEqual(r.settings, ReplaySettings(on: true, sample: 100, maskText: true))
        r.applySettings(["on": true, "sample": 100, "maskText": false] as [String: Any])
        XCTAssertEqual(r.settings?.maskText, false)
    }

    func testMaskTextFromTheSiteReachesTheCaptureAndTheFrames() {
        var asked: [Bool] = []
        let prefs = FakeReplayPrefs(settings: ReplaySettings(on: true, sample: 100, maskText: true), consent: true)
        let r = ReplayController(deps: ReplayDependencies(
            clock: { [unowned self] in self.now },
            capture: { [unowned self] maskText, _, done in
                asked.append(maskText)
                done(self.screen(with: "secret"))
            },
            send: { [unowned self] _, body, done in
                let json = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:]
                self.sent.append((url: URL(string: "https://h")!, body: json, size: body.count))
                done(ReplayAnswer(code: 202))
            },
            session: { [unowned self] in (sid: self.sid, vid: ReplayTests.vid) },
            prefs: prefs,
            os: "iOS",
            randomHex: { count in String(repeating: "1", count: count) }
        ))
        r.configure(site: "MS-APP00001", app: "com.acme.shop", host: "https://h")
        r.tick()
        r.flush()
        XCTAssertEqual(asked, [true])
        let nodes = (frames(sent[0].body).first?["n"] as? [[String: Any]]) ?? []
        XCTAssertEqual(nodes.count, 2)
        XCTAssertTrue(nodes.allSatisfy { $0["tx"] == nil })
    }

    func testNodesKeepOnlyTheContractsFieldsAndLimits() {
        let many = (0..<450).map { ReplayNode(kind: .box, x: Double($0), y: 0, w: 1, h: 1) }
        let nodes = ReplayController.clean(many, maskText: false)
        XCTAssertEqual(nodes.count, 400)
        XCTAssertEqual(nodes[0].json.keys.sorted(), ["h", "k", "w", "x", "y"])
        let odd = ReplayController.clean([
            ReplayNode(kind: .text, x: 1.234, y: 2, w: 3, h: 4, bg: "red", fg: "#00ff00", r: 4, fs: 12,
                       tx: String(repeating: "x", count: 300)),
            ReplayNode(kind: .box, x: .nan, y: 0, w: 1, h: 1),
            ReplayNode(kind: .box, x: 0, y: 0, w: 0, h: 1),
            ReplayNode(kind: .box, x: 0, y: .infinity, w: 1, h: 1),
        ], maskText: false)
        XCTAssertEqual(odd, [
            ReplayNode(kind: .text, x: 1.2, y: 2, w: 3, h: 4, fg: "#00ff00", r: 4, fs: 12,
                       tx: String(repeating: "x", count: 200)),
        ])
        XCTAssertTrue(ReplayController.isColour("#a1B2c3"))
        XCTAssertTrue(ReplayController.isColour("#a1b2c3d4"))
        XCTAssertFalse(ReplayController.isColour("#a1b2c"))
        XCTAssertFalse(ReplayController.isColour("#a1b2cg"))
    }

    func testSettingsAreReadSafely() throws {
        XCTAssertNil(ReplaySettings.parse(nil))
        XCTAssertNil(ReplaySettings.parse([1]))
        XCTAssertNil(ReplaySettings.parse("on"))
        XCTAssertEqual(ReplaySettings.parse(["outlines": true])?.outlines, true)
        let clamped: [String: Any] = ["on": true, "sample": 150, "maskText": "no"]
        XCTAssertEqual(ReplaySettings.parse(clamped), ReplaySettings(on: true, sample: 100, maskText: true))
        let wrong: [String: Any] = ["on": "yes"]
        XCTAssertEqual(ReplaySettings.parse(wrong), ReplaySettings(on: false, sample: 0, maskText: true))
        let negative: [String: Any] = ["on": true, "sample": -5.5, "maskText": false]
        XCTAssertEqual(ReplaySettings.parse(negative), ReplaySettings(on: true, sample: 0, maskText: false))
        // As it arrives from the network: JSON numbers and booleans.
        let data = Data(#"{"ok":true,"replay":{"on":true,"sample":42,"maskText":false}}"#.utf8)
        let answer = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(ReplaySettings.parse(answer["replay"]), ReplaySettings(on: true, sample: 42, maskText: false))
    }

    func testAChunkBodyStaysUnder256KB() {
        let big = String(repeating: "é", count: 150)
        frame = { [unowned self] in
            let nodes = (0..<400).map { i -> ReplayNode in
                ReplayNode(kind: .text, x: Double(i), y: Double(self.counter), w: 10, h: 10,
                           tx: big + String(self.nextNumber()))
            }
            return ReplaySnapshot(nodes: nodes, width: 390, height: 844)
        }
        run(11)
        replay.flush()
        XCTAssertGreaterThan(sent.count, 1)
        for s in sent {
            XCTAssertLessThanOrEqual(s.size, ReplayController.maxBody)
        }
    }

    func testTheSamplingHashMatchesThePlatformsVectors() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "hash_vectors", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let doc = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let vectors = try XCTUnwrap(doc["vectors"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(vectors.count, 10)
        for vector in vectors {
            let text = try XCTUnwrap(vector["text"] as? String)
            let bucket = try XCTUnwrap(vector["bucket"] as? Int)
            XCTAssertEqual(ReplaySampling.bucket(text), bucket, "bucket(\"\(text)\")")
        }
    }

    func testIsSampledUsesTheRPrefixAndClampsTheSample() {
        XCTAssertFalse(ReplaySampling.isSampled(sid: Self.sid42, sample: 42))
        XCTAssertTrue(ReplaySampling.isSampled(sid: Self.sid42, sample: 43))
        XCTAssertTrue(ReplaySampling.isSampled(sid: Self.sid86, sample: 100))
        XCTAssertTrue(ReplaySampling.isSampled(sid: Self.sid86, sample: 500))
        XCTAssertFalse(ReplaySampling.isSampled(sid: Self.sid42, sample: 0))
        XCTAssertFalse(ReplaySampling.isSampled(sid: Self.sid42, sample: .nan))
    }

    func testCutCountsCharactersNotBytes() {
        XCTAssertEqual(ReplayController.cut("abc", 2), "ab")
        XCTAssertEqual(ReplayController.cut("ééé", 2), "éé")
        XCTAssertEqual(ReplayController.cut("short", 100), "short")
    }
}
