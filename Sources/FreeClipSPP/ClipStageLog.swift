import Foundation
import OSLog

public enum ClipLogLevel: String, Sendable, CaseIterable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
}

public enum ClipLogCategory: String, Sendable, CaseIterable {
    case spp = "spp"
    case imu = "imu"
    case spatial = "spatial"
    case ota = "ota"
    case ui = "ui"
}

public struct ClipLogEntry: Sendable, Identifiable, Equatable {
    public let id: UInt64
    public let timestamp: Date
    public let level: ClipLogLevel
    public let category: ClipLogCategory
    public let message: String

    public var formattedLine: String {
        let f = Self.timeFormatter
        return "[\(f.string(from: timestamp))] [\(level.rawValue)] [\(category.rawValue)] \(message)"
    }

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()
}

/// Unified native macOS OSLog + thread-safe in-memory ring buffer + optional JSONL log sink.
/// View live in Console.app or terminal via:
///   log stream --predicate 'subsystem == "dev.tinnci.clipstage"' --level debug
public final class ClipStageLog: @unchecked Sendable {
    public static let shared = ClipStageLog()
    public static let subsystem = "dev.tinnci.clipstage"

    private let lock = NSLock()
    private var nextID: UInt64 = 1
    private var ring: [ClipLogEntry] = []
    private let capacity = 300
    private var loggers: [ClipLogCategory: Logger] = [:]
    private var fileHandle: FileHandle?
    private let isoFormatter = ISO8601DateFormatter()
    private let pid = ProcessInfo.processInfo.processIdentifier

    public var source: String = ProcessInfo.processInfo.processName
    public var fileLoggingEnabled: Bool = true
    public var echoToStdout: Bool = false

    private init() {
        for cat in ClipLogCategory.allCases {
            loggers[cat] = Logger(subsystem: Self.subsystem, category: cat.rawValue)
        }
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        openLogFile()
    }

    private func openLogFile() {
        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/ClipStage", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let logURL = logsDir.appendingPathComponent("clipstage.jsonl")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        if let fh = try? FileHandle(forWritingTo: logURL) {
            _ = try? fh.seekToEnd()
            self.fileHandle = fh
        }
    }

    public var logFilePath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/ClipStage/clipstage.jsonl").path
    }

    public func log(_ level: ClipLogLevel, _ category: ClipLogCategory, _ message: String) {
        let now = Date()
        let entry: ClipLogEntry
        lock.lock()
        entry = ClipLogEntry(id: nextID, timestamp: now, level: level, category: category, message: message)
        nextID += 1
        ring.append(entry)
        if ring.count > capacity {
            ring.removeFirst(ring.count - capacity)
        }
        let fh = fileLoggingEnabled ? fileHandle : nil
        let logger = loggers[category]
        let echo = echoToStdout
        let src = source
        let currentPID = pid
        let tsStr = isoFormatter.string(from: now)
        lock.unlock()

        switch level {
        case .debug:   logger?.debug("\(message, privacy: .public)")
        case .info:    logger?.info("\(message, privacy: .public)")
        case .warning: logger?.warning("\(message, privacy: .public)")
        case .error:   logger?.error("\(message, privacy: .public)")
        }

        if let fh {
            let escaped = message
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
            let escapedSrc = src
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let jsonLine = "{\"ts\":\"\(tsStr)\",\"pid\":\(currentPID),\"src\":\"\(escapedSrc)\",\"level\":\"\(level.rawValue)\",\"cat\":\"\(category.rawValue)\",\"msg\":\"\(escaped)\"}\n"
            if let data = jsonLine.data(using: .utf8) {
                try? fh.write(contentsOf: data)
            }
        }

        if echo {
            print(entry.formattedLine)
        }
    }

    public func debug(_ cat: ClipLogCategory, _ msg: String) { log(.debug, cat, msg) }
    public func info(_ cat: ClipLogCategory, _ msg: String) { log(.info, cat, msg) }
    public func warn(_ cat: ClipLogCategory, _ msg: String) { log(.warning, cat, msg) }
    public func error(_ cat: ClipLogCategory, _ msg: String) { log(.error, cat, msg) }

    public func recentEntries(limit: Int = 100) -> [ClipLogEntry] {
        lock.lock()
        defer { lock.unlock() }
        if ring.count <= limit { return ring }
        return Array(ring.suffix(limit))
    }

    public func clear() {
        lock.lock()
        ring.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    public func exportText() -> String {
        recentEntries(limit: capacity).map(\.formattedLine).joined(separator: "\n")
    }
}

/// Snapshot of live SPP & IMU transport health metrics.
public struct FreeClipTransportMetrics: Sendable, Equatable {
    public var rxBytes: UInt64 = 0
    public var txBytes: UInt64 = 0
    public var framesValid: UInt64 = 0
    public var crcFailures: UInt64 = 0
    public var rxSilenceTimeouts: UInt64 = 0
    public var imuSamples: UInt64 = 0
    public var imuSeqGaps: UInt64 = 0
    public var imuRetries: Int = 0
    public var lastAckCode: UInt8? = nil
    public var avgSampleIntervalMs: Double = 0

    public init() {}
}
