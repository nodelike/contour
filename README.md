# Contour

An ultra-low-latency, driverless 10-band system-wide equalizer for macOS — built with a **C++20 real-time DSP + Core Audio Process Tap** core and a lightweight **SwiftUI** menu-bar UI.

## Why Contour

Most macOS system EQs install a virtual HAL audio driver, bounce audio through multiple ring buffers, and run an always-on varispeed resampler — adding 30–50+ ms of latency, clock-drift pitch wobble, crackles, and silent-device traps when the app crashes.

Contour skips the virtual driver completely:

- **Driverless Core Audio Process Tap:** Uses macOS's native device-bound Process Tap inside a private aggregate device clocked directly to your active hardware output — zero `/Library/Audio/Plug-Ins/HAL` installs, zero `coreaudiod` restarts, zero varispeed resampling, and automatic audio release on exit.
- **Ultra-low latency:** Explicit 64 / 128 / 256 frame buffer control (~6 ms total pipeline latency at 64 frames on a USB DAC, with bit-exact passthrough when flat).
- **Audiophile 64-bit DSP:** 10-band (`32 Hz – 16 kHz`, `±24 dB`) Vicanek Nyquist-matched peaking filters realized as 64-bit `double` TPT state-variable filters — accurate up to 16 kHz even at 44.1 kHz, with sequenced smooth transitions to eliminate zipper noise and transient spikes.
- **Zero-crackle headroom management:**
  - **Clean (default):** Automatically computes the exact combined 10-band cascade peak off-thread and applies matching negative preamp so heavy bass boosts never digitally clip.
  - **Punch:** Partial auto-preamp feeding a gentle zero-latency soft-clipper for louder perceived punch.
  - **Manual:** Full manual preamp control with an optional final safety ceiling.
- **Auto-detected per-device profiles:** Remembers and switches EQ profiles automatically by CoreAudio device UID as you plug/unplug USB DACs, headphones, speakers, or displays.
- **Featherweight native UI:** Dark **Aura Noir** SwiftUI menu-bar popover with real-time response curve, precision vertical faders (Option-drag for fine `0.1 dB`, double-click to reset), and live latency/peak telemetry.

## Requirements

- **macOS 15.0+** (Sequoia or newer; built and verified on macOS 26 Apple Silicon)
- **Xcode / Swift 6+** toolchain with Apple Clang supporting `-Werror=function-effects`
- **System Audio Recording** permission (prompted by macOS on first launch for Core Audio Process Tap)

## Quick Start

### Build & launch the menu-bar app (`Contour.app`)

```bash
./scripts/bundle-app.sh
open build/Contour.app
```

> `scripts/bundle-app.sh` builds a release binary, assembles `build/Contour.app` with `NSAudioCaptureUsageDescription` and `LSUIElement`, and signs it with your local Apple Development certificate (falling back to ad-hoc) so macOS preserves audio capture permissions across rebuilds.

### Run tests

```bash
swift test
```

### Diagnostic CLI

```bash
# List detected audio output devices
swift run eqrs-cli --list-devices

# Run live Process Tap diagnostics
swift run eqrs-cli --buffer 64 --mode clean
```

## Architecture

```
Sources/
├── EQCoreC/      # C++20 real-time DSP kernel (DspKernel) + ObjC++ Core Audio Process Tap (TapEngine)
│   └── include/eq_core.h   # Single source of truth C ABI & constants
├── EQAppCore/    # Swift profile persistence (DeviceUID auto-binding) & AudioController
├── EQApp/        # Native SwiftUI menu-bar app (Aura Noir theme)
└── eqrs-cli/     # Live latency & audio tap diagnostic CLI
```

Real-time audio safety is enforced at compile time via `[[clang::nonblocking]]` and `-Werror=function-effects`: zero heap allocations, zero locks, zero Objective-C/Swift calls, and zero logging on the audio render thread.

## License

[MIT](LICENSE)
