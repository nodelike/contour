# ContourEQ — Engineering & Codecraft Rules

ContourEQ is a macOS-only, ultra-low-latency 10-band system-wide equalizer built with a C++20 real-time DSP + Core Audio Process Tap core and a native SwiftUI menu-bar UI.

## Architecture & One-Way Dependencies

```
EQCoreC (C++20 DSP + ObjC++ Core Audio Process Tap, C ABI in include/eq_core.h)
   ▲
EQAppCore (Swift: ProfileStore + AudioController)
   ▲
EQApp (SwiftUI menu-bar views + AppDelegate + Sparkle 2 updates)
```

- **One place per fact:** `Sources/EQCoreC/include/eq_core.h` is the single source of truth for band count (`EQ_NUM_BANDS`), center frequencies (`EQ_BAND_FREQUENCIES`), gain bounds (`EQ_MIN_GAIN_DB`..`EQ_MAX_GAIN_DB`), default bandwidth, and status/headroom enums. Never duplicate these constants in Swift or C++ implementation files.
- **Wrong is unrepresentable:** Use typed enums (`HeadroomMode`, `EngineStatus`, `BufferFrames`), validated 10-band gain values, and parse C structs at the `EQAppCore` edge. Never pass stringly-typed modes/statuses deep into views or DSP.
- **Dependencies point one way:** `EQApp` views talk only to `AudioController` (and `UpdateController` for Sparkle updates); they never touch CoreAudio, C pointers, or filesystem IO. `EQCoreC` and `EQAppCore` remain strictly Sparkle-free. `DspKernel` knows nothing about CoreAudio or UI.
- **Every line earns its place:** No `utils/` folders, no forwarding wrappers, no dead "for later" stubs, no virtual HAL driver or `AVAudioEngine` code.
- **One name, true text:** The app and package are **ContourEQ** (`com.nodelike.contoureq`). Never fake latency or peak metrics.

## Real-Time Audio Safety (Non-Negotiable)

- The CoreAudio `AudioDeviceIOProc` and `DspKernel::process*` must perform **zero heap allocations, zero locks/mutexes, zero ObjC/Swift calls, zero logging, and zero HAL queries**.
- `EQCoreC` compiles with `-std=c++20 -Werror=function-effects`. Every DSP render entry point and helper called from it MUST carry `[[clang::nonblocking]]`.
- Parameter handoff from UI/control threads to the audio thread MUST be lock-free (atomics).
- Internal filter state is 64-bit `double` with flush-to-zero and NaN/Inf recovery.
- `TapEngine` MUST always release its process tap and private aggregate cleanly on stop, destroy, sleep, and process termination so macOS audio is never left muted.
