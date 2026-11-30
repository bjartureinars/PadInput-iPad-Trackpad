# Architecture

```
┌────────────── iPad (PadInput) ──────────────┐        ┌──────────── Mac (PadInput menu bar app) ────────────┐
│ UIKit touch surface  ─ raw touch frames ───▶│        │ Session ─▶ GestureEngine ─▶ InputInjector (CGEvent) │
│ UIKit keyboard view  ─ key down/up (codes) ─▶│  USB   │            └─ KeyInjector (keys, repeat, media)     │
│ Dictation (Whisper)  ─ text ───────────────▶│ ◀─────▶│ Coordinator: USB (usbmuxd) first, Wi-Fi fallback    │
│ SwiftUI shell, settings, glass chrome       │  or    │ Accessibility permission, menu bar, launch at login │
│ Session ◀─ grab/tuning/feedback ◀───────────│ Wi-Fi  └─────────────────────────────────────────────────────┘
└──────────────────────────────────────────────┘
        shared Swift package: PadInputKit (wire protocol, session, gesture engine, secure channel, usbmux client)
```

## Principle: the iPad is a dumb, fast input surface

The iPad sends **raw touches** (id, phase, position, timestamp, contact radius, including coalesced touches) and **physical key positions** (macOS virtual keycodes). All interpretation happens on the Mac in `PadInputKit`, so gestures can be tuned, recorded and replay-tested without reinstalling the iPad app, and the Mac's input source decides which character a key types.

## Transport

| Link | How | Notes |
|---|---|---|
| USB-C | The iPad app listens on `127.0.0.1:52871` (loopback only). The Mac talks to `/var/run/usbmuxd` (16-byte header + plist: `Listen`, then `Connect`, port byte-swapped to network order), only devices with `ConnectionType == "USB"`. | Median round trip ≈ 0.8 ms. Not encrypted: the cable is the trust boundary. |
| Wi-Fi | Bonjour `_padinput._tcp`, infrastructure Wi-Fi first, peer-to-peer (AWDL) only if no iPad is visible. | Mutually authenticated and encrypted after one-time pairing. |

`TCP_NODELAY`, no batching, no timers on the input path. Transports sit behind the `MessageTransport` protocol.

## Wire format

`[u16 big-endian body length][u8 type][payload]`

| Type | Message | Direction |
|---|---|---|
| 1 | `hello(version, role)` | both |
| 2 / 3 | `ping` / `pong` (with the replier's receive time for one-way delay analysis) | both |
| 4 | `touches` (id, phase, x, y, timestamp, radius)× n | iPad → Mac |
| 5 | `surface(width, height)` | iPad → Mac |
| 6 / 7 | `key(code, down)` / `media(key, down)` | iPad → Mac |
| 8 | `keyboardType(iso)` | iPad → Mac |
| 9 / 10 | `handshake` / `sealed` (secure channel) | both |
| 11 | `tuning` (pointer, scroll, gestures) | iPad → Mac |
| 12 | `grab(on)` (feedback cue) | Mac → iPad |
| 13 | `text(utf8)` (dictation) | iPad → Mac |

A `Session` adds the version handshake, 1 Hz heartbeat/RTT and timeout detection on top of any transport.

## Gesture engine (`Gesture/Gesture.swift`)

A pure, deterministic state machine: 1-finger move with a tunable acceleration curve, tap, double tap, tap-and-drag, 2-finger tap (right click), 2-finger scroll with momentum phases, 3-finger swipes, palm rejection, **hold to grab** (rest a finger to hold the mouse button) and an experimental contact-radius "press harder". Time comes only from touch timestamps and `tick(dt:)`, so a recorded `TouchTrace` replays identically (`TraceReplayer`). Invariants (no button, scroll or momentum sequence left open) are fuzz-tested with random traces.

## Keyboard

One custom multitouch `UIView` (not SwiftUI buttons): keys fire on touch-down, every finger is independent (rollover), and feedback is a layer change in the touch handler. Geometry for ANSI and ISO comes from `KeyboardLayout`; legends are generated from the real macOS layouts with `UCKeyTranslate` (`Scripts/gen-legends.swift`). Sticky modifiers (hold / one-shot / lock) are a unit-tested state machine (`ModifierMachine`). The Mac implements key repeat from the system's repeat settings and releases everything on disconnect, sleep, pause or quit.

## Secure channel (`Crypto/SecureTransport.swift`)

- **Pairing:** commit–reveal ECDH (P-256) plus a 6-digit comparison code (like Bluetooth Numeric Comparison); the commitment stops an active man-in-the-middle from grinding keys to match both codes (≈ 1 in a million per attempt). The iPad only accepts pairing while pairing mode is on.
- **Every connection:** mutual HMAC-SHA256 challenge with the paired key, fresh per-direction session keys via HKDF, then ChaCha20-Poly1305 for every frame with a strictly increasing counter (tamper/replay/reorder rejected).
- Keys live in the Keychain. Covered by `SecureTests` and a real-socket integration test.

## Dictation

Whisper (large-v3 turbo, compressed) via [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) runs on the iPad's Neural Engine. Audio is recorded at 16 kHz in memory only; the transcript is sent as a `text` message and typed on the Mac as Unicode key events, independent of the keyboard layout.
