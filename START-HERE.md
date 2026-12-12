# Start here: ms-analytics-ios

Read this first instead of exploring the code. It is short on purpose.

## What it is
Metric Sensei Analytics for iOS (Swift Package). Sends app events to ms-analytics (`/v1/app`) and, with the
person's consent and the site's setting on, session replay wireframes (`/v1/app/replay`). Wire contract: the
mobile SDK contract (wv 1; sample bodies in ms-analytics `tests/data/app_sdk/`); the React Native and Flutter SDKs
do the same, keep them in step.

## Layout
- `Sources/MetricSenseiAnalytics/`: `Analytics.swift` (public API, events, opt-out, wiring), `Replay.swift`
  (replay logic, no UIKit: settings, consent, sampling, chunks, upload), `ReplayCapture.swift` (iOS only: the
  UIView walk, masking, keyboard, taps), `PrivacyInfo.xcprivacy`.
- `Tests/MetricSenseiAnalyticsTests/`: `AnalyticsTests.swift`, `ReplayTests.swift` (port of React Native's
  replay tests), `Resources/hash_vectors.json` (copy of ms-analytics `tests/data/app_sdk/hash_vectors.json`).

## Build and tests
- On a Mac: `swift build && swift test` (fake network, fake clock, fake capture). `ReplayCapture.swift` only
  builds for iOS: `swift build --sdk "$(xcrun --sdk iphoneos --show-sdk-path)" --triple arm64-apple-ios15.0`.

## Release
- Raise the `"sv"` version string with any change: twice in `Analytics.swift`, once in `Replay.swift` (they must
  agree); the platform's next prod release tags `v<version>`. README "Releasing".

## Gotchas
- Every field sent must be one ms-analytics reads; change both together. The contract test reads every `"key":`
  in a dictionary literal under `Sources/` as sent: build saved copies by subscript or end the line `// not sent`.
- Recording data never goes to disk; only replay settings, consent and the opt-out flag (UserDefaults).
- Replay state lives on the SDK's serial queue; UIKit is only touched on the main thread (`ReplayCapture`).
- No `async`/`@MainActor` (Swift 5 mode, no concurrency checking) and no method swizzling.

## Read next
- `README.md`: Use, Session replay (privacy, masking, App Store label), Developing, Releasing.
- Keep this note current: change it in the same commit when the layout, a test command or a gotcha changes.
