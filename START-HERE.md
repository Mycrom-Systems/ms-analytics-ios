# Start here: ms-analytics-ios

Read this first instead of exploring the code. It is short on purpose.

## What it is
Metric Sensei Analytics for iOS (Swift Package). Sends app events to ms-analytics.

## Layout
- `Sources/MetricSenseiAnalytics/` (`Analytics.swift`, `PrivacyInfo.xcprivacy`), `Tests/`, `Package.swift`.

## Build and tests
- On a Mac: `swift build && swift test` (fake network).

## Release
- Raise the `"sv"` version string in `Analytics.swift` (written twice) with any change; the platform's next
  prod release tags `v<version>`.

## Gotchas
- Every field sent must be one ms-analytics reads; change both together.

## Read next
- `README.md`: Use, Developing.
- Keep this note current: change it in the same commit when the layout, a test command or a gotcha changes.
