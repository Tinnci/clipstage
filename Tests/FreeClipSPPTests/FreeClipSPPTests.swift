import Foundation
import FreeClipSPP
import Testing

@Suite("FreeClipSPP Protocol & Pose Math")
struct FreeClipSPPTests {
    @Test("CRC16-XMODEM matches known Huawei SPP battery packet")
    func crc16MatchesKnownPacket() {
        let pkt = HuaweiSPP.readBatteryPacket()
        let expected = Data([0x5A, 0x00, 0x05, 0x00, 0x01, 0x08, 0x01, 0x00, 0xF5, 0x3D])
        #expect(pkt == expected)
        #expect(HuaweiSPP.verifyCRC(pkt))
    }

    @Test("Spatial A7 and IMU 2B 58 packets match verified wire bytes")
    func spatialAndImuPackets() {
        let a7 = HuaweiSPP.spatialStatusPacket(state: 1)
        #expect(a7 == Data([0x5A, 0x00, 0x06, 0x00, 0x2B, 0xA7, 0x01, 0x01, 0x01, 0x09, 0xAA]))

        let on = HuaweiSPP.imuControlPacket(enabled: true)
        #expect(on == Data([0x5A, 0x00, 0x06, 0x00, 0x2B, 0x58, 0x01, 0x01, 0x01, 0x42, 0x09]))

        let off = HuaweiSPP.imuControlPacket(enabled: false)
        #expect(off == Data([0x5A, 0x00, 0x06, 0x00, 0x2B, 0x58, 0x01, 0x01, 0x00, 0x52, 0x28]))
    }

    @Test("Stream reassembly extracts multiple frames and ignores leading garbage")
    func streamReassembly() {
        let f1 = HuaweiSPP.readBatteryPacket()
        let f2 = HuaweiSPP.imuControlPacket(enabled: true)
        var buf = Data([0xDE, 0xAD, 0xBE, 0xEF])
        buf.append(f1)
        buf.append(f2)
        buf.append(Data([0x5A, 0x00, 0x10])) // partial trailing frame

        let frames = HuaweiSPP.extractFrames(from: &buf)
        #expect(frames.count == 2)
        #expect(frames[0].cmd == HuaweiSPP.cmdBatteryRead)
        #expect(frames[1].cmd == HuaweiSPP.cmdImuControl)
        #expect(buf.count == 3) // trailing partial preserved
    }

    @Test("Battery & wear state TLV parsing matches real FreeClip capture")
    func parseBatteryAndWear() {
        let batFrame = Data([
            0x5A, 0x00, 0x18, 0x00, 0x01, 0x08,
            0x01, 0x01, 0x64,
            0x02, 0x03, 0x64, 0x64, 0x51,
            0x03, 0x03, 0x00, 0x00, 0x00,
            0x04, 0x02, 0x14, 0x0A,
            0x05, 0x02, 0x01, 0x01,
            0xD5, 0x85,
        ])
        var buf = batFrame
        let frames = HuaweiSPP.extractFrames(from: &buf)
        #expect(frames.count == 1)
        let bat = FreeClipBattery.parse(tlvs: frames[0].tlvs)
        #expect(bat == FreeClipBattery(global: 100, left: 100, right: 100, chargingCase: 81))

        let wear = FreeClipWearState.parse(tlvs: [1: Data([1]), 2: Data([0])])
        #expect(wear.leftInEar == true)
        #expect(wear.rightInEar == false)
        #expect(wear.anyInEar == true)
    }

    @Test("HeadPoseProcessor recenters and smooths 2B 59 quaternions")
    func headPoseRecenterAndSmooth() {
        let proc = HeadPoseProcessor()
        proc.useAAM16Mapping = false
        proc.smoothingAlpha = 1.0

        // 45° yaw around Z: q = (cos 22.5°, 0, 0, sin 22.5°)
        let half: Float = .pi / 8.0
        let s1 = FreeClipIMUSample(sequence: 1, rawF0: cos(half), rawF1: 0, rawF2: 0, rawF3: sin(half), timestamp: 0.0)
        let p1 = proc.process(s1)
        #expect(abs(p1.yaw) < 0.1) // recentered to 0°

        // 90° yaw around Z -> relative should be +45°
        let half2: Float = .pi / 4.0
        let s2 = FreeClipIMUSample(sequence: 2, rawF0: cos(half2), rawF1: 0, rawF2: 0, rawF3: sin(half2), timestamp: 0.03)
        let p2 = proc.process(s2)
        #expect(abs(p2.yaw - 45.0) < 0.5)
    }

    @Test("ClipStageLog records structured entries in ring buffer without polluting production log")
    func structuredLoggingRingBuffer() {
        let prevFileLogging = ClipStageLog.shared.fileLoggingEnabled
        let prevSource = ClipStageLog.shared.source
        ClipStageLog.shared.fileLoggingEnabled = false
        ClipStageLog.shared.source = "test"
        defer {
            ClipStageLog.shared.fileLoggingEnabled = prevFileLogging
            ClipStageLog.shared.source = prevSource
        }

        ClipStageLog.shared.clear()
        ClipStageLog.shared.info(.spp, "test-spp-connected")
        ClipStageLog.shared.warn(.imu, "test-imu-busy")
        let entries = ClipStageLog.shared.recentEntries(limit: 10)
        #expect(entries.count == 2)
        #expect(entries[0].category == .spp)
        #expect(entries[0].level == .info)
        #expect(entries[1].category == .imu)
        #expect(entries[1].level == .warning)
        #expect(entries[1].formattedLine.contains("[WARN] [imu] test-imu-busy"))
    }

    @Test("CRC failure counter increments on corrupted frame")
    func crcFailureCounter() {
        var bad = HuaweiSPP.readBatteryPacket()
        bad[bad.count - 1] ^= 0xFF
        var crcErrors: UInt64 = 0
        let frames = HuaweiSPP.extractFrames(from: &bad, crcFailures: &crcErrors)
        #expect(frames.isEmpty)
        #expect(crcErrors == 1)
    }
}
