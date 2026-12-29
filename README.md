<p align="center">
  <img src="assets/AppIcon.png" width="128" alt="ClipStage Icon" />
</p>

<h1 align="center">ClipStage</h1>

<p align="center">
  Native macOS (Apple Silicon / macOS 15+) <strong>Apple Spatial Audio + 32 Hz Head Tracking</strong> suite purpose-built for <strong>HUAWEI FreeClip (1st Gen, <code>BTFT0017</code> / <code>00014B</code>)</strong>.
</p>

<p align="center">
  <img src="assets/ui-preview.jpg" width="380" alt="ClipStage MenuBarExtra UI" />
</p>

Pure **Swift 6** (`SwiftPM`), zero third-party package dependencies, zero virtual audio driver required (uses macOS `AudioHardwareCreateProcessTap` + Apple `AUSpatialMixer`).

## Features

- **Native Apple `AUSpatialMixer` Spatial Rendering**: Captures system audio routed to your FreeClip via CoreAudio Process Tap (`mutedWhenTapped`), renders through Apple's built-in `AUSpatialMixer` (`HRTF HQ` / `HRTF` / `Auto` + optional room reverb), and plays binaural stereo back to FreeClip.
- **32 Hz FreeClip IMU Head Tracking (`2B A7` / `2B 58` / `2B 59`)**: Direct in-process POSIX SPP reader (`/dev/cu.HUAWEIFreeClip`), automatic `ACK=2 (busy)` retry, AAM16 quaternion axis mapping `{f0, f2, -f3, -f1}`, automatic recentering (`q0⁻¹ · q`), SLERP smoothing, and direct Global head-pose injection (`AUSpatialMixer` params `19/20/21`).
- **Device Telemetry & Wear Detection**: Live L/R/Case battery (`01 08`), firmware/model readout (`01 07`), and in-ear wear state (`2B AC` / `2B 25`) with automatic IMU pause when earbuds are removed.
- **SwiftUI Menu-Bar App (`FreeClipSpatial`) + CLI (`freeclip-cli`)**: Real-time head-compass visualization, one-click Recenter, SLERP & axis inversion tuning, plus read-only/verified HOTA firmware checker (`FreeClipOTA`).

## Build & Run

```bash
# Run unit tests
swift test

# Build release binaries
swift build -c release

# Launch the SwiftUI Menu-Bar App
.build/release/FreeClipSpatial

# Or use the CLI directly:
.build/release/freeclip-cli info
.build/release/freeclip-cli imu --seconds 10 --record /tmp/imu.txt
.build/release/freeclip-cli spatial --algo hrtfhq --reverb 18
.build/release/freeclip-cli ota --model BTFT0017 --all
```

## License & Upstream Notices

- Original code in this repository (`FreeClipSPP`, `FreeClipOTA`, `FreeClipApp`, `FreeClipCLI`) is licensed under **MIT + No Capture License (`MITNC-1.1`)** — see [LICENSE](LICENSE).
- `Sources/SpatialEngine/` is derived from [yukij3/atmos-control](https://github.com/yukij3/atmos-control) under the **MIT License** — see [NOTICE](NOTICE) and [THIRD_PARTY_LICENSES/atmos-control-MIT.txt](THIRD_PARTY_LICENSES/atmos-control-MIT.txt).
- Protocol research acknowledgments (clean-room reimplementation, zero GPL code copied): `melianmiko/OpenFreebuds`, `ByteJuno/HuaweiPods-ColorOS`, `yuxqiu/headup`.
