<div align="center">

# PadInput

**Turn your iPad into a low-latency trackpad and keyboard for your Mac.**
Over a USB-C cable (≈ 0.8 ms round trip), with an encrypted Wi-Fi fallback.

![Platform](https://img.shields.io/badge/iPadOS-26%2B-black?logo=apple) ![Platform](https://img.shields.io/badge/macOS-26%2B-black?logo=apple) ![Swift](https://img.shields.io/badge/Swift-5%20language%20mode-orange?logo=swift) ![License](https://img.shields.io/badge/license-MIT-blue)

<img src="docs/images/keyboard-light.png" alt="PadInput full-display keyboard (light)" width="49%"> <img src="docs/images/keyboard-dark.png" alt="PadInput full-display keyboard (dark)" width="49%">

</div>

PadInput is a personal-use alternative to Sidecar-style input: the iPad becomes a **multitouch trackpad** and a **full Mac keyboard**, and a small menu-bar app on the Mac turns that into real mouse and keyboard events. Gesture recognition lives on the Mac, so it can be tuned, recorded and replay-tested without reinstalling the iPad app.

## Features

- **Fast.** Median USB round trip 0.8 ms (p99 1.4 ms, measured in the shipping apps); Wi-Fi input path ≈ 6 ms median. No batching, no timers on the input path.
- **A real trackpad.** One-finger move with a tunable acceleration curve, tap, double tap, tap-and-drag, two-finger tap = right click, pixel-precise two-finger scroll with momentum (respects Natural Scrolling), three-finger swipes for Mission Control, App Exposé and Spaces, palm rejection, multi-display aware.
- **Hold to grab.** A glass screen can't click, so resting a finger holds the mouse button: move to drag, lift to drop (with a ring and a soft sound as the cue). An experimental "press harder" mode watches the fingertip's contact area.
- **A full Mac keyboard.** Esc, function row (media keys; hold `fn` for F1–F12), arrows, all modifiers, **ISO and ANSI** layouts with Icelandic or US legends generated from the real macOS layouts. One multitouch view: keys fire on touch-down, full rollover. Sticky modifiers: hold, tap = next key only, double-tap = lock. System key repeat.
- **Trackpad-first UI.** The whole display is the trackpad; a glass button opens the keyboard over the full display and puts it away again. Or use **Split** mode (keyboard on top, trackpad below, adjustable divider) and type and point at the same time.
- **Dictation, on-device.** Tap the mic, speak, tap again: [Whisper](https://github.com/openai/whisper) (large-v3 turbo) via [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) transcribes on the iPad and the text is typed on the Mac, including Icelandic and other non-ASCII characters. Audio never leaves the iPad.
- **Wi-Fi fallback with real security.** One-time pairing with a 6-digit comparison code, then mutual authentication and ChaCha20-Poly1305 on every frame.
- **Safe by design.** Every key and mouse button is released on disconnect, sleep, heartbeat loss, pause or quit. Typed content is never logged.
- **Polished.** Light/dark appearance, Liquid Glass controls, VoiceOver support, Reduce Motion, tunable pointer/scroll speed, launch at login.

<div align="center">
<img src="docs/images/split-light.png" alt="Split mode: keyboard on top, trackpad below" width="49%"> <img src="docs/images/trackpad-dark.png" alt="Trackpad-first mode (dark)" width="49%">
<br><sub>Split mode, and trackpad-first mode with the keyboard / dictation buttons in the corner.</sub>
</div>

## How it works

```mermaid
flowchart LR
  subgraph iPad
    T[Touch surface<br/>raw touches + contact radius] --> S1[Session]
    K[Keyboard view<br/>key codes] --> S1
    D[Dictation<br/>Whisper on-device] --> S1
  end
  S1 <-->|"USB-C: usbmuxd tunnel<br/>or Wi-Fi: Bonjour + encrypted"| S2
  subgraph Mac
    S2[Session] --> G[Gesture engine]
    G --> I[CGEvent injector]
    S2 --> I
  end
```

More detail (wire protocol, gesture engine, secure channel): [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Requirements

- A Mac on **macOS 26 or later** (Apple Silicon) with **Xcode 26 or later** and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- An iPad on **iPadOS 26 or later** with Developer Mode enabled
- An Apple Developer account (a free account works for personal installs) with an *Apple Development* signing identity

The Mac app is **not sandboxed** (it injects input events with CGEvent) and the project deliberately avoids CoreHID virtual devices and DriverKit, which need restricted entitlements.

## Getting started

```bash
git clone https://github.com/bjartureinars/PadInput-iPad-Trackpad.git
cd PadInput-iPad-Trackpad

# 1. Tell the project who you are (git-ignored)
cp Config/local.env.example Config/local.env
$EDITOR Config/local.env          # your Team ID and a bundle-ID prefix you own

# 2. Build, install and launch the Mac menu-bar app (fixed path ~/Applications/PadInput.app)
Scripts/install-mac.sh

# 3. Plug in the iPad (unlocked, trusted), then build, install and launch the iPad app
Scripts/install-ipad.sh
```

Then:

1. **Mac: allow Accessibility** (System Settings → Privacy & Security → Accessibility → PadInput). The menu-bar icon shows the state and opens the pane. The app is always installed to the same path with the same signing identity, so the permission survives rebuilds.
2. Open **PadInput** on the iPad and keep it in the foreground. The pill at the top shows `USB · 0.8 ms`.
3. Use the trackpad. Tap the **keyboard** button (bottom-right) for the keyboard, the **microphone** for dictation, press and hold **⋯** for settings.

On the iPad, turn off Stage Manager / Split View for this app (Settings → Multitasking & Gestures) and consider Guided Access if system gestures get in the way. The app keeps the screen awake and defers edge gestures.

> The menu-bar app has no Dock icon or window. If macOS hides the menu bar (full-screen apps), move the pointer to the top edge, or open PadInput again from Finder to pop its menu.

## Gestures

| Gesture | Action |
|---|---|
| One finger | Move the pointer |
| Tap / double tap | Click / double click |
| Tap, then touch down and drag | Drag |
| **Rest a finger** (≈ 0.45 s, or ≈ 0.8 s after moving) | **Grab**: hold the mouse button, move to drag, lift to drop |
| Two-finger tap | Right click |
| Two fingers | Scroll (with momentum) |
| Three fingers up / down | Mission Control / App Exposé |
| Three fingers left / right | Switch Spaces |

Settings (press and hold **⋯**): pointer speed and acceleration, scroll speed and direction, hold time, three-finger swipes, ISO/ANSI and legends, sounds, appearance, dictation language and model, Wi-Fi.

## Wi-Fi (when the cable isn't attached)

USB is always preferred. For Wi-Fi: on the iPad turn on *Settings → Wireless → Allow Wi-Fi Connection* and tap *Pair with a Mac…*, then choose *Pair iPad over Wi-Fi…* from the Mac's menu-bar item. Confirm that both devices show the same 6-digit code. After that the Mac connects whenever no USB iPad is present (macOS and iPadOS ask for Local Network access the first time). iPadOS suspends the app, and with it the Wi-Fi link, when it leaves the foreground.

## Dictation

Settings → Dictation → *Download Model* (626 MB, once, from Hugging Face; works offline afterwards). First load compiles the model for the Neural Engine (about a minute); afterwards it loads in ~2 s and a short phrase transcribes in under a second on an iPad Air M3. Language can be Automatic, Icelandic or English. Whisper's Icelandic is usable but weaker than its English.

## Measured performance

| Link | Round trip median | p99 | Notes |
|---|---|---|---|
| USB-C (iPad Air M3 ↔ Mac mini) | 0.79 ms | 1.4 ms | 3000 pings in the shipping apps |
| Encrypted channel, loopback | 0.13 ms | | crypto + framing overhead is negligible |
| Wi-Fi, input direction (iPad → Mac) | ≈ 6.5 ms | ≈ 30 ms | home Wi-Fi; estimated one-way split |

`Scripts/bench.sh [pings] [interval-ms]` measures whichever link is active.

## Project layout

```
Packages/PadInputKit   Shared Swift package (wire protocol, session, usbmux client, gesture engine,
                       secure channel, keyboard geometry) + `padprobe` CLI + 59 unit/integration tests
iPadApp                SwiftUI shell, UIKit touch surface and keyboard, dictation, settings
MacApp                 Menu-bar app: supervisor, CGEvent injection, pairing UI, launch at login
Scripts                build / install / test / bench scripts, key-legend generator
docs                   Architecture notes and screenshots
```

```bash
Scripts/test.sh         # run the package tests (macOS only, no device needed)
Scripts/probe.sh --list # list USB devices usbmuxd sees; --bench 2000 measures USB round trip
```

## Troubleshooting

- **"No iPad on USB"**: plug in, unlock, tap *Trust*; `Scripts/probe.sh --list`.
- **"iPad found: open PadInput"**: the iPad app must be in the foreground.
- **Cursor doesn't move**: Accessibility isn't granted for `~/Applications/PadInput.app`, or input is paused in the menu.
- **Wi-Fi: no iPad found**: same network (or Wi-Fi on for peer-to-peer), app in the foreground, Local Network allowed on both devices. `padprobe --wifi` lists what the Mac sees.
- **Debug hooks** for development: `Scripts/debugctl.swift` (`bench`, `selftest`, `pair`, `login`).

## Acknowledgements

- [WhisperKit / Argmax Open-Source SDK](https://github.com/argmaxinc/argmax-oss-swift) (MIT) and OpenAI Whisper for on-device speech recognition.
- The UI was reviewed against Apple's Human Interface Guidelines using the open-source [apple-design](https://github.com/dickwu/apple-design-skill) and [liquid-glass](https://github.com/YordiLorenzo/liquid-glass-skills) agent skills.
- Built with [XcodeGen](https://github.com/yonaskolb/XcodeGen).

## License

[MIT](LICENSE) © 2026 Bjartur Einarsson
