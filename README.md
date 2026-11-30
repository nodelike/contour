<p align="center">
  <img src="brand/icon-512.png" width="128" height="128" alt="ContourEQ icon" />
</p>

<h1 align="center">ContourEQ</h1>

An ultra-low-latency, driverless 10-band system-wide equalizer for macOS — built with a **C++20 real-time DSP + Core Audio Process Tap** core and a lightweight **SwiftUI** menu-bar UI.

## Why ContourEQ

Most macOS system EQs install a virtual HAL audio driver, bounce audio through multiple ring buffers, and run an always-on varispeed resampler — adding 30–50+ ms of latency, clock-drift pitch wobble, crackles, and silent-device traps when the app crashes.

ContourEQ skips the virtual driver completely:

- **Driverless Core Audio Process Tap:** Uses macOS's native device-bound Process Tap inside a private aggregate device clocked directly to your active hardware output — zero `/Library/Audio/Plug-Ins/HAL` installs, zero `coreaudiod` restarts, zero varispeed resampling, and automatic audio release on exit.
- **Ultra-low latency:** Explicit 64 / 128 / 256 frame buffer control (~6 ms total pipeline latency at 64 frames on a USB DAC, with bit-exact passthrough when flat).
- **Audiophile 64-bit DSP:** 10-band (`32 Hz – 16 kHz`, `±24 dB`) Vicanek Nyquist-matched peaking filters realized as 64-bit `double` TPT state-variable filters — accurate up to 16 kHz even at 44.1 kHz, with sequenced smooth transitions to eliminate zipper noise and transient spikes.
- **Zero-crackle headroom management:**
  - **Clean (default):** Automatically computes the exact combined 10-band cascade peak off-thread and applies matching negative preamp so heavy bass boosts never digitally clip.
  - **Punch:** Partial auto-preamp feeding a gentle zero-latency soft-clipper for louder perceived punch.
  - **Manual:** Full manual preamp control with an optional final safety ceiling.
- **Auto-detected per-device profiles:** Remembers and switches EQ profiles automatically by CoreAudio device UID (or device name) with zero wrong-EQ transient as you plug/unplug USB DACs, headphones, speakers, or displays.
- **Featherweight native UI:** Dark **Aura Noir** SwiftUI menu-bar popover with real-time response curve, precision vertical faders (Option-drag for fine `0.1 dB`, double-click to reset), live latency/peak telemetry, and automatic updates via Sparkle 2.

## Requirements

- **macOS 15.0+** (Sequoia or newer; built and verified on macOS 26 Apple Silicon)
- **Xcode / Swift 6+** toolchain with Apple Clang supporting `-Werror=function-effects`
- **System Audio Recording** permission (prompted by macOS on first launch for Core Audio Process Tap)

## Download & Install

Download the latest signed, notarized `ContourEQ-<version>.dmg` from [GitHub Releases](https://github.com/nodelike/contoureq/releases/latest), drag **ContourEQ.app** into **Applications**, and launch it. Future updates are delivered automatically via Sparkle 2 (or via **Check for Updates…** in the menu-bar context menu and Settings).

## Quick Start (Build from Source)

### Build & launch the menu-bar app (`ContourEQ.app`)

```bash
./scripts/bundle-app.sh
open build/ContourEQ.app
```

> `scripts/bundle-app.sh` builds a release binary, embeds `Sparkle.framework` and the app icon, generates `Info.plist`, and signs `build/ContourEQ.app` inside-out with your local Apple Development certificate (falling back to ad-hoc) so macOS preserves audio capture permissions across rebuilds.

### Package a DMG & Notarize

```bash
# Build a distributable DMG and ZIP from build/ContourEQ.app
./scripts/package-dmg.sh

# Full Developer ID sign + Apple notarization + stapling flow
CONTOUREQ_SIGN_MODE=developer-id CONTOUREQ_VERSION=0.1.0 CONTOUREQ_BUILD=1 ./scripts/bundle-app.sh
NOTARY_KEYCHAIN_PROFILE=contoureq-notary ./scripts/notarize.sh
```

### Run tests

```bash
swift test
```

### Diagnostic CLI (`contoureq-cli`)

```bash
# List detected audio output devices (human-readable or JSON for scripts/agents)
swift run contoureq-cli --list-devices
swift run contoureq-cli --list-devices --json

# Run live Process Tap diagnostics
swift run contoureq-cli --buffer 64 --mode clean --preset bass-boost
```

## Runtime Configuration & Live Hot-Reload

ContourEQ stores profiles and device bindings at `~/.config/contoureq/profiles.json` (or `$XDG_CONFIG_HOME/contoureq/profiles.json` when `XDG_CONFIG_HOME` is set) and **hot-reloads external edits live** (~100 ms debounce) straight into the running DSP engine without restarting the app. Existing `~/.config/contour/profiles.json` configs are migrated automatically on first launch.

Built-in profile IDs are `"flat"`, `"bass-boost"`, `"warm"`, and `"vocal-clarity"`. Custom profiles only require `name` and `gainsDb` (10 bands from `32 Hz` to `16 kHz`); `id` defaults to a slug of `name`, and `bandwidthOct`, `headroomMode`, `manualPreampDb`, and `safetyCeilingEnabled` are optional. Exact `deviceBindings` (`DeviceUID` → profile ID) take precedence over case-insensitive `deviceNameBindings` (device name or substring → profile ID):

```json
{
  "profiles": [
    { "name": "Studio DAC", "gainsDb": [4.5, 3.5, 2.0, 0.5, 0, 0, 0.5, 1.0, 1.5, 1.0] }
  ],
  "deviceNameBindings": {
    "USB DAC": "studio-dac",
    "MacBook Pro Speakers": "warm"
  }
}
```

## Architecture

```
Sources/
├── EQCoreC/        # C++20 real-time DSP kernel (DspKernel) + ObjC++ Core Audio Process Tap (TapEngine)
│   └── include/eq_core.h   # Single source of truth C ABI & constants
├── EQAppCore/      # Swift profile store (hot-reload + DeviceUID/name bindings) & AudioController
├── EQApp/          # Native SwiftUI menu-bar app (Aura Noir theme) + Sparkle 2 UpdateController
└── ContourCLI/     # Live latency, device inspection (--json), and audio tap diagnostic CLI
```

Real-time audio safety is enforced at compile time via `[[clang::nonblocking]]` and `-Werror=function-effects`: zero heap allocations, zero locks, zero Objective-C/Swift calls, and zero logging on the audio render thread.

## License

[MIT](LICENSE)
