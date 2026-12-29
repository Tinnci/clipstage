import Foundation

/// Clean-room implementation of Huawei FreeClip 1 (BTFT0017) SPP framing:
///   0x5A | length (u16 BE = body.count + 1) | 0x00 | cmd (2B) | TLVs... | CRC16-XMODEM (u16 BE)
public enum HuaweiSPP {
    public static let sof: UInt8 = 0x5A

    public struct Command: Sendable, Equatable, Hashable {
        public let service: UInt8
        public let command: UInt8
        public init(_ service: UInt8, _ command: UInt8) {
            self.service = service
            self.command = command
        }
    }

    public static let cmdDeviceInfo = Command(0x01, 0x07)
    public static let cmdBatteryRead = Command(0x01, 0x08)
    public static let cmdWearChange = Command(0x2B, 0x25)
    public static let cmdWearState = Command(0x2B, 0xAC)
    public static let cmdImuControl = Command(0x2B, 0x58)
    public static let cmdImuData = Command(0x2B, 0x59)
    public static let cmdSpatialStatus = Command(0x2B, 0xA7)
    public static let cmdAbilityQuery = Command(0x2B, 0xB4)

    public struct Frame: Sendable, Equatable {
        public let serviceID: UInt8
        public let commandID: UInt8
        public let tlvs: [UInt8: Data]
        public let raw: Data

        public var cmd: Command { Command(serviceID, commandID) }
    }

    public static func crc16Xmodem(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0
        for b in bytes {
            crc ^= UInt16(b) << 8
            for _ in 0..<8 {
                if (crc & 0x8000) != 0 {
                    crc = (crc << 1) ^ 0x1021
                } else {
                    crc <<= 1
                }
            }
        }
        return crc
    }

    public static func crc16Xmodem(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0
        for b in data {
            crc ^= UInt16(b) << 8
            for _ in 0..<8 {
                if (crc & 0x8000) != 0 {
                    crc = (crc << 1) ^ 0x1021
                } else {
                    crc <<= 1
                }
            }
        }
        return crc
    }

    public static func buildPacket(cmd: Command, params: [(UInt8, [UInt8])]) -> Data {
        var body: [UInt8] = [cmd.service, cmd.command]
        for (tag, val) in params {
            body.append(tag)
            body.append(UInt8(val.count & 0xFF))
            body.append(contentsOf: val)
        }
        let len = UInt16(body.count + 1)
        var frame: [UInt8] = [sof, UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF), 0x00]
        frame.append(contentsOf: body)
        let crc = crc16Xmodem(frame)
        frame.append(UInt8((crc >> 8) & 0xFF))
        frame.append(UInt8(crc & 0xFF))
        return Data(frame)
    }

    public static func verifyCRC(_ frame: Data) -> Bool {
        guard frame.count >= 8, frame[frame.startIndex] == sof else { return false }
        let bodyEnd = frame.index(frame.endIndex, offsetBy: -2)
        let expected = crc16Xmodem(frame[frame.startIndex..<bodyEnd])
        let hi = UInt16(frame[bodyEnd])
        let lo = UInt16(frame[frame.index(after: bodyEnd)])
        return expected == ((hi << 8) | lo)
    }

    public static func parseTLVs(_ payload: Data) -> [UInt8: Data] {
        var out: [UInt8: Data] = [:]
        var idx = payload.startIndex
        while payload.distance(from: idx, to: payload.endIndex) >= 2 {
            let tag = payload[idx]
            let len = Int(payload[payload.index(after: idx)])
            let valStart = payload.index(idx, offsetBy: 2)
            guard let valEnd = payload.index(valStart, offsetBy: len, limitedBy: payload.endIndex) else {
                break
            }
            out[tag] = Data(payload[valStart..<valEnd])
            idx = valEnd
        }
        return out
    }

    /// Extract all valid CRC-verified frames from a mutable stream buffer.
    public static func extractFrames(from buffer: inout Data) -> [Frame] {
        var ignoredFailures: UInt64 = 0
        return extractFrames(from: &buffer, crcFailures: &ignoredFailures)
    }

    /// Extract all valid CRC-verified frames and count CRC mismatches.
    public static func extractFrames(from buffer: inout Data, crcFailures: inout UInt64) -> [Frame] {
        var result: [Frame] = []
        while true {
            guard let sofIdx = buffer.firstIndex(of: sof) else {
                buffer.removeAll(keepingCapacity: true)
                break
            }
            if sofIdx > buffer.startIndex {
                buffer.removeSubrange(buffer.startIndex..<sofIdx)
            }
            guard buffer.count >= 8 else { break }
            let len = (Int(buffer[buffer.startIndex + 1]) << 8) | Int(buffer[buffer.startIndex + 2])
            let total = 3 + len + 2
            if total < 8 || buffer[buffer.startIndex + 3] != 0x00 {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= total else { break }
            let candidate = Data(buffer.prefix(total))
            if verifyCRC(candidate) {
                let svc = candidate[4]
                let cmd = candidate[5]
                let payload = candidate.subdata(in: 6..<(total - 2))
                result.append(Frame(serviceID: svc, commandID: cmd, tlvs: parseTLVs(payload), raw: candidate))
                buffer.removeFirst(total)
            } else {
                crcFailures += 1
                buffer.removeFirst()
            }
        }
        return result
    }

    // MARK: - Standard FreeClip 1 Command Builders

    public static func readDeviceInfoPacket() -> Data {
        buildPacket(cmd: cmdDeviceInfo, params: (1...31).map { (UInt8($0), []) })
    }

    public static func readBatteryPacket() -> Data {
        buildPacket(cmd: cmdBatteryRead, params: [(1, [])])
    }

    public static func independentSpatialOffPacket() -> Data {
        buildPacket(cmd: cmdAbilityQuery, params: [(1, [0x18]), (2, [0x00])])
    }

    /// state: 0 = off, 1 = follow (head tracking), 2 = fixed
    public static func spatialStatusPacket(state: UInt8) -> Data {
        buildPacket(cmd: cmdSpatialStatus, params: [(1, [state])])
    }

    public static func imuControlPacket(enabled: Bool) -> Data {
        buildPacket(cmd: cmdImuControl, params: [(1, [enabled ? 0x01 : 0x00])])
    }
}
