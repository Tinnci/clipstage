import FreeClipOTA
import FreeClipSPP
import SpatialEngine
import SwiftUI

@main
struct FreeClipSpatialApp: App {
    @State private var controller = AppController()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(controller: controller)
                .frame(width: 340)
        } label: {
            Image(systemName: controller.spatialEnabled ? "spatial.audio" : "earbuds")
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarContentView: View {
    @Bindable var controller: AppController
    @State private var showTuning = false
    @State private var showOTA = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            Divider()
            batteryAndWearRow
            spatialControlsSection
            if controller.spatialEnabled && controller.headTrackingEnabled {
                headPoseCard
            }
            DisclosureGroup("Spatial & IMU Tuning", isExpanded: $showTuning) {
                tuningSection
            }
            .font(.subheadline.weight(.medium))

            DisclosureGroup("Firmware (HOTA \(controller.deviceInfo.deviceModel.isEmpty ? "BTFT0017" : controller.deviceInfo.deviceModel))", isExpanded: $showOTA) {
                otaSection
            }
            .font(.subheadline.weight(.medium))

            Divider()
            footerSection
        }
        .padding(14)
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            Image(systemName: controller.spatialEnabled ? "waveform.circle.fill" : "earbuds")
                .font(.title2)
                .foregroundStyle(controller.spatialEnabled ? .blue : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("HUAWEI FreeClip Spatial")
                    .font(.headline)
                Text(controller.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button(controller.isConnected ? "Disconnect" : "Connect") {
                if controller.isConnected {
                    controller.disconnectFreeClip()
                } else {
                    controller.connectFreeClip()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var batteryAndWearRow: some View {
        HStack(spacing: 8) {
            MetricBadge(
                title: "L",
                value: controller.battery.left >= 0 ? "\(controller.battery.left)%" : "—",
                accent: controller.wearState.leftInEar ? .green : .secondary
            )
            MetricBadge(
                title: "R",
                value: controller.battery.right >= 0 ? "\(controller.battery.right)%" : "—",
                accent: controller.wearState.rightInEar ? .green : .secondary
            )
            MetricBadge(
                title: "Case",
                value: controller.battery.chargingCase >= 0 ? "\(controller.battery.chargingCase)%" : "—",
                accent: .secondary
            )
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(controller.deviceInfo.firmwareVersion.isEmpty ? "FW: —" : controller.deviceInfo.firmwareVersion)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(controller.wearState.anyInEar ? "In Ear" : "Out of Ear")
                    .font(.caption2)
                    .foregroundStyle(controller.wearState.anyInEar ? .green : .secondary)
            }
        }
    }

    private var spatialControlsSection: some View {
        VStack(spacing: 8) {
            HStack {
                Toggle("Apple AUSpatialMixer", isOn: Binding(
                    get: { controller.spatialEnabled },
                    set: { $0 ? controller.startSpatial() : controller.stopSpatial() }
                ))
                .toggleStyle(.switch)
                Spacer()
                if controller.spatialEnabled {
                    Text(String(format: "%.1f dB", controller.peakDB))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Toggle("FreeClip 32 Hz Head Tracking", isOn: Binding(
                    get: { controller.headTrackingEnabled },
                    set: { controller.setHeadTracking($0) }
                ))
                .toggleStyle(.switch)
                Spacer()
                Button("Recenter") {
                    controller.recenterHeadPose()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!controller.spatialEnabled || !controller.headTrackingEnabled)
            }
        }
    }

    private var headPoseCard: some View {
        HStack(spacing: 12) {
            HeadCompassView(yawDeg: controller.pose.yaw, pitchDeg: controller.pose.pitch)
                .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Yaw").foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%+6.1f°", controller.pose.yaw)).monospacedDigit()
                }
                HStack {
                    Text("Pitch").foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%+6.1f°", controller.pose.pitch)).monospacedDigit()
                }
                HStack {
                    Text("Roll").foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%+6.1f°", controller.pose.roll)).monospacedDigit()
                }
                HStack {
                    Text("IMU").foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.1f Hz · %@", controller.imuRateHz, controller.imuAckStatus))
                        .font(.caption2.monospacedDigit())
                }
            }
            .font(.caption)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var tuningSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Algorithm", selection: $controller.algorithm) {
                Text("HRTF HQ").tag(SpatAlgorithm.hrtfHQ)
                Text("HRTF").tag(SpatAlgorithm.hrtf)
                Text("Auto").tag(SpatAlgorithm.useOutputType)
            }
            .pickerStyle(.segmented)

            Toggle("Room Reverb", isOn: $controller.reverbEnabled)
            if controller.reverbEnabled {
                HStack {
                    Text("Blend").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $controller.reverbBlend, in: 0...50)
                    Text("\(Int(controller.reverbBlend))%").font(.caption.monospacedDigit()).frame(width: 32)
                }
            }

            HStack {
                Text("SLERP").font(.caption).foregroundStyle(.secondary)
                Slider(value: $controller.smoothingAlpha, in: 0.1...1.0)
                Text(String(format: "%.2f", controller.smoothingAlpha)).font(.caption.monospacedDigit()).frame(width: 32)
            }

            HStack(spacing: 10) {
                Toggle("Inv Yaw", isOn: $controller.invertYaw).toggleStyle(.checkbox)
                Toggle("Inv Pitch", isOn: $controller.invertPitch).toggleStyle(.checkbox)
                Toggle("Inv Roll", isOn: $controller.invertRoll).toggleStyle(.checkbox)
            }
            .font(.caption)

            Toggle("Auto-pause IMU when removed", isOn: $controller.autoPauseWhenRemoved)
                .font(.caption)
        }
        .padding(.top, 6)
    }

    private var otaSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(controller.otaChecking ? "Checking…" : "Check HOTA Versions") {
                    controller.checkOTAVersions()
                }
                .disabled(controller.otaChecking)
                .controlSize(.small)
                Spacer()
                if !controller.otaVersions.isEmpty {
                    Text("\(controller.otaVersions.count) versions")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let err = controller.otaError {
                Text(err).font(.caption2).foregroundStyle(.red)
            }
            ForEach(controller.otaVersions.prefix(5)) { comp in
                HStack {
                    Text(comp.version).font(.caption2.monospaced()).lineLimit(1)
                    Spacer()
                    Text(String(comp.createTime.prefix(10))).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.top, 6)
    }

    private var footerSection: some View {
        HStack {
            Button("Refresh") {
                controller.refreshDeviceMetadata()
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .disabled(!controller.isConnected)
            Spacer()
            Button("Quit") {
                controller.stopSpatial()
                controller.disconnectFreeClip()
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

private struct MetricBadge: View {
    let title: String
    let value: String
    let accent: Color

    var body: some View {
        VStack(spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(accent)
            Text(value).font(.caption.monospacedDigit().weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct HeadCompassView: View {
    let yawDeg: Float
    let pitchDeg: Float

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 - 4
            let ring = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            ctx.stroke(ring, with: .color(.secondary.opacity(0.4)), lineWidth: 1.5)

            // Forward reference tick (top)
            var topTick = Path()
            topTick.move(to: CGPoint(x: center.x, y: center.y - radius))
            topTick.addLine(to: CGPoint(x: center.x, y: center.y - radius + 5))
            ctx.stroke(topTick, with: .color(.secondary), lineWidth: 1.5)

            // Yaw pointer
            let rad = Double(-yawDeg - 90) * .pi / 180.0
            let tip = CGPoint(x: center.x + cos(rad) * (radius - 4), y: center.y + sin(rad) * (radius - 4))
            var arrow = Path()
            arrow.move(to: center)
            arrow.addLine(to: tip)
            ctx.stroke(arrow, with: .color(.blue), lineWidth: 2.5)

            // Pitch dot
            let py = max(-radius + 6, min(radius - 6, CGFloat(-pitchDeg / 90.0) * (radius - 6)))
            let dot = Path(ellipseIn: CGRect(x: center.x - 3, y: center.y + py - 3, width: 6, height: 6))
            ctx.fill(dot, with: .color(.blue))
        }
    }
}
