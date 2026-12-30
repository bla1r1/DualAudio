# DualAudio

A lightweight, native macOS menu bar utility for routing system audio simultaneously to **any number of output devices** (AUX headphones, USB-C DACs/headphones, Bluetooth/AirPods, speakers, HDMI/DisplayPort) — completely driverless, without macOS Multi-Output Device glitches.

## Features

- **Unlimited simultaneous outputs** — add as many headphones or speakers as you need.
- **Universal macOS binary (`arm64` + `x86_64`)** — runs natively on both Apple Silicon and Intel Macs (**macOS 14.2 Sonoma or later**).
- **No virtual drivers required** — uses Apple's native CoreAudio Process Tap (`AudioHardwareCreateProcessTap`) and independent `AUHAL` output units.
- **Independent & Master volume controls** — adjust volume (0%–150%) and mute per device, plus a Master Volume bar and Mute All toggle.
- **Automatic sample-rate & clock-drift handling** — each output runs on its own hardware clock with ring buffers tuned for both wired and Bluetooth/AirPods devices.
- **Auto-recovery on default output change** — automatically reconnects when AirPods or Bluetooth devices hijack the macOS default output.
- **Per-device & global test chime** — verify each pair of headphones individually or all at once.
- **Built-in Settings & Localization** — switchable UI language (**English**, **Русский**, **Українська**), Launch at Login, Auto-start on launch, persistent device/volume memory, and quick links to macOS Sound & Privacy settings.

## Requirements

- **macOS 14.2 (Sonoma) or later** — Apple Silicon (`arm64`) or Intel (`x86_64`)
- Xcode Command Line Tools (`swiftc`, `lipo`) to build from source

## Build & Run

```zsh
chmod +x build.sh
./build.sh            # builds Universal DualAudio.app (arm64 + x86_64)
./build.sh --release  # also packages universal, arm64, and x86_64 release zips in dist/
open DualAudio.app
```

To keep it permanently, drag `DualAudio.app` into `/Applications`.

## Permissions

On first start, macOS will request **System Audio Recording Only** permission (`NSAudioCaptureUsageDescription`). Enable **DualAudio** in:

`System Settings → Privacy & Security → Screen & System Audio Recording`

## AirPods Tip

If you use AirPods alongside wired headphones, set your macOS **Input** device (`System Settings → Sound → Input`) to your Mac's built-in microphone instead of AirPods. This prevents macOS from switching AirPods into 24 kHz Hands-Free (SCO) headset mode and keeps audio at full 48 kHz stereo quality.

## Project Structure

- `Sources/DualAudioApp.swift` — AppKit `NSStatusBar`/`NSPopover` + SwiftUI UI, device list, Master Volume, and Settings view.
- `Sources/DualAudioEngine.swift` — CoreAudio Process Tap, private Aggregate Device capture, `AUHAL` output runners, and auto-recovery.
- `Sources/AudioDeviceManager.swift` — CoreAudio output device enumeration, hot-plug listener, and `UserDefaults` persistence.
- `Sources/RingBuffer.swift` — Thread-safe stereo `Float32` ring buffer with clock-drift trimming.
- `Sources/Localization.swift` — App settings (`AppSettings`) and multi-language strings (`L10n`).
- `Info.plist` — App bundle metadata (`LSMinimumSystemVersion = 14.2`) and `NSAudioCaptureUsageDescription`.
- `build.sh` — Compiles `arm64` + `x86_64`, combines with `lipo`, ad-hoc signs `DualAudio.app`, and optionally packages release archives.

## License

GNU General Public License v3.0 — see [LICENSE](LICENSE).
