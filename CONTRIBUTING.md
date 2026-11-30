# Contributing

Thanks for taking a look! PadInput is a personal-scale project, but issues and pull requests are welcome.

- **Bugs / ideas:** open an issue. For gesture problems, attach a touch trace (Mac menu bar → *Record Touch Trace*); it contains only touch geometry, never typed text.
- **Code:** keep the shared logic in `Packages/PadInputKit` (it is unit tested and runs on macOS without a device). Run `Scripts/test.sh` before sending a PR.
- **Gestures:** add a replay test in `GestureEngineTests.swift` (build a trace with `TraceBuilder`, assert the events) rather than tuning by feel alone.
- **UI:** follow Apple's Human Interface Guidelines: semantic colours for light/dark, 4.5:1 text contrast, text ≥ 11 pt, glass only on floating controls, and a Reduce Motion branch for every animation. Colours, sizes and animation timings live in `iPadApp/Sources/DesignSystem.swift`.
- **Security-sensitive code** (`Crypto/SecureTransport.swift`, pairing, the Mac's event injection) needs tests for the failure paths, not only the happy path.

Never log typed content or key codes.
