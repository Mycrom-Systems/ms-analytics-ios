# Metric Sensei Analytics for iOS

Screens, events, sessions and revenue from an iOS app into Metric Sensei Analytics, plus session replay (a
wireframe of the screen, never pixels) when the site has it on and the person agreed.

## Install (Swift Package Manager)
In Xcode: File > Add Package Dependencies > `https://github.com/Mycrom-Systems/ms-analytics-ios`.

## Use
1. In Metric Sensei, add the app under the client's Data sources > Websites & Apps (iOS app, with its bundle ID) and
   turn Analytics on for it. Note its site ID (`MS-XXXXXXXX`).
2. In the app:

```swift
import MetricSenseiAnalytics

Analytics.shared.configure(siteId: "MS-XXXXXXXX")
Analytics.shared.screen("Home")
Analytics.shared.track("Purchase", props: ["plan": "pro"], revenue: 49.9, currency: "USD")
```

Other calls:
- `Analytics.shared.reset()`: forget the visitor ID and end the session (call it when someone signs out).
- `Analytics.shared.flush()`: send now (also done by itself when the app goes to the background).
- `Analytics.shared.optOut()` / `Analytics.shared.optIn()`: the person's opt-out, kept between app runs. While
  opted out nothing is tracked or recorded; opting out drops waiting events (and their file) and unsent replay
  data. It keeps the visitor ID (`reset()` forgets it). `Analytics.shared.isOptedOut` tells you the current state.
- `Analytics.shared.visitorId`: the random visitor ID. Show it in the app's privacy screen or send it with a
  privacy request (access or erasure): it is how this person's data and recordings are found.
- `Analytics.shared.setReplayConsent(_:)` and `Analytics.unmask(_:)`: session replay, below.

Delivery: events are sent in batches every 10 seconds, sooner once 20 are waiting, and automatically when the app
goes to the background (`flush()` sends at once if you want to). When the phone is offline or the service is busy,
events wait (up to 1,000, in a file in the app's caches folder so they survive the app closing; iOS may clear that
folder when the phone is short of space) and the SDK tries again, waiting longer each time (up to 5 minutes).
Every try of a batch is the same batch (its batch ID and each event's ID stay the same), so the service counts it
once even when an earlier try's answer was lost. Events more than a day old are dropped.

Privacy: no advertising ID, device ID or personal data is read. The visitor ID is random and kept in the app's
UserDefaults, next to the opt-out flag and replay's settings and consent flag; `reset()` forgets the visitor ID
(e.g. on sign-out). The package includes its privacy manifest
(`PrivacyInfo.xcprivacy`: no tracking; product interaction, purchase history and diagnostics, not linked to the
person; UserDefaults reason CA92.1), which Xcode adds to your app's privacy report.

If the SDK itself fails (the service refuses a batch), it sends Metric Sensei a short report to `/v1/errors` so we
can fix it: at most 3 an app run, with the SDK version, the step, the error and the OS version. Never the visitor
ID, events or anything about the person; being offline is never reported.

## Session replay
Replay shows what happened on screen as a wireframe: each visible box, its colours, image placeholders, text where
allowed, taps and screen names. No screenshots and no pixels are ever taken.

It records only when all of these hold:
1. The app called `Analytics.shared.setReplayConsent(true)` (in this run or an earlier one; the choice is kept).
   Ask the person first. `setReplayConsent(false)` stops recording at once and drops what was not sent.
2. The site's Session replay setting is on in Metric Sensei (it reaches the app in the answer to the app's events;
   a first launch records nothing until that answer arrives).
3. The session falls in the site's sample percentage.
4. The person has not opted out.

Name screens for recordings with `Analytics.shared.screen(...)`; frames are filed under the latest name.

```swift
Analytics.shared.setReplayConsent(true)   // after the person agreed, e.g. in your consent screen
Analytics.markPrivate(pinPadView)         // PIN pads, card and health details, choices that are personal
Analytics.unmask(headlineLabel)           // static text you are happy to show in recordings
```

### Privacy and masking
- All text is masked by default: a label is sent as a box, with no characters and no length. Unmask static labels
  with `Analytics.unmask(view)` (it covers the view and everything inside it), or give the view an
  `accessibilityIdentifier` starting `ms-unmask` (also in Interface Builder). `unmask` sets the identifier when
  the view has none; a view with its own identifier keeps it. When the site's "mask all text" setting is on, no
  text is sent even for unmasked views. After an app start no text is sent until the service has answered with
  the site's settings.
- `Analytics.markPrivate(view)`, or an `accessibilityIdentifier` starting `ms-private`, hides a view and everything
  inside it: one grey box, nothing in it is read and no tap on it is recorded. It wins over `unmask`.
- A number pad or keyboard the app draws itself from buttons or labels is found by its layout and shown as one grey
  box. Don't rely on that alone. Not found: keys in a ring (a dial), a turned pad, rows shifted sideways or a middle
  column set lower, fewer than seven keys on screen at once, keys taller than a fifth of the screen, keys that are
  images, digits with letters of the same size beside them, digits in only two columns that aren't all there, and a
  pad drawn in layers added to a plain view. Mark every PIN pad private.
- The same rule makes many ordinary screens grey, in part or as a whole, and no tap on the grey is recorded: a feed with
  three buttons under each post, a list with three values in a row (name, quantity, price) from about four rows on, a
  product grid in three columns, wrapped tag chips, tables, calendars, and often a settings list with a label and a
  value in each row. That is the safe side, but heatmaps of such screens will be nearly empty.
- A view of the app's own that draws itself (`draw(_:)`) can't be read. No tap is recorded on one that is over 100 x
  100 points and has nothing in it.
- Text fields and editable text views (`UITextField`, `UITextView`, a `UISearchBar`'s field, SwiftUI's
  `TextField`) are always an empty "input" box, even when unmasked; secure entry fields are "secure" boxes. They
  can never be unmasked.
- Images are placeholder boxes. Web views, maps, camera previews, video, GPU views, system sheets (payment, share)
  and the on-screen keyboard are plain grey boxes.
- SwiftUI: a SwiftUI screen (any `UIHostingController` area) is one grey box, with the UIKit views inside it (a
  `TextField`, a `UIViewRepresentable`, a map) shown on top with their own kinds. When the site turned on "Show SwiftUI
  and Compose screens" for the app it is an outline instead (next section). Taps on a grey area are not recorded.
- Taps are watched by a gesture recognizer on the key window that never recognizes anything, so it never takes,
  delays or cancels a touch. No method swizzling. A tap on anything grey is dropped, judged by the screen at the
  moment the finger goes down, so this also holds for the first tap on a PIN pad that has just opened. No tap is
  recorded on a password field, and none until the service has answered in this app run.
- The screen is read on the main thread at most once a second, and once more at a touch while recording. A read
  looks at no more than 5,000 views (200 characters a text); a screen with more than that, with 400 boxes, or with
  too many labels to look through for keypads (about 200 of different widths can be enough), is one grey box and keeps
  no tap.
- Recording data stays in memory (at most 3 unsent chunks) and is never written to disk. Only the site's replay
  settings and the consent flag are kept (UserDefaults).
- `reset()`, `optOut()` and withdrawing consent stop recording and drop every unsent chunk.

### Outlines of SwiftUI screens
With "Show SwiftUI and Compose screens" on (off by default), a SwiftUI screen is recorded as bars where its texts are,
and boxes for its buttons, pictures and fields. What leaves the phone:
- A text is a bar. The left and right of bars, boxes and pictures are rounded outwards, so a width doesn't give the
  words away. The SDK never reads the words SwiftUI shows. `.msUnmask("Checkout")` shows
  the words you write there, at the text's exact width, which can only be fixed ones: a name, a message or an account detail doesn't compile. The
  site's "mask all text" setting overrides it.
- A field someone types in is one empty box as wide as the SwiftUI area, the same empty or full. What stands beside or
  under a field that grows still moves with it, and hints at how much was typed: mark such a field and what is around it
  private.
- `.msPrivate()` hides a view and everything in it, also while the area is grey: one grey box, no tap recorded, and
  nothing of what is in it is kept. The boxes and colours behind it aren't shown either: they may be its own. Put it after
  modifiers that move or grow the view, such as `.offset` and `.scaleEffect`, or what is moved out of its place shows.
- Fill colours are sent. So a checkbox you draw yourself shows if it is ticked, a progress bar how far it is, and
  boxes for a code how many there are. Mark those private when that is personal.
- A tap is kept only on a text, button, row or picture up to 72 points high. Anything drawn higher could be a keypad.
  A pad drawn row by row isn't noticed: each row looks like a line of a list, and taps on it are recorded. Mark it private.
- A screen that can't be read whole, or not fast enough (8 thousandths of a second for all of it), is one grey box that
  time.

```swift
Text("Checkout").msUnmask("Checkout")
PinPad().msPrivate()
```

An outline still shows how a screen is laid out, how many rows a list has and where someone tapped. So mark these
private: PIN pads and code entry, always, card and health details, and screens where the choice itself is personal. The
PIN pads listed above as not found (keys in a ring, shifted rows, fewer than seven keys on screen) were safe while
SwiftUI was one grey box; in an outline taps on their keys are recorded unless you mark them. Name screens yourself with fixed words: never put a name, message or account
detail in a screen name.

### What to declare in the App Store privacy label
- **Usage Data > Product Interaction** (screens, events, taps and replay wireframes). Purpose: Analytics. Not used
  for tracking. Not linked to the person unless your app links the visitor ID to an account. The SDK's privacy
  manifest already declares this.
- **Purchases > Purchase History** if you send revenue, and **Diagnostics > Other Diagnostic Data** (the SDK's own
  failure reports), both in the manifest too.
- If you unmask text that shows personal data (a name, an email address), declare that data type too, or leave
  that text masked.
- The SDK reads no advertising ID, no device ID of the system and no location.

Replay chunks are sent every 10 seconds or at 30 frames (at most one frame a second, only when the screen changed),
and when the app goes to the background; each is at most 256 KB. A chunk that fails (offline, 408, 429, 5xx) is
tried once more after 10 seconds (or the `Retry-After`, at most an hour), then dropped. A "stop" answer (410) ends
recording for the session; a "not found" answer (404) ends it for this app run. A recording stops after 300 chunks.

iOS 15+ / macOS 12+ (current Xcode builds nothing older). Apps that still target iOS 14 can stay on 1.3.x. MIT
license.

## Developing
`swift build && swift test` (on a Mac; the tests use a fake network, a fake clock and a fake screen capture).
`Replay.swift` is replay's logic in plain Foundation, so its tests run on macOS; `ReplayCapture.swift` reads the
screen and only builds for iOS (check it with `swift build --sdk "$(xcrun --sdk iphoneos --show-sdk-path)"
--triple arm64-apple-ios15.0`; its tests, `ReplayCaptureTests.swift`, run in a simulator: `xcodebuild test -scheme
MetricSenseiAnalytics -destination "platform=iOS Simulator,name=<an iPhone>"`). The replay tests match the React Native SDK's case for case, and
`hash_vectors.json` and `tap_vectors.json` in `Tests/MetricSenseiAnalyticsTests/Resources/` are copies of the files in
ms-analytics `tests/data/app_sdk/` (the sampling vectors, and which taps may be kept): copy them again when they change.

## Releasing
The version is the `"sv"` string, written three times that must agree: `Analytics.swift` (batches and failure
reports) and `Replay.swift` (replay chunks); ms-core's `scripts/check-packages.py` reads them and complains when they
differ. Raise it with any change; ms-core's `scripts/publish-packages.py` builds and tests the package and tags
`v<version>` after the next prod release. ms-analytics' `tests/test_app_sdk_contract.py` checks every field sent
here (each `"key":` in a dictionary literal under `Sources/`) against what `/v1/app` and `/v1/app/replay` read: a
copy kept on the phone is built by subscript or its line ends with `// not sent`.
