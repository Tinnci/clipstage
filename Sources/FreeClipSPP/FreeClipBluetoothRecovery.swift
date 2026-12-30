import Foundation
import IOBluetooth

/// Two-tier Bluetooth / SPP recovery utilities for HUAWEI FreeClip on macOS.
/// - Tier 1 (`reconnectFreeClip`): Passwordless single-device ACL disconnect + reconnect via native IOBluetooth.
/// - Tier 2 (`restartBluetoothDaemon`): Hard fallback restarting macOS `bluetoothd` via native admin dialog.
public enum FreeClipBluetoothRecovery {
    public struct Result: Sendable {
        public let ok: Bool
        public let message: String
        public init(ok: Bool, message: String) {
            self.ok = ok
            self.message = message
        }
    }

    public static func findPairedFreeClip(nameFilter: String? = nil) -> IOBluetoothDevice? {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return nil
        }
        if let filter = nameFilter?.lowercased(), !filter.isEmpty {
            if let exact = paired.first(where: { ($0.name ?? "").lowercased().contains(filter) }) {
                return exact
            }
        }
        return paired.first { dev in
            let name = (dev.name ?? "").lowercased()
            return name.contains("freeclip") || name.contains("freebuds") || name.contains("huawei")
        }
    }

    /// Returns `true` if a paired FreeClip is currently connected over Bluetooth,
    /// `false` if paired but disconnected (e.g. in charging case), or `nil` if not found in IOBluetooth.
    public static func isFreeClipBluetoothConnected(nameFilter: String? = nil) -> Bool? {
        guard let device = findPairedFreeClip(nameFilter: nameFilter) else {
            return nil
        }
        return device.isConnected()
    }

    /// Tier 1: Passwordless single-device Bluetooth reconnect (does not disturb other BT devices).
    public static func reconnectFreeClip(nameFilter: String? = nil) async -> Result {
        guard let device = findPairedFreeClip(nameFilter: nameFilter) else {
            return Result(ok: false, message: "No paired FreeClip found in IOBluetooth")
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
            return Result(ok: false, message: "IOBluetooth reconnect failed (rc=\(openRc))")
        }
        // Give macOS IOBluetoothSerialManager & A2DP endpoints time to recreate /dev/cu.*
        try? await Task.sleep(for: .milliseconds(2500))
        return Result(ok: true, message: "Reconnected \(devName)")
    }

    /// Tier 2: Hard fallback restarting macOS `bluetoothd` via native Touch ID / admin password dialog.
    public static func restartBluetoothDaemon(nameFilter: String? = nil) async -> Result {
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
            return Result(ok: false, message: "Failed to invoke osascript: \(error.localizedDescription)")
        }
        guard proc.terminationStatus == 0 else {
            let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Result(ok: false, message: errText.isEmpty ? "Authorization cancelled" : errText)
        }

        // Wait for launchd to respawn bluetoothd
        try? await Task.sleep(for: .seconds(4))

        if let device = findPairedFreeClip(nameFilter: nameFilter) {
            let rc = device.openConnection()
            ClipStageLog.shared.info(.spp, "Post-bluetoothd IOBluetooth openConnection rc=\(rc)")
        }
        try? await Task.sleep(for: .seconds(3))
        return Result(ok: true, message: "bluetoothd restarted")
    }
}
