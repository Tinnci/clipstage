import CoreAudio
import Foundation
import FreeClipOTA
import FreeClipSPP
import SpatialEngine

setvbuf(stdout, nil, _IONBF, 0)

func printUsage() {
    print("""
    freeclip-cli — HUAWEI FreeClip 1 (BTFT0017) SPP, Spatial Audio & HOTA CLI

    Usage:
      freeclip-cli info [--port /dev/cu.HUAWEIFreeClip]
      freeclip-cli imu [--seconds 10] [--record FILE] [--port PATH]
      freeclip-cli spatial [--algo hrtfhq|hrtf|auto] [--reverb 18] [--seconds 0] [--port PATH]
      freeclip-cli ota [--model BTFT0017] [--all] [--version SUBSTR] [--download DIR]
      freeclip-cli reset-spp [--hard]
    """)
}

final class CLIDelegate: FreeClipSessionDelegate, @unchecked Sendable {
    let processor = HeadPoseProcessor()
    weak var engine: SpatialEngine?
    var recordHandle: FileHandle?
    var startTime = ProcessInfo.processInfo.systemUptime
    var sampleCount = 0

    func freeClipDidUpdateDeviceInfo(_ info: FreeClipDeviceInfo) {
        print("Device Info : model=\(info.deviceModel) submodel=\(info.otaPackageName) hw=\(info.hardwareVersion)")
        print("Firmware    : \(info.firmwareVersion)")
        print("Serial      : \(info.serialNumber)")
    }

    func freeClipDidUpdateBattery(_ battery: FreeClipBattery) {
        print("Battery     : global=\(battery.global)% L=\(battery.left)% R=\(battery.right)% case=\(battery.chargingCase)%")
    }

    func freeClipDidUpdateWearState(_ wear: FreeClipWearState) {
        print("Wear State  : L=\(wear.leftInEar ? "in" : "out") R=\(wear.rightInEar ? "in" : "out")")
    }

    func freeClipDidUpdateIMUAck(_ ack: UInt8) {
        print("2B 58 ACK   : \(ack) (\(ack == 0 ? "confirmed" : (ack == 2 ? "busy/retrying" : "code")))")
    }

    func freeClipDidReceiveIMUSample(_ sample: FreeClipIMUSample) {
        let pose = processor.process(sample)
        engine?.setHeadPose(yaw: pose.yaw, pitch: pose.pitch, roll: pose.roll)
        sampleCount += 1
        let t = sample.timestamp - startTime
        if let fh = recordHandle {
            let q = sample.aam16Quaternion
            let line = String(format: "%.6f %.6f %.6f %.6f %.6f\n", t, q.real, q.imag.x, q.imag.y, q.imag.z)
            if let d = line.data(using: .utf8) { try? fh.write(contentsOf: d) }
        }
        if sampleCount <= 5 || sampleCount % 25 == 0 {
            print(String(format: "IMU #%4d t=%5.2fs seq=%6d ypr=(%+6.1f, %+6.1f, %+6.1f)",
                         sampleCount, t, sample.sequence, pose.yaw, pose.pitch, pose.roll))
        }
    }

    func freeClipDidDisconnect(_ reason: String) {
        print("Disconnected: \(reason)")
    }
}

func argValue(_ flag: String, in args: [String]) -> String? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

let args = Array(CommandLine.arguments.dropFirst())
if args.contains("--verbose") {
    ClipStageLog.shared.echoToStdout = true
}
guard let sub = args.first else {
    printUsage()
    exit(0)
}

nonisolated(unsafe) var shouldQuit = false
signal(SIGINT) { _ in shouldQuit = true }

switch sub {
case "info":
    let spp = FreeClipSession()
    let del = CLIDelegate()
    spp.delegate = del
    do {
        try spp.connect(port: argValue("--port", in: args), nameFilter: "FreeClip")
        usleep(1_800_000)
        spp.disconnect()
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

case "imu":
    let seconds = Double(argValue("--seconds", in: args) ?? "10") ?? 10
    let spp = FreeClipSession()
    let del = CLIDelegate()
    if let rec = argValue("--record", in: args) {
        FileManager.default.createFile(atPath: rec, contents: nil)
        del.recordHandle = FileHandle(forWritingAtPath: rec)
    }
    spp.delegate = del
    do {
        try spp.connect(port: argValue("--port", in: args), nameFilter: "FreeClip")
        usleep(400_000)
        del.startTime = ProcessInfo.processInfo.systemUptime
        spp.startIMUStreaming()
        let deadline = Date().addingTimeInterval(seconds)
        while !shouldQuit && Date() < deadline {
            usleep(100_000)
        }
        spp.disconnect()
        try? del.recordHandle?.close()
        let dt = max(0.01, ProcessInfo.processInfo.systemUptime - del.startTime)
        print(String(format: "Done: %d frames in %.2fs (%.1f Hz)", del.sampleCount, dt, Double(del.sampleCount) / dt))
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

case "spatial":
    let seconds = Double(argValue("--seconds", in: args) ?? "0") ?? 0
    let reverb = Float(argValue("--reverb", in: args) ?? "18") ?? 18
    let algoStr = (argValue("--algo", in: args) ?? "hrtfhq").lowercased()

    var cfg = SpatialConfig()
    cfg.spatialize = true
    cfg.sourceMode = .dualPointStereo
    cfg.outputType = .headphones
    cfg.hrtfMode = .auto
    cfg.headTracking = false
    cfg.reverbEnabled = reverb > 0
    cfg.reverbBlend = reverb
    switch algoStr {
    case "hrtf": cfg.algorithm = .hrtf
    case "auto": cfg.algorithm = .useOutputType
    case "reset-spp":
    let hard = args.contains("--hard")
    let sem = DispatchSemaphore(value: 0)
    Task.detached {
        let res: FreeClipBluetoothRecovery.Result
        if hard {
            print("Restarting macOS bluetoothd (admin authorization required)...")
            res = await FreeClipBluetoothRecovery.restartBluetoothDaemon()
        } else {
            print("Reconnecting FreeClip via native IOBluetooth (passwordless)...")
            res = await FreeClipBluetoothRecovery.reconnectFreeClip()
        }
        print("\(res.ok ? "OK" : "FAILED"): \(res.message)")
        sem.signal()
    }
    sem.wait()

default:     cfg.algorithm = .hrtfHQ
    }

    let engine = SpatialEngine()
    engine.logger = { print($0) }
    engine.config = cfg

    let outID = engine.outputDevices().first { $0.name.localizedCaseInsensitiveContains("freeclip") }?.id
    let tap = ProcessTap()
    let spp = FreeClipSession()
    let del = CLIDelegate()
    del.engine = engine
    spp.delegate = del

    do {
        let aggID = try tap.start(muted: true, outputDeviceID: outID)
        try engine.start(outputDeviceID: outID, captureDeviceID: aggID)
        try spp.connect(port: argValue("--port", in: args), nameFilter: "FreeClip")
        usleep(300_000)
        spp.startIMUStreaming()
        print("FreeClip Spatial Audio running (Ctrl-C to stop)...")
        let start = Date()
        var lastTick = Date()
        while !shouldQuit {
            if seconds > 0 && Date().timeIntervalSince(start) >= seconds { break }
            usleep(200_000)
            if Date().timeIntervalSince(lastTick) >= 1.0 {
                lastTick = Date()
                let st = engine.pollState()
                let m = spp.metrics
                let pk = max(st.peakL, st.peakR)
                let pkDb = pk > 0 ? 20.0 * log10(Double(pk)) : -120.0
                print(String(format: "[telemetry] imu=%llu gaps=%llu dt=%.1fms ring=%llu peak=%.1fdBFS",
                             m.imuSamples, m.imuSeqGaps, m.avgSampleIntervalMs, st.ringFill, pkDb))
            }
        }
        spp.disconnect()
        engine.stop()
        tap.stop()
    } catch {
        tap.stop()
        engine.stop()
        spp.disconnect()
        fputs("Error: \(error)\n", stderr)
        exit(1)
    }

case "ota":
    let model = argValue("--model", in: args) ?? FreeClipOTAClient.defaultModel
    let wantAll = args.contains("--all")
    let verFilter = argValue("--version", in: args)
    let dlDir = argValue("--download", in: args)
    let client = FreeClipOTAClient()
    let sem = DispatchSemaphore(value: 0)
    Task.detached {
        defer { sem.signal() }
        do {
            var comps = try await client.checkVersions(model: model, latestOnly: !(wantAll || verFilter != nil))
            if let vf = verFilter {
                comps = comps.filter { $0.version.contains(vf) }
            }
            for (idx, c) in comps.enumerated() {
                print("[\(idx + 1)] \(c.version)  id=\(c.versionID)  date=\(c.createTime.prefix(10))")
                if let dir = dlDir {
                    let files = try await client.fetchFileList(baseURL: c.baseURL)
                    if let fw = files.first(where: { $0.path.hasSuffix(".zip") }) {
                        let safeVer = c.version.replacingOccurrences(of: " ", with: "_")
                        let dst = URL(fileURLWithPath: dir).appendingPathComponent("\(model)_\(safeVer)_\(fw.path)")
                        let (bytes, sha) = try await client.downloadAndVerify(entry: fw, to: dst)
                        print("    -> saved \(dst.path) (\(bytes) B, SHA-256 \(sha.prefix(16))… OK)")
                    }
                }
            }
        } catch {
            fputs("OTA error: \(error.localizedDescription)\n", stderr)
        }
    }
    sem.wait()

case "reset-spp":
    let hard = args.contains("--hard")
    let sem = DispatchSemaphore(value: 0)
    Task.detached {
        let res: FreeClipBluetoothRecovery.Result
        if hard {
            print("Restarting macOS bluetoothd (admin authorization required)...")
            res = await FreeClipBluetoothRecovery.restartBluetoothDaemon()
        } else {
            print("Reconnecting FreeClip via native IOBluetooth (passwordless)...")
            res = await FreeClipBluetoothRecovery.reconnectFreeClip()
        }
        print("\(res.ok ? "OK" : "FAILED"): \(res.message)")
        sem.signal()
    }
    sem.wait()

default:
    printUsage()
    exit(1)
}
