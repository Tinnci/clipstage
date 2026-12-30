import AppKit
import CoreAudio
import Foundation
import FreeClipOTA
import FreeClipSPP
import IOBluetooth
import Observation
import ServiceManagement
import SpatialEngine

@Observable
@MainActor
final class AppController {
    // MARK: - Connection & Device State
    var isConnected = false
    var portPath = ""
    var statusMessage = "Ready"
    var staleChannelWarning = false
    var isResettingBluetooth = false
    var deviceInfo = FreeClipDeviceInfo()
    var battery = FreeClipBattery()
    var wearState = FreeClipWearState()

    // MARK: - Spatial & Head-Tracking State
    var spatialEnabled = false
    var headTrackingEnabled: Bool {
        didSet { UserDefaults.standard.set(headTrackingEnabled, forKey: Keys.headTracking) }
    }
    var autoPauseWhenRemoved: Bool {
        didSet { UserDefaults.standard.set(autoPauseWhenRemoved, forKey: Keys.autoPause) }
    }
    var launchAtLogin: Bool = false

    var imuRateHz: Double = 0
    var imuAckStatus = "—"
    var pose = HeadPoseDegrees()
    var peakL: Float = 0
    var peakR: Float = 0
    var peakDB: Double = -120
    var ringFill: UInt64 = 0
    var transportMetrics = FreeClipTransportMetrics()
    var recentLogs: [ClipLogEntry] = []

    // MARK: - Persisted Tuning Parameters
    var algorithm: SpatAlgorithm {
        didSet {
            UserDefaults.standard.set(algorithm.rawValue, forKey: Keys.algorithm)
            applySpatialConfig()
        }
    }
    var reverbEnabled: Bool {
        didSet {
            UserDefaults.standard.set(reverbEnabled, forKey: Keys.reverbEnabled)
            applySpatialConfig()
        }
    }
    var reverbBlend: Float {
        didSet {
            UserDefaults.standard.set(reverbBlend, forKey: Keys.reverbBlend)
            applySpatialConfig()
        }
    }
    var roomType: ReverbRoomType {
        didSet {
            UserDefaults.standard.set(roomType.rawValue, forKey: Keys.roomType)
            applySpatialConfig()
        }
    }
    var smoothingAlpha: Float {
        didSet {
            UserDefaults.standard.set(smoothingAlpha, forKey: Keys.smoothingAlpha)
            poseProcessor.smoothingAlpha = smoothingAlpha
        }
    }
    var invertYaw: Bool {
        didSet {
            UserDefaults.standard.set(invertYaw, forKey: Keys.invertYaw)
            poseProcessor.invertYaw = invertYaw
        }
    }
    var invertPitch: Bool {
        didSet {
            UserDefaults.standard.set(invertPitch, forKey: Keys.invertPitch)
            poseProcessor.invertPitch = invertPitch
        }
    }
    var invertRoll: Bool {
        didSet {
            UserDefaults.standard.set(invertRoll, forKey: Keys.invertRoll)
            poseProcessor.invertRoll = invertRoll
        }
    }

    // MARK: - OTA State
    var otaChecking = false
    var otaVersions: [FreeClipOTAComponent] = []
    var otaError: String?

    // MARK: - Internals
    private enum Keys {
        static let headTracking = "clipstage.headTracking"
        static let autoPause = "clipstage.autoPause"
        static let algorithm = "clipstage.algorithm"
        static let reverbEnabled = "clipstage.reverbEnabled"
        static let reverbBlend = "clipstage.reverbBlend"
        static let roomType = "clipstage.roomType"
        static let smoothingAlpha = "clipstage.smoothingAlpha"
        static let invertYaw = "clipstage.invertYaw"
        static let invertPitch = "clipstage.invertPitch"
        static let invertRoll = "clipstage.invertRoll"
    }

    private let spp = FreeClipSession()
    fileprivate let poseProcessor = HeadPoseProcessor()
    fileprivate let engine = SpatialEngine()
    private var processTap: ProcessTap?
    private let otaClient = FreeClipOTAClient()
    private var bridge: SPPDelegateBridge?
    private var telemetryTimer: Timer?
    private var telemetryTickCount = 0
    private var sampleWindowCount = 0
    private var lastRateCheck = ProcessInfo.processInfo.systemUptime

    init() {
        let ud = UserDefaults.standard
        self.headTrackingEnabled = ud.object(forKey: Keys.headTracking) as? Bool ?? true
        self.autoPauseWhenRemoved = ud.object(forKey: Keys.autoPause) as? Bool ?? true
        self.algorithm = (ud.object(forKey: Keys.algorithm) as? UInt32).flatMap(SpatAlgorithm.init(rawValue:)) ?? .hrtfHQ
        self.reverbEnabled = ud.object(forKey: Keys.reverbEnabled) as? Bool ?? true
        self.reverbBlend = ud.object(forKey: Keys.reverbBlend) as? Float ?? 18
        self.roomType = (ud.object(forKey: Keys.roomType) as? UInt32).flatMap(ReverbRoomType.init(rawValue:)) ?? .medium
        self.smoothingAlpha = ud.object(forKey: Keys.smoothingAlpha) as? Float ?? 0.35
        self.invertYaw = ud.object(forKey: Keys.invertYaw) as? Bool ?? false
        self.invertPitch = ud.object(forKey: Keys.invertPitch) as? Bool ?? false
        self.invertRoll = ud.object(forKey: Keys.invertRoll) as? Bool ?? false
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)

        let b = SPPDelegateBridge(controller: self, processor: poseProcessor, engine: engine)
        self.bridge = b
        self.spp.delegate = b
        self.poseProcessor.useAAM16Mapping = true
        self.poseProcessor.smoothingAlpha = smoothingAlpha
        self.poseProcessor.invertYaw = invertYaw
        self.poseProcessor.invertPitch = invertPitch
        self.poseProcessor.invertRoll = invertRoll

        self.engine.logger = { msg in
            ClipStageLog.shared.info(.spatial, msg)
        }
        ClipStageLog.shared.info(.ui, "ClipStage initialized (log sink: \(ClipStageLog.shared.logFilePath))")
        self.recentLogs = ClipStageLog.shared.recentEntries(limit: 80)

        // Best practice: auto-connect if FreeClip serial port is already present
        if !FreeClipSession.discoverPorts(nameFilter: "FreeClip").isEmpty {
            connectFreeClip()
        }
        startTelemetryTimer()
    }

    // MARK: - Launch at Login

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            ClipStageLog.shared.info(.ui, "Launch at login set to \(launchAtLogin)")
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            ClipStageLog.shared.warn(.ui, "Launch at login update failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Diagnostics Helpers

    func copyLogsToClipboard() {
        let text = ClipStageLog.shared.exportText()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        ClipStageLog.shared.info(.ui, "Copied \(recentLogs.count) log lines to clipboard")
        refreshDiagnostics()
    }

    func copyBluetoothResetCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("sudo killall bluetoothd", forType: .string)
        statusMessage = "Copied: sudo killall bluetoothd"
        ClipStageLog.shared.info(.ui, "Copied bluetoothd reset command to clipboard")
    }

    /// Tier 1 (Passwordless, single-device): Drop and re-establish only the FreeClip Bluetooth ACL link
    /// via native IOBluetooth, tearing down any stale RFCOMM/SPP handle without affecting other BT devices.
    func resetSPPConnection() {
        guard !isResettingBluetooth else { return }
        isResettingBluetooth = true
        let wasSpatial = spatialEnabled
        if wasSpatial {
            stopSpatial()
        }
        disconnectFreeClip()
        statusMessage = "Reconnecting FreeClip BT…"
        ClipStageLog.shared.info(.spp, "Starting passwordless single-device BT reconnect for FreeClip")

        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (ok: Bool, message: String) in
                guard let device = Self.findPairedFreeClipDevice() else {
                    return (false, "No paired FreeClip found in IOBluetooth")
                }
                let devName = device.name ?? device.addressString ?? "FreeClip"
                if device.isConnected() {
                    let closeRc = device.closeConnection()
                    ClipStageLog.shared.info(.spp, "IOBluetooth closeConnection(\(devName)) rc=\(closeRc)")
                    try? await Task.sleep(for: .milliseconds(1800))
                }
                var openRc = device.openConnection()
                if openRc != kIOReturnSuccess {
                    try? await Task.sleep(for: .milliseconds(800))
                    openRc = device.openConnection()
                }
                ClipStageLog.shared.info(.spp, "IOBluetooth openConnection(\(devName)) rc=\(openRc)")
                guard openRc == kIOReturnSuccess else {
                    return (false, "IOBluetooth reconnect failed (rc=\(openRc))")
                }
                // Wait briefly for /dev/cu.HUAWEIFreeClip & A2DP endpoints to settle
                try? await Task.sleep(for: .milliseconds(2500))
                return (true, "Reconnected \(devName)")
            }.value

            self.isResettingBluetooth = false
            if result.ok {
                ClipStageLog.shared.info(.spp, "Single-device BT reconnect succeeded; reopening SPP")
                self.statusMessage = "Reopening SPP…"
                self.connectFreeClip()
                if wasSpatial && self.isConnected {
                    self.startSpatial()
                }
            } else {
                ClipStageLog.shared.warn(.spp, "Single-device BT reconnect failed: \(result.message)")
                self.statusMessage = result.message
            }
            self.refreshDiagnostics()
        }
    }

    /// Tier 2 (Hard fallback, admin password): Restart macOS bluetoothd via native authorization dialog,
    /// then automatically reconnect the paired FreeClip via IOBluetooth and reopen SPP.
    func resetBluetoothDaemon() {
        guard !isResettingBluetooth else { return }
        isResettingBluetooth = true
        let wasSpatial = spatialEnabled
        if wasSpatial {
            stopSpatial()
        }
        disconnectFreeClip()
        statusMessage = "Resetting bluetoothd…"
        ClipStageLog.shared.warn(.spp, "User requested bluetoothd reset via macOS admin dialog")

        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (ok: Bool, message: String) in
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                proc.arguments = [
                    "-e",
                    "do shell script \"killall bluetoothd\" with administrator privileges",
                ]
                let errPipe = Pipe()
                proc.standardError = errPipe
                do {
                    try proc.run()
                    proc.waitUntilExit()
                } catch {
                    return (false, "Failed to invoke osascript: \(error.localizedDescription)")
                }
                guard proc.terminationStatus == 0 else {
                    let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return (false, errText.isEmpty ? "Authorization cancelled" : errText)
                }

                // Wait for launchd to respawn bluetoothd
                try? await Task.sleep(for: .seconds(4))

                // Reconnect paired FreeClip natively via IOBluetooth
                if let device = Self.findPairedFreeClipDevice() {
                    let rc = device.openConnection()
                    ClipStageLog.shared.info(.spp, "Post-bluetoothd IOBluetooth openConnection rc=\(rc)")
                    try? await Task.sleep(for: .seconds(3))
                } else {
                    try? await Task.sleep(for: .seconds(3))
                }
                return (true, "bluetoothd restarted")
            }.value

            self.isResettingBluetooth = false
            if result.ok {
                ClipStageLog.shared.info(.spp, "bluetoothd reset complete; reconnecting FreeClip SPP")
                self.statusMessage = "Reconnecting FreeClip…"
                self.connectFreeClip()
                if wasSpatial && self.isConnected {
                    self.startSpatial()
                }
            } else {
                ClipStageLog.shared.warn(.spp, "bluetoothd reset aborted: \(result.message)")
                self.statusMessage = result.message
            }
            self.refreshDiagnostics()
        }
    }

    nonisolated private static func findPairedFreeClipDevice() -> IOBluetoothDevice? {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return nil
        }
        return paired.first { dev in
            let name = (dev.name ?? "").lowercased()
            return name.contains("freeclip") || name.contains("freebuds") || name.contains("huawei")
        }
    }

    func clearLogs() {
        ClipStageLog.shared.clear()
        recentLogs = []
    }

    func refreshDiagnostics() {
        let m = spp.metrics
        transportMetrics = m
        staleChannelWarning = isConnected && m.rxSilenceTimeouts > 0 && m.rxBytes == 0
        recentLogs = ClipStageLog.shared.recentEntries(limit: 80)
    }

    // MARK: - SPP Actions

    func connectFreeClip() {
        staleChannelWarning = false
        do {
            try spp.connect(nameFilter: "FreeClip")
            isConnected = true
            portPath = spp.portPath
            statusMessage = "Connected (\(URL(fileURLWithPath: portPath).lastPathComponent))"
            if spatialEnabled && headTrackingEnabled {
                spp.startIMUStreaming()
            }
        } catch {
            isConnected = false
            statusMessage = error.localizedDescription
        }
        refreshDiagnostics()
    }

    func disconnectFreeClip() {
        spp.disconnect()
        isConnected = false
        staleChannelWarning = false
        imuRateHz = 0
        imuAckStatus = "—"
        statusMessage = "Disconnected"
        refreshDiagnostics()
    }

    func refreshDeviceMetadata() {
        guard isConnected else { return }
        spp.queryMetadata()
    }

    func recenterHeadPose() {
        poseProcessor.recenter()
        pose = HeadPoseDegrees()
        engine.setHeadPose(yaw: 0, pitch: 0, roll: 0)
        ClipStageLog.shared.info(.imu, "Recentered head pose")
    }

    func resetTuningDefaults() {
        algorithm = .hrtfHQ
        reverbEnabled = true
        reverbBlend = 18
        roomType = .medium
        smoothingAlpha = 0.35
        invertYaw = false
        invertPitch = false
        invertRoll = false
        autoPauseWhenRemoved = true
        ClipStageLog.shared.info(.ui, "Reset spatial & IMU tuning to defaults")
    }

    // MARK: - Spatial Engine Actions

    func toggleSpatial() {
        if spatialEnabled { stopSpatial() } else { startSpatial() }
    }

    func startSpatial() {
        guard !spatialEnabled else { return }
        var cfg = buildSpatialConfig()
        cfg.spatialize = true
        engine.config = cfg

        let outDev = engine.outputDevices().first { $0.name.localizedCaseInsensitiveContains("freeclip") }?.id
        let tap = ProcessTap()
        do {
            let aggID = try tap.start(muted: true, outputDeviceID: outDev)
            try engine.start(outputDeviceID: outDev, captureDeviceID: aggID)
            self.processTap = tap
            self.spatialEnabled = true
            self.bridge?.setActive(spatial: true, headTracking: headTrackingEnabled)
            self.statusMessage = "Spatial Audio active (AUSpatialMixer)"
            ClipStageLog.shared.info(.spatial, "SpatialEngine started (algo=\(algorithm.label), reverb=\(reverbEnabled ? Int(reverbBlend) : 0)%)")
            if !isConnected {
                connectFreeClip()
            }
            if isConnected && headTrackingEnabled {
                poseProcessor.recenter()
                spp.startIMUStreaming()
            }
        } catch {
            tap.stop()
            ClipStageLog.shared.error(.spatial, "SpatialEngine start failed: \(error)")
            statusMessage = "Spatial start failed: \(error)"
            refreshDiagnostics()
        }
    }

    func stopSpatial() {
        if isConnected {
            spp.stopIMUStreaming()
        }
        engine.stop()
        processTap?.stop()
        processTap = nil
        spatialEnabled = false
        bridge?.setActive(spatial: false, headTracking: headTrackingEnabled)
        imuRateHz = 0
        peakL = 0
        peakR = 0
        peakDB = -120
        ringFill = 0
        statusMessage = isConnected ? "Connected (Spatial Off)" : "Ready"
        refreshDiagnostics()
    }

    func setHeadTracking(_ enabled: Bool) {
        headTrackingEnabled = enabled
        bridge?.setActive(spatial: spatialEnabled, headTracking: enabled)
        guard isConnected, spatialEnabled else { return }
        if enabled {
            poseProcessor.recenter()
            spp.startIMUStreaming()
        } else {
            spp.stopIMUStreaming()
            engine.setHeadPose(yaw: 0, pitch: 0, roll: 0)
            pose = HeadPoseDegrees()
            imuRateHz = 0
        }
    }

    // MARK: - OTA Check

    func checkOTAVersions() {
        guard !otaChecking else { return }
        otaChecking = true
        otaError = nil
        let model = deviceInfo.deviceModel.isEmpty ? FreeClipOTAClient.defaultModel : deviceInfo.deviceModel
        ClipStageLog.shared.info(.ota, "Querying HOTA versions for \(model)")
        Task {
            do {
                let list = try await otaClient.checkVersions(model: model, latestOnly: false)
                self.otaVersions = list.reversed()
                ClipStageLog.shared.info(.ota, "Fetched \(list.count) HOTA releases for \(model)")
            } catch {
                self.otaError = error.localizedDescription
                ClipStageLog.shared.error(.ota, "HOTA query failed: \(error.localizedDescription)")
            }
            self.otaChecking = false
            self.refreshDiagnostics()
        }
    }

    // MARK: - Internal Helpers

    private func buildSpatialConfig() -> SpatialConfig {
        var cfg = SpatialConfig()
        cfg.spatialize = true
        cfg.sourceMode = .dualPointStereo
        cfg.outputType = .headphones
        cfg.hrtfMode = .auto
        cfg.algorithm = algorithm
        cfg.headTracking = false // driven manually via setHeadPose(19/20/21)
        cfg.reverbEnabled = reverbEnabled
        cfg.reverbBlend = reverbBlend
        cfg.reverbRoomType = roomType
        return cfg
    }

    private func applySpatialConfig() {
        guard spatialEnabled else { return }
        let cfg = buildSpatialConfig()
        try? engine.reconfigure(cfg)
    }

    private func startTelemetryTimer() {
        telemetryTimer?.invalidate()
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let m = self.spp.metrics
                self.transportMetrics = m
                self.staleChannelWarning = self.isConnected && m.rxSilenceTimeouts > 0 && m.rxBytes == 0
                self.recentLogs = ClipStageLog.shared.recentEntries(limit: 80)
                guard self.spatialEnabled else { return }
                let s = self.engine.pollState()
                self.peakL = s.peakL
                self.peakR = s.peakR
                let pk = max(s.peakL, s.peakR)
                self.peakDB = pk > 0 ? 20.0 * log10(Double(pk)) : -120.0
                self.ringFill = s.ringFill
                self.telemetryTickCount += 1
                if self.telemetryTickCount % 12 == 0 { // every 3 seconds
                    ClipStageLog.shared.info(
                        .spatial,
                        String(format: "Telemetry: cap=%llu play=%llu peak=%.1fdB imu=%llu(%.1fHz) ypr=(%+.1f,%+.1f,%+.1f)",
                               s.totalCaptured, s.totalPlayed, self.peakDB, m.imuSamples, self.imuRateHz,
                               self.pose.yaw, self.pose.pitch, self.pose.roll)
                    )
                    if s.totalCaptured == 0 {
                        ClipStageLog.shared.warn(.spatial, "captured==0: grant System Audio Recording permission to FreeClipSpatial in System Settings -> Privacy & Security")
                    }
                }
            }
        }
    }

    // MARK: - Delegate Callbacks

    fileprivate func recordIMUPoseUI(_ p: HeadPoseDegrees) {
        self.staleChannelWarning = false
        self.pose = p
        self.sampleWindowCount += 1
        let now = ProcessInfo.processInfo.systemUptime
        let dt = now - self.lastRateCheck
        if dt >= 0.5 {
            self.imuRateHz = Double(self.sampleWindowCount) / dt
            self.sampleWindowCount = 0
            self.lastRateCheck = now
        }
    }

    fileprivate func handleWearState(_ wear: FreeClipWearState) {
        staleChannelWarning = false
        let prevInEar = wearState.anyInEar
        wearState = wear
        guard autoPauseWhenRemoved, spatialEnabled, headTrackingEnabled else { return }
        if !wear.anyInEar && prevInEar {
            spp.stopIMUStreaming()
            statusMessage = "Paused IMU (earbuds removed)"
        } else if wear.anyInEar && !prevInEar {
            poseProcessor.recenter()
            spp.startIMUStreaming()
            statusMessage = "Spatial Audio active (AUSpatialMixer)"
        }
    }
}

/// Bridges Sendable FreeClipSessionDelegate callbacks to AppController.
/// Head-pose updates bypass MainActor and write directly to AUSpatialMixer for lowest latency.
private final class SPPDelegateBridge: FreeClipSessionDelegate, @unchecked Sendable {
    weak var controller: AppController?
    private let processor: HeadPoseProcessor
    private let engine: SpatialEngine
    private let lock = NSLock()
    private var spatialActive = false
    private var headTrackingActive = true

    init(controller: AppController, processor: HeadPoseProcessor, engine: SpatialEngine) {
        self.controller = controller
        self.processor = processor
        self.engine = engine
    }

    func setActive(spatial: Bool, headTracking: Bool) {
        lock.lock()
        spatialActive = spatial
        headTrackingActive = headTracking
        lock.unlock()
    }

    func freeClipDidUpdateDeviceInfo(_ info: FreeClipDeviceInfo) {
        Task { @MainActor [weak controller] in
            controller?.staleChannelWarning = false
            controller?.deviceInfo = info
        }
    }

    func freeClipDidUpdateBattery(_ battery: FreeClipBattery) {
        Task { @MainActor [weak controller] in
            controller?.staleChannelWarning = false
            controller?.battery = battery
        }
    }

    func freeClipDidUpdateWearState(_ wear: FreeClipWearState) {
        Task { @MainActor [weak controller] in
            controller?.handleWearState(wear)
        }
    }

    func freeClipDidReceiveIMUSample(_ sample: FreeClipIMUSample) {
        let p = processor.process(sample)
        lock.lock()
        let drive = spatialActive && headTrackingActive
        lock.unlock()
        if drive {
            engine.setHeadPose(yaw: p.yaw, pitch: p.pitch, roll: p.roll)
        }
        Task { @MainActor [weak controller] in
            controller?.recordIMUPoseUI(p)
        }
    }

    func freeClipDidUpdateIMUAck(_ ack: UInt8) {
        Task { @MainActor [weak controller] in
            controller?.staleChannelWarning = false
            switch ack {
            case 0: controller?.imuAckStatus = "Active"
            case 2: controller?.imuAckStatus = "Busy (retrying…)"
            default: controller?.imuAckStatus = "ACK \(ack)"
            }
        }
    }

    func freeClipDidDisconnect(_ reason: String) {
        Task { @MainActor [weak controller] in
            controller?.isConnected = false
            controller?.imuRateHz = 0
            controller?.statusMessage = reason
        }
    }
}
