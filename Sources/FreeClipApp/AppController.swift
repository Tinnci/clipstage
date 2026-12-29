import AppKit
import CoreAudio
import Foundation
import FreeClipOTA
import FreeClipSPP
import Observation
import SpatialEngine

@Observable
@MainActor
final class AppController {
    // MARK: - Connection & Device State
    var isConnected = false
    var portPath = ""
    var statusMessage = "Idle"
    var deviceInfo = FreeClipDeviceInfo()
    var battery = FreeClipBattery()
    var wearState = FreeClipWearState()

    // MARK: - Spatial & Head-Tracking State
    var spatialEnabled = false
    var headTrackingEnabled = true
    var autoPauseWhenRemoved = true
    var imuRateHz: Double = 0
    var imuAckStatus = "—"
    var pose = HeadPoseDegrees()
    var peakDB: Double = -120
    var ringFill: UInt64 = 0
    var transportMetrics = FreeClipTransportMetrics()
    var recentLogs: [ClipLogEntry] = []

    // Tuning parameters
    var algorithm: SpatAlgorithm = .hrtfHQ {
        didSet { applySpatialConfig() }
    }
    var reverbEnabled: Bool = true {
        didSet { applySpatialConfig() }
    }
    var reverbBlend: Float = 18 {
        didSet { applySpatialConfig() }
    }
    var roomType: ReverbRoomType = .medium {
        didSet { applySpatialConfig() }
    }
    var smoothingAlpha: Float = 0.35 {
        didSet { poseProcessor.smoothingAlpha = smoothingAlpha }
    }
    var invertYaw: Bool = false {
        didSet { poseProcessor.invertYaw = invertYaw }
    }
    var invertPitch: Bool = false {
        didSet { poseProcessor.invertPitch = invertPitch }
    }
    var invertRoll: Bool = false {
        didSet { poseProcessor.invertRoll = invertRoll }
    }

    // MARK: - OTA State
    var otaChecking = false
    var otaVersions: [FreeClipOTAComponent] = []
    var otaError: String?

    // MARK: - Internals
    private let spp = FreeClipSession()
    fileprivate let poseProcessor = HeadPoseProcessor()
    fileprivate let engine = SpatialEngine()
    private var processTap: ProcessTap?
    private let otaClient = FreeClipOTAClient()
    private var bridge: SPPDelegateBridge?
    private var telemetryTimer: Timer?
    private var sampleWindowCount = 0
    private var lastRateCheck = ProcessInfo.processInfo.systemUptime

    init() {
        let b = SPPDelegateBridge(controller: self, processor: poseProcessor, engine: engine)
        self.bridge = b
        self.spp.delegate = b
        self.poseProcessor.useAAM16Mapping = true
        self.poseProcessor.smoothingAlpha = smoothingAlpha
        self.engine.logger = { msg in
            ClipStageLog.shared.info(.spatial, msg)
        }
        ClipStageLog.shared.info(.ui, "ClipStage initialized (log sink: \(ClipStageLog.shared.logFilePath))")
        self.recentLogs = ClipStageLog.shared.recentEntries(limit: 80)
    }

    func copyLogsToClipboard() {
        let text = ClipStageLog.shared.exportText()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        ClipStageLog.shared.info(.ui, "Copied \(recentLogs.count) log lines to clipboard")
        refreshDiagnostics()
    }

    func clearLogs() {
        ClipStageLog.shared.clear()
        recentLogs = []
    }

    func refreshDiagnostics() {
        transportMetrics = spp.metrics
        recentLogs = ClipStageLog.shared.recentEntries(limit: 80)
    }

    // MARK: - SPP Actions

    func connectFreeClip() {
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
    }

    func disconnectFreeClip() {
        spp.disconnect()
        isConnected = false
        imuRateHz = 0
        imuAckStatus = "—"
        statusMessage = "Disconnected"
    }

    func refreshDeviceMetadata() {
        guard isConnected else { return }
        spp.queryMetadata()
    }

    func recenterHeadPose() {
        poseProcessor.recenter()
        pose = HeadPoseDegrees()
        engine.setHeadPose(yaw: 0, pitch: 0, roll: 0)
    }

    // MARK: - Spatial Engine Actions

    func toggleSpatial() {
        if spatialEnabled {
            stopSpatial()
        } else {
            startSpatial()
        }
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
            startTelemetryTimer()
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
        telemetryTimer?.invalidate()
        telemetryTimer = nil
        if isConnected {
            spp.stopIMUStreaming()
        }
        engine.stop()
        processTap?.stop()
        processTap = nil
        spatialEnabled = false
        bridge?.setActive(spatial: false, headTracking: headTrackingEnabled)
        imuRateHz = 0
        peakDB = -120
        statusMessage = isConnected ? "Connected (Spatial Off)" : "Idle"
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
        Task {
            do {
                let list = try await otaClient.checkVersions(model: model, latestOnly: false)
                self.otaVersions = list.reversed()
            } catch {
                self.otaError = error.localizedDescription
            }
            self.otaChecking = false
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
                self.transportMetrics = self.spp.metrics
                self.recentLogs = ClipStageLog.shared.recentEntries(limit: 80)
                guard self.spatialEnabled else { return }
                let s = self.engine.pollState()
                let pk = max(s.peakL, s.peakR)
                self.peakDB = pk > 0 ? 20.0 * log10(Double(pk)) : -120.0
                self.ringFill = s.ringFill
            }
        }
    }

    // MARK: - Delegate Callbacks

    fileprivate func recordIMUPoseUI(_ p: HeadPoseDegrees) {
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
            controller?.deviceInfo = info
        }
    }

    func freeClipDidUpdateBattery(_ battery: FreeClipBattery) {
        Task { @MainActor [weak controller] in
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
            switch ack {
            case 0: controller?.imuAckStatus = "Active (ACK 0)"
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
