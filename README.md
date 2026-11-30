<p align="center">
  <img src="brand/icon-512.png" width="112" height="112" alt="ContourEQ icon" />
</p>

<h1 align="center">ContourEQ</h1>

<p align="center">
  A clean, ultra-low-latency 10-band system equalizer for macOS.
  <br />
  <a href="https://github.com/nodelike/contoureq/releases/latest"><strong>Download for macOS (15+)</strong></a>
</p>

<p align="center">
  <img src="brand/screenshot.png" width="720" alt="ContourEQ menu-bar equalizer on macOS" />
</p>

- **No virtual audio drivers** — works natively with macOS with no system extensions, restarts, or stuck-muted audio.
- **Ultra-low latency** — ~5–6 ms at 64 frames, so video and games stay in sync.
- **No clipping** — automatic headroom (**Clean**, **Punch**, or **Manual**) keeps heavy boosts distortion-free.
- **Per-device profiles** — remembers separate EQ curves for your headphones, DAC, and speakers, switching automatically.
- **Lightweight menu-bar app** — 10 bands (`32 Hz – 16 kHz`, `±24 dB`), live curve and band meters, Option-drag fine control, and automatic updates.

## Install

1. Download **`ContourEQ-*.dmg`** from [Releases](https://github.com/nodelike/contoureq/releases/latest).
2. Drag **ContourEQ.app** into **Applications**.
3. Open **ContourEQ** and allow **System Audio Recording** when prompted.

## File-Based Profiles

Profiles are saved at `~/.config/contoureq/profiles.json` and hot-reload live — edit them directly or let an AI assistant tune profiles for your gear without restarting the app.

```json
{
  "profiles": [
    { "name": "Headphones", "gainsDb": [4.5, 3.5, 2.0, 0.5, 0, 0, 0.5, 1.0, 1.5, 1.0] }
  ],
  "deviceNameBindings": {
    "USB DAC": "headphones"
  }
}
```

<details>
<summary><strong>Build from source</strong></summary>

Requires macOS 15+ and Xcode / Swift 6+.

```bash
./scripts/bundle-app.sh && open build/ContourEQ.app
swift test
```

</details>

## License

[MIT](LICENSE)
