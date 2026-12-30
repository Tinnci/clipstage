import AppKit
import FreeClipOTA
import FreeClipSPP
import SpatialEngine
import SwiftUI

@main
struct FreeClipSpatialApp: App {
    @State private var controller: AppController

    init() {
        ClipStageLog.shared.source = "app"
        let ctrl = AppController()
        _controller = State(initialValue: ctrl)
    }

    var body: some Scene {
        MenuBarExtra {
            ClipStagePopoverView(controller: controller)
                .frame(width: 356)
        } label: {
            Image(systemName: menuBarSymbolName)
                .symbolRenderingMode(.hierarchical)
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarSymbolName: String {
        if controller.staleChannelWarning {
            return "exclamationmark.triangle.fill"
        }
        return controller.spatialEnabled ? "dot.radiowaves.left.and.right" : "earbuds"
    }
}

private enum PopoverTab: String, CaseIterable, Identifiable {
    case stage = "Stage"
    case tuning = "Tuning"
    case system = "System"
    var id: String { rawValue }
}

// MARK: - Main Popover (macOS Control Center HIG style: compact, zero-bloat tabbed surface)

private struct ClipStagePopoverView: View {
    @Bindable var controller: AppController
    @State private var activeTab: PopoverTab = .stage

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            headerSection
            batteryCapsuleRow

            if controller.staleChannelWarning {
                staleChannelBanner
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Clean macOS segmented navigation keeps popover height compact & predictable
            Picker("", selection: $activeTab) {
                ForEach(PopoverTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            Group {
                switch activeTab {
                case .stage:  stageTabView
                case .tuning: tuningTabView
                case .system: systemTabView
                }
            }
            .animation(.snappy(duration: 0.18), value: activeTab)

            Divider().opacity(0.35)
            footerBar
        }
        .padding(14)
        .background(.ultraThinMaterial)
        .animation(.snappy(duration: 0.2), value: controller.staleChannelWarning)
    }

    // MARK: Header

    private var headerSection: some View {
        HStack(spacing: 11) {
            FreeClipEmblemView(active: controller.spatialEnabled)
                .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 1) {
                Text("ClipStage")
                    .font(.system(size: 15, weight: .semibold))
                Text(controller.deviceInfo.deviceModel.isEmpty ? "HUAWEI FreeClip" : "HUAWEI FreeClip · \(controller.deviceInfo.deviceModel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                if controller.isConnected {
                    controller.disconnectFreeClip()
                } else {
                    controller.connectFreeClip()
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 6, height: 6)
                    Text(statusPillText)
                        .font(.caption2.weight(.medium))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(statusPillBg, in: Capsule())
                .overlay(Capsule().strokeBorder(statusPillStroke, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .help(controller.isConnected ? "Disconnect FreeClip SPP" : "Connect FreeClip SPP")
        }
    }

    private var statusDotColor: Color {
        if controller.staleChannelWarning { return .orange }
        if !controller.isConnected { return .secondary }
        return controller.wearState.anyInEar ? .green : .blue
    }

    private var statusPillText: String {
        if controller.staleChannelWarning { return "SPP Stale" }
        if !controller.isConnected { return "Connect" }
        return controller.wearState.anyInEar ? "Connected · In Ear" : "Connected"
    }

    private var statusPillBg: Color {
        if controller.staleChannelWarning { return Color.orange.opacity(0.16) }
        if !controller.isConnected { return Color.primary.opacity(0.06) }
        return (controller.wearState.anyInEar ? Color.green : Color.blue).opacity(0.14)
    }

    private var statusPillStroke: Color {
        if controller.staleChannelWarning { return Color.orange.opacity(0.45) }
        if !controller.isConnected { return Color.primary.opacity(0.12) }
        return (controller.wearState.anyInEar ? Color.green : Color.blue).opacity(0.35)
    }

    // MARK: Stale SPP Recovery Banner

    private var staleChannelBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
            Text("SPP channel silent — reconnect FreeClip or reset BT.")
                .font(.caption2)
                .foregroundStyle(.primary.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(controller.isResettingBluetooth ? "Resetting…" : "Reset SPP") {
                controller.resetSPPConnection()
            }
            .controlSize(.mini)
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(controller.isResettingBluetooth)
            .help("Reconnect only FreeClip via IOBluetooth (no password)")
            Button("BTd") {
                controller.resetBluetoothDaemon()
            }
            .controlSize(.mini)
            .disabled(controller.isResettingBluetooth)
            .help("Hard fallback: restart macOS bluetoothd (requires admin password)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.75)
        )
    }

    // MARK: Battery Capsules

    private var batteryCapsuleRow: some View {
        HStack(spacing: 8) {
            BatteryCapsule(badge: "L", isCircularBadge: true, percent: controller.battery.left)
            BatteryCapsule(badge: "R", isCircularBadge: true, percent: controller.battery.right)
            BatteryCapsule(badge: "Case", isCircularBadge: false, percent: controller.battery.chargingCase)
        }
    }

    // MARK: Tab 1 — Stage (Radar + Primary Toggles)

    private var stageTabView: some View {
        VStack(spacing: 10) {
            // 3D Soundstage Radar Card
            VStack(spacing: 10) {
                ZStack(alignment: .topTrailing) {
                    SoundstageRadarView(
                        yawDeg: controller.pose.yaw,
                        pitchDeg: controller.pose.pitch,
                        active: controller.spatialEnabled && controller.headTrackingEnabled
                    )
                    .frame(height: 176)
                    .frame(maxWidth: .infinity)

                    if controller.spatialEnabled {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(String(format: "%.0f Hz", controller.imuRateHz))
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                            Text(controller.imuAckStatus)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }
                        .padding(6)
                    }
                }

                HStack(alignment: .center, spacing: 14) {
                    PoseReadout(label: "Yaw", value: controller.pose.yaw)
                    PoseReadout(label: "Pitch", value: controller.pose.pitch)
                    PoseReadout(label: "Roll", value: controller.pose.roll)
                    Spacer()
                    Button {
                        controller.recenterHeadPose()
                    } label: {
                        Label("Recenter", systemImage: "safari")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.10), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Recenter head orientation (⌘R)")
                    .disabled(!controller.spatialEnabled || !controller.headTrackingEnabled)
                    .opacity((!controller.spatialEnabled || !controller.headTrackingEnabled) ? 0.45 : 1.0)
                }
            }
            .padding(12)
            .cardSurface()

            // Primary Spatial Switches + Stereo Meter
            VStack(spacing: 9) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Apple AUSpatialMixer")
                            .font(.subheadline.weight(.medium))
                        StereoLevelMeter(peakL: controller.peakL, peakR: controller.peakR, active: controller.spatialEnabled)
                            .frame(width: 110, height: 6)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { controller.spatialEnabled },
                        set: { $0 ? controller.startSpatial() : controller.stopSpatial() }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                Divider().opacity(0.35)

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("32 Hz Head Tracking")
                            .font(.subheadline.weight(.medium))
                        Text("FreeClip SPP 2B 59 · AAM16")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { controller.headTrackingEnabled },
                        set: { controller.setHeadTracking($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }
            .padding(12)
            .cardSurface()
        }
    }

    // MARK: Tab 2 — Tuning (HRTF, Reverb, SLERP, Axes)

    private var tuningTabView: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Spatial Renderer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Picker("", selection: $controller.algorithm) {
                    Text("HRTF HQ").tag(SpatAlgorithm.hrtfHQ)
                    Text("HRTF").tag(SpatAlgorithm.hrtf)
                    Text("Auto").tag(SpatAlgorithm.useOutputType)
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                Toggle("Room Reverb", isOn: $controller.reverbEnabled)
                    .font(.subheadline)
                    .toggleStyle(.switch)

                if controller.reverbEnabled {
                    HStack(spacing: 10) {
                        Text("Blend")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .leading)
                        Slider(value: $controller.reverbBlend, in: 0...50)
                            .controlSize(.small)
                        Text("\(Int(controller.reverbBlend))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 32, alignment: .trailing)
                    }

                    Picker("Room", selection: $controller.roomType) {
                        Text("Small").tag(ReverbRoomType.small)
                        Text("Medium").tag(ReverbRoomType.medium)
                        Text("Large").tag(ReverbRoomType.large)
                    }
                    .pickerStyle(.segmented)
                }
            }
            .padding(12)
            .cardSurface()

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("IMU & Head Pose")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset") { controller.resetTuningDefaults() }
                        .controlSize(.mini)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Text("SLERP")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .leading)
                    Slider(value: $controller.smoothingAlpha, in: 0.1...1.0)
                        .controlSize(.small)
                    Text(String(format: "%.2f", controller.smoothingAlpha))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 32, alignment: .trailing)
                }

                HStack(spacing: 12) {
                    Toggle("Inv Yaw", isOn: $controller.invertYaw).toggleStyle(.checkbox)
                    Toggle("Inv Pitch", isOn: $controller.invertPitch).toggleStyle(.checkbox)
                    Toggle("Inv Roll", isOn: $controller.invertRoll).toggleStyle(.checkbox)
                }
                .font(.caption)

                Toggle("Auto-pause IMU when removed", isOn: $controller.autoPauseWhenRemoved)
                    .font(.caption)
                    .toggleStyle(.checkbox)
            }
            .padding(12)
            .cardSurface()
        }
    }

    // MARK: Tab 3 — System (Firmware HOTA + Observability Logs + Login Item)

    private var systemTabView: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Firmware HOTA Card
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Firmware HOTA")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(shortFirmwareLabel)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                    }
                    Spacer()
                    Button(controller.otaChecking ? "Checking…" : "Check") {
                        controller.checkOTAVersions()
                    }
                    .controlSize(.small)
                    .disabled(controller.otaChecking)
                }

                if let err = controller.otaError {
                    Text(err).font(.caption2).foregroundStyle(.red)
                }
                if !controller.otaVersions.isEmpty {
                    Divider().opacity(0.3)
                    ForEach(controller.otaVersions.prefix(4)) { comp in
                        HStack {
                            Text(comp.version)
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(1)
                            Spacer()
                            Text(String(comp.createTime.prefix(10)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(11)
            .cardSurface()

            // Live Diagnostics & Logs Card
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(String(format: "dt %.1fms", controller.transportMetrics.avgSampleIntervalMs))
                    Text("gaps \(controller.transportMetrics.imuSeqGaps)")
                        .foregroundStyle(controller.transportMetrics.imuSeqGaps > 0 ? .orange : .secondary)
                    Text("crc \(controller.transportMetrics.crcFailures)")
                        .foregroundStyle(controller.transportMetrics.crcFailures > 0 ? .orange : .secondary)
                    Text("rx \(controller.transportMetrics.rxBytes)B")
                    Spacer()
                    Text("ring \(controller.ringFill)")
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(controller.recentLogs.suffix(35).reversed()) { entry in
                            Text(entry.formattedLine)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(logColor(entry.level))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(height: 106)
                .padding(6)
                .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 6))

                HStack(spacing: 6) {
                    Button("Copy") { controller.copyLogsToClipboard() }
                        .controlSize(.mini)
                        .help("Copy diagnostic logs to clipboard")
                    Button("Clear") { controller.clearLogs() }
                        .controlSize(.mini)
                    Button(controller.isResettingBluetooth ? "Resetting…" : "Reset SPP") {
                        controller.resetSPPConnection()
                    }
                    .controlSize(.mini)
                    .disabled(controller.isResettingBluetooth)
                    .help("Disconnect & reconnect only FreeClip via IOBluetooth (no password)")
                    Button("Reset BTd") {
                        controller.resetBluetoothDaemon()
                    }
                    .controlSize(.mini)
                    .disabled(controller.isResettingBluetooth)
                    .help("Hard fallback: restart macOS bluetoothd (requires admin password)")
                    Spacer()
                    Toggle("Login", isOn: Binding(
                        get: { controller.launchAtLogin },
                        set: { controller.setLaunchAtLogin($0) }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.caption2)
                    .help("Launch ClipStage at Login")
                }
            }
            .padding(11)
            .cardSurface()
        }
        .onAppear { controller.refreshDiagnostics() }
    }

    // MARK: Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            Text(controller.statusMessage)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button {
                controller.refreshDeviceMetadata()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(!controller.isConnected)
            .help("Refresh FreeClip battery & device info")

            Button("Quit") {
                controller.stopSpatial()
                controller.disconnectFreeClip()
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, 2)
    }

    private var shortFirmwareLabel: String {
        let fw = controller.deviceInfo.firmwareVersion
        if fw.isEmpty { return "BTFT0017 · Not queried" }
        return fw.replacingOccurrences(of: "HarmonyOS ", with: "v")
    }

    private func logColor(_ level: ClipLogLevel) -> Color {
        switch level {
        case .debug:   return .secondary
        case .info:    return .primary.opacity(0.85)
        case .warning: return .orange
        case .error:   return .red
        }
    }
}

// MARK: - View Modifiers & Subviews

private extension View {
    func cardSurface() -> some View {
        self
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
            )
    }
}

private struct StereoLevelMeter: View {
    let peakL: Float
    let peakR: Float
    let active: Bool

    var body: some View {
        VStack(spacing: 2) {
            meterRow(level: active ? peakL : 0)
            meterRow(level: active ? peakR : 0)
        }
    }

    private func meterRow(level: Float) -> some View {
        GeometryReader { geo in
            let norm = CGFloat(min(1.0, max(0.0, pow(Double(level), 0.45))))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                if norm > 0.01 {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.green, .cyan, .orange],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(3, geo.size.width * norm))
                }
            }
        }
        .frame(height: 2.2)
    }
}

private struct FreeClipEmblemView: View {
    let active: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: active
                            ? [Color(red: 0.10, green: 0.18, blue: 0.34), Color(red: 0.06, green: 0.09, blue: 0.18)]
                            : [Color.primary.opacity(0.10), Color.primary.opacity(0.05)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(active ? 0.22 : 0.10), lineWidth: 0.8)
                )

            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                var bridge = Path()
                bridge.addArc(
                    center: CGPoint(x: w * 0.50, y: h * 0.48),
                    radius: w * 0.27,
                    startAngle: .degrees(140),
                    endAngle: .degrees(38),
                    clockwise: false
                )
                ctx.stroke(
                    bridge,
                    with: .linearGradient(
                        Gradient(colors: [Color.white.opacity(0.95), Color.cyan.opacity(active ? 0.85 : 0.45)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: w, y: h)
                    ),
                    style: StrokeStyle(lineWidth: 3.2, lineCap: .round)
                )
                let ball = Path(ellipseIn: CGRect(x: w * 0.19, y: h * 0.48, width: w * 0.24, height: w * 0.24))
                ctx.fill(ball, with: .color(.white.opacity(0.92)))

                let bean = Path(roundedRect: CGRect(x: w * 0.57, y: h * 0.44, width: w * 0.19, height: h * 0.34), cornerRadius: 5)
                ctx.fill(bean, with: .color(.white.opacity(0.82)))
            }
        }
    }
}

private struct BatteryCapsule: View {
    let badge: String
    let isCircularBadge: Bool
    let percent: Int

    var body: some View {
        HStack(spacing: 5) {
            if isCircularBadge {
                Text(badge)
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 15, height: 15)
                    .background(Color.primary.opacity(0.18), in: Circle())
            } else {
                Text(badge)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(percent >= 0 ? "\(percent)%" : "—")
                .font(.caption.monospacedDigit().weight(.medium))
            BatteryMiniBar(percent: percent)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
    }
}

private struct BatteryMiniBar: View {
    let percent: Int

    var body: some View {
        let clamped = max(0, min(100, percent))
        let fillColor: Color = percent < 0 ? .secondary.opacity(0.3) : (clamped <= 20 ? .orange : .green)
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(Color.primary.opacity(0.35), lineWidth: 0.8)
                    .frame(width: 16, height: 8)
                if percent >= 0 {
                    RoundedRectangle(cornerRadius: 1.2)
                        .fill(fillColor)
                        .frame(width: max(2, 12.5 * CGFloat(clamped) / 100.0), height: 5)
                        .padding(.leading, 1.8)
                }
            }
            RoundedRectangle(cornerRadius: 0.8)
                .fill(Color.primary.opacity(0.35))
                .frame(width: 1.5, height: 3.5)
        }
    }
}

private struct PoseReadout: View {
    let label: String
    let value: Float

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(String(format: "%+.1f°", value))
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .monospacedDigit()
        }
    }
}

private struct SoundstageRadarView: View {
    let yawDeg: Float
    let pitchDeg: Float
    let active: Bool

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outerR = min(size.width, size.height) * 0.39

            for factor in [1.0, 0.68, 0.36] {
                let r = outerR * factor
                let ring = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                ctx.stroke(ring, with: .color(.primary.opacity(factor == 1.0 ? 0.24 : 0.12)), lineWidth: factor == 1.0 ? 1.2 : 0.8)
            }

            var cross = Path()
            cross.move(to: CGPoint(x: center.x - outerR, y: center.y))
            cross.addLine(to: CGPoint(x: center.x + outerR, y: center.y))
            cross.move(to: CGPoint(x: center.x, y: center.y - outerR))
            cross.addLine(to: CGPoint(x: center.x, y: center.y + outerR))
            ctx.stroke(cross, with: .color(.primary.opacity(0.09)), lineWidth: 0.8)

            for i in 0..<72 {
                let angle = Double(i) * 5.0 * .pi / 180.0
                let major = (i % 6 == 0)
                let r0 = outerR + 1.5
                let r1 = outerR + (major ? 6.5 : 3.5)
                var tick = Path()
                tick.move(to: CGPoint(x: center.x + cos(angle) * r0, y: center.y + sin(angle) * r0))
                tick.addLine(to: CGPoint(x: center.x + cos(angle) * r1, y: center.y + sin(angle) * r1))
                ctx.stroke(tick, with: .color(.primary.opacity(major ? 0.32 : 0.14)), lineWidth: major ? 1.1 : 0.7)
            }

            let labels: [(String, CGPoint)] = [
                ("N", CGPoint(x: center.x, y: center.y - outerR - 15)),
                ("S", CGPoint(x: center.x, y: center.y + outerR + 15)),
                ("W", CGPoint(x: center.x - outerR - 16, y: center.y)),
                ("E", CGPoint(x: center.x + outerR + 16, y: center.y)),
            ]
            for (text, pt) in labels {
                ctx.draw(
                    Text(text).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary),
                    at: pt
                )
            }

            let headingDeg = Double(-yawDeg - 90)
            let spread = 16.0
            let coneR = outerR + 3
            var cone = Path()
            cone.move(to: center)
            cone.addArc(
                center: center,
                radius: coneR,
                startAngle: .degrees(headingDeg - spread),
                endAngle: .degrees(headingDeg + spread),
                clockwise: false
            )
            cone.closeSubpath()

            let tipX = center.x + cos(headingDeg * .pi / 180.0) * coneR
            let tipY = center.y + sin(headingDeg * .pi / 180.0) * coneR
            let coneColor = active ? Color.cyan : Color.secondary
            ctx.fill(
                cone,
                with: .linearGradient(
                    Gradient(colors: [coneColor.opacity(active ? 0.62 : 0.22), coneColor.opacity(0.04)]),
                    startPoint: center,
                    endPoint: CGPoint(x: tipX, y: tipY)
                )
            )
            ctx.stroke(cone, with: .color(coneColor.opacity(active ? 0.55 : 0.18)), lineWidth: 0.9)

            let headR: CGFloat = 9.5
            let head = Path(ellipseIn: CGRect(x: center.x - headR, y: center.y - headR, width: headR * 2, height: headR * 2))
            ctx.fill(head, with: .color(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
            ctx.stroke(head, with: .color(.primary.opacity(0.7)), lineWidth: 1.4)

            let py = max(-headR + 3, min(headR - 3, CGFloat(-pitchDeg / 90.0) * (headR - 3)))
            let pDot = Path(ellipseIn: CGRect(x: center.x - 2.2, y: center.y + py - 2.2, width: 4.4, height: 4.4))
            ctx.fill(pDot, with: .color(active ? .cyan : .secondary))
        }
    }
}
