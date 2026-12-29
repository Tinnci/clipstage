import Darwin
import Foundation

public enum FreeClipTransportError: Error, LocalizedError {
    case portNotFound
    case openFailed(String, Int32)

    public var errorDescription: String? {
        switch self {
        case .portNotFound:
            return "No HUAWEI FreeClip / FreeBuds /dev/cu.* serial port found."
        case .openFailed(let path, let err):
            return "Failed to open \(path): \(String(cString: strerror(err))) (\(err))"
        }
    }
}

public protocol FreeClipSessionDelegate: AnyObject, Sendable {
    func freeClipDidUpdateDeviceInfo(_ info: FreeClipDeviceInfo)
    func freeClipDidUpdateBattery(_ battery: FreeClipBattery)
    func freeClipDidUpdateWearState(_ wear: FreeClipWearState)
    func freeClipDidReceiveIMUSample(_ sample: FreeClipIMUSample)
    func freeClipDidUpdateIMUAck(_ ack: UInt8)
    func freeClipDidDisconnect(_ reason: String)
}

/// Non-blocking POSIX serial SPP session for HUAWEI FreeClip 1 over /dev/cu.HUAWEIFreeClip.
/// Uses DispatchSourceRead on a dedicated high-priority serial queue with automatic
/// 2B 58 busy-retry (ACK == 2) when IMU streaming is requested.
public final class FreeClipSession: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.freeclip.spp", qos: .userInteractive)
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var retryTimer: DispatchSourceTimer?
    private var rxBuffer = Data()
    private var imuWanted = false
    private var imuConfirmed = false
    private var retryCount = 0
    private var metricsLock = NSLock()
    private var _metrics = FreeClipTransportMetrics()
    private var lastImuSeq: Int32?
    private var lastImuTimestamp: TimeInterval?

    public weak var delegate: FreeClipSessionDelegate?
    public private(set) var portPath: String = ""
    public var maxImuRetries: Int = 20

    public var metrics: FreeClipTransportMetrics {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        return _metrics
    }

    public init() {}

    deinit {
        disconnect()
    }

    public static func discoverPorts(nameFilter: String? = nil) -> [String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: "/dev") else {
            return []
        }
        let cuPorts = entries
            .filter { $0.hasPrefix("cu.") && !$0.contains("debug-console") && !$0.contains("Bluetooth-Incoming-Port") }
            .sorted()
            .map { "/dev/\($0)" }

        if let filter = nameFilter?.lowercased().replacingOccurrences(of: " ", with: ""), !filter.isEmpty {
            return cuPorts.filter { $0.lowercased().replacingOccurrences(of: " ", with: "").contains(filter) }
        }
        let preferred = cuPorts.filter { p in
            let low = p.lowercased()
            return low.contains("freeclip") || low.contains("huawei") || low.contains("freebuds")
        }
        return preferred.isEmpty ? cuPorts : preferred
    }

    public func connect(port: String? = nil, nameFilter: String? = "FreeClip") throws {
        let resolved: String
        if let port, !port.isEmpty {
            resolved = port
        } else if let found = Self.discoverPorts(nameFilter: nameFilter).first {
            resolved = found
        } else {
            throw FreeClipTransportError.portNotFound
        }

        let descriptor = open(resolved, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard descriptor >= 0 else {
            throw FreeClipTransportError.openFailed(resolved, errno)
        }

        var tio = termios()
        if tcgetattr(descriptor, &tio) == 0 {
            tio.c_iflag = 0
            tio.c_oflag = 0
            tio.c_cflag = tcflag_t(CS8 | CREAD | CLOCAL)
            tio.c_lflag = 0
            tcsetattr(descriptor, TCSANOW, &tio)
        }

        queue.sync {
            self.cleanupLocked()
            self.fd = descriptor
            self.portPath = resolved
            self.rxBuffer.removeAll(keepingCapacity: true)
            self.imuWanted = false
            self.imuConfirmed = false
            self.retryCount = 0
            self.lastImuSeq = nil
            self.lastImuTimestamp = nil
            self.metricsLock.lock()
            self._metrics = FreeClipTransportMetrics()
            self.metricsLock.unlock()

            let src = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            src.setEventHandler { [weak self] in
                self?.handleReadableLocked()
            }
            src.setCancelHandler { [descriptor] in
                close(descriptor)
            }
            self.readSource = src
            src.resume()
        }

        ClipStageLog.shared.info(.spp, "Connected serial port \(resolved)")
        // Initial metadata queries
        send(HuaweiSPP.readBatteryPacket())
        send(HuaweiSPP.readDeviceInfoPacket())
    }

    public func disconnect() {
        queue.sync {
            if self.imuWanted || self.imuConfirmed {
                self.writeLocked(HuaweiSPP.imuControlPacket(enabled: false))
                self.writeLocked(HuaweiSPP.spatialStatusPacket(state: 0))
            }
            self.cleanupLocked()
        }
    }

    public func queryMetadata() {
        send(HuaweiSPP.readBatteryPacket())
        send(HuaweiSPP.readDeviceInfoPacket())
    }

    public func startIMUStreaming(sendIndependentSpatialOff: Bool = true) {
        queue.async { [weak self] in
            guard let self, self.fd >= 0 else { return }
            self.imuWanted = true
            self.imuConfirmed = false
            self.retryCount = 0
            self.lastImuSeq = nil
            self.lastImuTimestamp = nil
            ClipStageLog.shared.info(.imu, "Starting 2B 58 IMU stream (sendB4Off=\(sendIndependentSpatialOff))")

            if sendIndependentSpatialOff {
                self.writeLocked(HuaweiSPP.independentSpatialOffPacket())
            }
            self.writeLocked(HuaweiSPP.spatialStatusPacket(state: 1))
            self.writeLocked(HuaweiSPP.imuControlPacket(enabled: true))
            self.armRetryTimerLocked()
        }
    }

    public func stopIMUStreaming() {
        queue.async { [weak self] in
            guard let self else { return }
            self.imuWanted = false
            self.imuConfirmed = false
            self.retryTimer?.cancel()
            self.retryTimer = nil
            if self.fd >= 0 {
                ClipStageLog.shared.info(.imu, "Stopping 2B 58 IMU stream")
                self.writeLocked(HuaweiSPP.imuControlPacket(enabled: false))
                self.writeLocked(HuaweiSPP.spatialStatusPacket(state: 0))
            }
        }
    }

    public func send(_ packet: Data) {
        queue.async { [weak self] in
            self?.writeLocked(packet)
        }
    }

    // MARK: - Private (queue-isolated)

    private func cleanupLocked() {
        retryTimer?.cancel()
        retryTimer = nil
        if let src = readSource {
            src.cancel()
            readSource = nil
        } else if fd >= 0 {
            close(fd)
        }
        fd = -1
        imuWanted = false
        imuConfirmed = false
    }

    private func writeLocked(_ packet: Data) {
        guard fd >= 0 else { return }
        let written = packet.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return write(fd, base, packet.count)
        }
        if written > 0 {
            metricsLock.lock()
            _metrics.txBytes += UInt64(written)
            metricsLock.unlock()
        }
    }

    private func armRetryTimerLocked() {
        retryTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(600), repeating: .milliseconds(600))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.imuWanted, !self.imuConfirmed, self.fd >= 0 else {
                self.retryTimer?.cancel()
                self.retryTimer = nil
                return
            }
            self.retryCount += 1
            self.metricsLock.lock()
            self._metrics.imuRetries = self.retryCount
            self.metricsLock.unlock()
            if self.retryCount > self.maxImuRetries {
                ClipStageLog.shared.warn(.imu, "2B 58 retry limit reached (\(self.maxImuRetries)); ensure active A2DP audio stream")
                self.retryTimer?.cancel()
                self.retryTimer = nil
                return
            }
            ClipStageLog.shared.debug(.imu, "Retrying 2B 58 ON (attempt \(self.retryCount)/\(self.maxImuRetries))")
            self.writeLocked(HuaweiSPP.spatialStatusPacket(state: 1))
            self.writeLocked(HuaweiSPP.imuControlPacket(enabled: true))
        }
        retryTimer = timer
        timer.resume()
    }

    private func handleReadableLocked() {
        guard fd >= 0 else { return }
        var tmp = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &tmp, tmp.count)
        if n > 0 {
            metricsLock.lock()
            _metrics.rxBytes += UInt64(n)
            metricsLock.unlock()
            rxBuffer.append(contentsOf: tmp.prefix(n))
            for frame in HuaweiSPP.extractFrames(from: &rxBuffer) {
                metricsLock.lock()
                _metrics.framesValid += 1
                metricsLock.unlock()
                dispatchFrameLocked(frame)
            }
        } else if n == 0 {
            ClipStageLog.shared.warn(.spp, "Serial port EOF on \(portPath)")
            cleanupLocked()
            delegate?.freeClipDidDisconnect("EOF on serial port")
        } else if errno != EAGAIN && errno != EWOULDBLOCK {
            let msg = String(cString: strerror(errno))
            ClipStageLog.shared.error(.spp, "Serial read error on \(portPath): \(msg)")
            cleanupLocked()
            delegate?.freeClipDidDisconnect("Read error: \(msg)")
        }
    }

    private func dispatchFrameLocked(_ frame: HuaweiSPP.Frame) {
        switch frame.cmd {
        case HuaweiSPP.cmdDeviceInfo:
            let info = FreeClipDeviceInfo.parse(tlvs: frame.tlvs)
            ClipStageLog.shared.info(.spp, "DeviceInfo model=\(info.deviceModel) fw=\(info.firmwareVersion)")
            delegate?.freeClipDidUpdateDeviceInfo(info)
        case HuaweiSPP.cmdBatteryRead:
            let bat = FreeClipBattery.parse(tlvs: frame.tlvs)
            ClipStageLog.shared.info(.spp, "Battery L=\(bat.left)% R=\(bat.right)% Case=\(bat.chargingCase)%")
            delegate?.freeClipDidUpdateBattery(bat)
        case HuaweiSPP.cmdWearState, HuaweiSPP.cmdWearChange:
            let wear = FreeClipWearState.parse(tlvs: frame.tlvs)
            ClipStageLog.shared.info(.spp, "WearState L=\(wear.leftInEar ? "in" : "out") R=\(wear.rightInEar ? "in" : "out")")
            delegate?.freeClipDidUpdateWearState(wear)
        case HuaweiSPP.cmdImuControl:
            if let ack = frame.tlvs[2]?.first {
                metricsLock.lock()
                _metrics.lastAckCode = ack
                metricsLock.unlock()
                if ack == 0 {
                    imuConfirmed = true
                    retryTimer?.cancel()
                    retryTimer = nil
                    ClipStageLog.shared.info(.imu, "2B 58 ACK confirmed (0)")
                } else {
                    ClipStageLog.shared.warn(.imu, "2B 58 ACK=\(ack) (\(ack == 2 ? "busy" : "other"))")
                }
                delegate?.freeClipDidUpdateIMUAck(ack)
            }
        case HuaweiSPP.cmdImuData:
            if !imuConfirmed {
                imuConfirmed = true
                retryTimer?.cancel()
                retryTimer = nil
                ClipStageLog.shared.info(.imu, "First 2B 59 IMU frame received")
            }
            if let sample = FreeClipIMUSample.parse(tlvs: frame.tlvs) {
                var gap: UInt64 = 0
                if let prev = lastImuSeq, sample.sequence > prev + 1 {
                    gap = UInt64(sample.sequence - prev - 1)
                }
                let dtMs = lastImuTimestamp.map { (sample.timestamp - $0) * 1000.0 }
                lastImuSeq = sample.sequence
                lastImuTimestamp = sample.timestamp

                metricsLock.lock()
                _metrics.imuSamples += 1
                _metrics.imuSeqGaps += gap
                if let dtMs, dtMs > 0, dtMs < 500 {
                    _metrics.avgSampleIntervalMs = _metrics.avgSampleIntervalMs == 0
                        ? dtMs
                        : (_metrics.avgSampleIntervalMs * 0.9 + dtMs * 0.1)
                }
                metricsLock.unlock()
                delegate?.freeClipDidReceiveIMUSample(sample)
            }
        default:
            break
        }
    }
}
