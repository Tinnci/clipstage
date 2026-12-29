import Foundation
import simd

/// Models for FreeClip 1 device info, battery, wear state, and IMU head pose.
public struct FreeClipDeviceInfo: Sendable, Equatable {
    public var modelID: String = ""
    public var hardwareVersion: String = ""
    public var firmwareVersion: String = ""
    public var serialNumber: String = ""
    public var otaPackageName: String = ""
    public var deviceModel: String = ""

    public init() {}

    public static func parse(tlvs: [UInt8: Data]) -> FreeClipDeviceInfo {
        var info = FreeClipDeviceInfo()
        if let d = tlvs[2], d.count == 2 {
            info.modelID = String(format: "%02X%02X", d[0], d[1])
        }
        if let d = tlvs[3] { info.hardwareVersion = String(decoding: d, as: UTF8.self) }
        if let d = tlvs[7] { info.firmwareVersion = String(decoding: d, as: UTF8.self) }
        if let d = tlvs[9] { info.serialNumber = String(decoding: d, as: UTF8.self) }
        if let d = tlvs[10] { info.otaPackageName = String(decoding: d, as: UTF8.self) }
        if let d = tlvs[15] { info.deviceModel = String(decoding: d, as: UTF8.self) }
        return info
    }
}

public struct FreeClipBattery: Sendable, Equatable {
    public var global: Int = -1
    public var left: Int = -1
    public var right: Int = -1
    public var chargingCase: Int = -1

    public init(global: Int = -1, left: Int = -1, right: Int = -1, chargingCase: Int = -1) {
        self.global = global
        self.left = left
        self.right = right
        self.chargingCase = chargingCase
    }

    public static func parse(tlvs: [UInt8: Data]) -> FreeClipBattery {
        var b = FreeClipBattery()
        if let d = tlvs[1], !d.isEmpty { b.global = Int(d[0]) }
        if let d = tlvs[2], d.count >= 3 {
            b.left = Int(d[0])
            b.right = Int(d[1])
            b.chargingCase = Int(d[2])
        }
        return b
    }
}

public struct FreeClipWearState: Sendable, Equatable {
    public var leftInEar: Bool = false
    public var rightInEar: Bool = false

    public var anyInEar: Bool { leftInEar || rightInEar }

    public init(leftInEar: Bool = false, rightInEar: Bool = false) {
        self.leftInEar = leftInEar
        self.rightInEar = rightInEar
    }

    public static func parse(tlvs: [UInt8: Data]) -> FreeClipWearState {
        let l = (tlvs[1]?.first ?? 0) == 1
        let r = (tlvs[2]?.first ?? 0) == 1
        return FreeClipWearState(leftInEar: l, rightInEar: r)
    }
}

public struct FreeClipIMUSample: Sendable, Equatable {
    public let sequence: Int32
    public let rawF0: Float
    public let rawF1: Float
    public let rawF2: Float
    public let rawF3: Float
    public let timestamp: TimeInterval

    public init(sequence: Int32, rawF0: Float, rawF1: Float, rawF2: Float, rawF3: Float, timestamp: TimeInterval) {
        self.sequence = sequence
        self.rawF0 = rawF0
        self.rawF1 = rawF1
        self.rawF2 = rawF2
        self.rawF3 = rawF3
        self.timestamp = timestamp
    }

    /// Raw quaternion (w=f0, x=f1, y=f2, z=f3) in simd_quatf (ix, iy, iz, r).
    public var rawQuaternion: simd_quatf {
        let q = simd_quatf(ix: rawF1, iy: rawF2, iz: rawF3, r: rawF0)
        return simd_normalize(q)
    }

    /// Huawei AAM16-aligned quaternion: {w, x, y, z} = {f0, f2, -f3, -f1}.
    public var aam16Quaternion: simd_quatf {
        let q = simd_quatf(ix: rawF2, iy: -rawF3, iz: -rawF1, r: rawF0)
        return simd_normalize(q)
    }

    public static func parse(tlvs: [UInt8: Data], timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> FreeClipIMUSample? {
        guard let seqData = tlvs[1], seqData.count >= 4,
              let qData = tlvs[2], qData.count >= 16 else {
            return nil
        }
        let seq: Int32 = seqData.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }.littleEndian
        let f0 = Float(bitPattern: qData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }.littleEndian)
        let f1 = Float(bitPattern: qData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }.littleEndian)
        let f2 = Float(bitPattern: qData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self) }.littleEndian)
        let f3 = Float(bitPattern: qData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self) }.littleEndian)
        guard f0.isFinite, f1.isFinite, f2.isFinite, f3.isFinite else { return nil }
        return FreeClipIMUSample(sequence: seq, rawF0: f0, rawF1: f1, rawF2: f2, rawF3: f3, timestamp: timestamp)
    }
}

public struct HeadPoseDegrees: Sendable, Equatable {
    public var yaw: Float
    public var pitch: Float
    public var roll: Float

    public init(yaw: Float = 0, pitch: Float = 0, roll: Float = 0) {
        self.yaw = yaw
        self.pitch = pitch
        self.roll = roll
    }
}

/// Converts FreeClip 32 Hz quaternions into smooth, recentered AUSpatialMixer
/// Euler angles (yaw, pitch, roll in degrees) using SLERP smoothing.
public final class HeadPoseProcessor: @unchecked Sendable {
    private let lock = NSLock()
    private var referenceInv: simd_quatf?
    private var smoothed: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    private var hasSmoothed = false

    public var useAAM16Mapping: Bool = true
    public var smoothingAlpha: Float = 0.35 // 1.0 = no smoothing, 0.25..0.45 = silky @ 32 Hz
    public var invertYaw: Bool = false
    public var invertPitch: Bool = false
    public var invertRoll: Bool = false

    public init() {}

    public func recenter() {
        lock.lock()
        referenceInv = nil
        hasSmoothed = false
        lock.unlock()
    }

    public func process(_ sample: FreeClipIMUSample) -> HeadPoseDegrees {
        let q = useAAM16Mapping ? sample.aam16Quaternion : sample.rawQuaternion
        lock.lock()
        defer { lock.unlock() }

        let imagNorm = simd_length(q.imag)
        if referenceInv == nil && imagNorm > 1e-4 {
            referenceInv = q.conjugate
        }
        let rel = referenceInv.map { simd_normalize($0 * q) } ?? q
        if !hasSmoothed {
            smoothed = rel
            hasSmoothed = true
        } else {
            let alpha = min(max(smoothingAlpha, 0.05), 1.0)
            // Shortest-path SLERP
            let target = simd_dot(smoothed.vector, rel.vector) < 0 ? simd_quatf(vector: -rel.vector) : rel
            smoothed = simd_normalize(simd_slerp(smoothed, target, alpha))
        }

        var pose = Self.quaternionToEulerDegrees(smoothed)
        if invertYaw { pose.yaw = -pose.yaw }
        if invertPitch { pose.pitch = -pose.pitch }
        if invertRoll { pose.roll = -pose.roll }
        return pose
    }

    public static func quaternionToEulerDegrees(_ q: simd_quatf) -> HeadPoseDegrees {
        let w = q.real
        let x = q.imag.x
        let y = q.imag.y
        let z = q.imag.z

        let sinrCosp = 2.0 * (w * x + y * z)
        let cosrCosp = 1.0 - 2.0 * (x * x + y * y)
        let roll = atan2(sinrCosp, cosrCosp)

        let sinp = 2.0 * (w * y - z * x)
        let pitch: Float = abs(sinp) >= 1.0 ? copysign(.pi / 2.0, sinp) : asin(sinp)

        let sinyCosp = 2.0 * (w * z + x * y)
        let cosyCosp = 1.0 - 2.0 * (y * y + z * z)
        let yaw = atan2(sinyCosp, cosyCosp)

        let rad2deg: Float = 180.0 / .pi
        return HeadPoseDegrees(yaw: yaw * rad2deg, pitch: pitch * rad2deg, roll: roll * rad2deg)
    }
}
