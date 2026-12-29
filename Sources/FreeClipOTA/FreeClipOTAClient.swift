import CryptoKit
import Foundation

public struct FreeClipOTAComponent: Sendable, Equatable, Identifiable {
    public var id: String { versionID }
    public let version: String
    public let versionID: String
    public let createTime: String
    public let baseURL: URL
}

public struct FreeClipOTAFileEntry: Sendable, Equatable {
    public let path: String
    public let size: Int
    public let sha256: String
    public let md5: String
    public let downloadURL: URL
}

public enum FreeClipOTAError: Error, LocalizedError {
    case invalidRegion(String)
    case noUpdateFound(status: String)
    case invalidResponse
    case checksumMismatch(expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case .invalidRegion(let r): return "Unsupported HOTA region: \(r)"
        case .noUpdateFound(let s): return "No firmware update returned (status=\(s))"
        case .invalidResponse: return "Invalid response from Huawei HOTA server"
        case .checksumMismatch(let e, let a): return "SHA-256 mismatch: expected \(e), got \(a)"
        }
    }
}

/// Clean-room Swift HOTA metadata & verified download client for HUAWEI FreeClip 1 (BTFT0017).
public struct FreeClipOTAClient: Sendable {
    public static let servers: [String: String] = [
        "CN":  "https://update-drcn.platform.hicloud.com",
        "DR1": "https://update-drcn.platform.hicloud.com",
        "DR2": "https://update-dra.platform.hicloud.com",
        "DR3": "https://update-dre.platform.hicloud.com",
        "DR4": "https://update-drru.platform.hicloud.com",
    ]

    public static let defaultModel = "BTFT0017"
    public static let defaultBaselineVersion = "HarmonyOS 4.2.0.172(F001H003C00)"

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func checkVersions(
        model: String = defaultModel,
        baselineVersion: String = defaultBaselineVersion,
        deviceID: String = "0000000000000000",
        region: String = "CN",
        latestOnly: Bool = true
    ) async throws -> [FreeClipOTAComponent] {
        guard let host = Self.servers[region.uppercased()] else {
            throw FreeClipOTAError.invalidRegion(region)
        }
        let latestParam = latestOnly ? "true" : "false"
        guard let url = URL(string: "\(host)/smartAccessory/v2/Check.action?latest=\(latestParam)&defenceHijack=true") else {
            throw FreeClipOTAError.invalidResponse
        }

        let payload: [String: Any] = [
            "rules": [
                "deviceName": "Huawei\(model)",
                "packageName": "com.huawei.\(model)",
                "deviceId": deviceID,
                "packageType": "full",
                "packageVersionCode": baselineVersion,
                "firmware": baselineVersion,
                "os": "smarthome",
                "extra_info": "false|0|Huawei\(model)|\(region.uppercased())|0|0",
            ]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("okhttp/4.9.3", forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FreeClipOTAError.invalidResponse
        }
        let status = "\(root["status"] ?? "")"
        guard status == "0", let rawComponents = root["components"] as? [[String: Any]] else {
            throw FreeClipOTAError.noUpdateFound(status: status)
        }

        return rawComponents.compactMap { c in
            guard let ver = c["version"] as? String,
                  let vid = c["versionID"] as? String,
                  let rawURL = c["url"] as? String,
                  var comps = URLComponents(string: rawURL) else {
                return nil
            }
            comps.scheme = "https"
            if let reserve = c["reserveUrl"] as? String, !reserve.isEmpty {
                comps.host = reserve
            }
            if !comps.path.hasSuffix("/") {
                comps.path += "/"
            }
            guard let baseURL = comps.url else { return nil }
            return FreeClipOTAComponent(
                version: ver,
                versionID: vid,
                createTime: (c["createTime"] as? String) ?? "",
                baseURL: baseURL
            )
        }
    }

    public func fetchFileList(baseURL: URL) async throws -> [FreeClipOTAFileEntry] {
        let flURL = baseURL.appendingPathComponent("full/filelist.xml")
        let (data, _) = try await session.data(from: flURL)
        let parser = FileListXMLParser(baseURL: baseURL)
        return parser.parse(data: data)
    }

    public func fetchChangelog(baseURL: URL, language: String = "zh-cn") async throws -> [String] {
        let clURL = baseURL.appendingPathComponent("full/changelog.xml")
        let (data, _) = try await session.data(from: clURL)
        let parser = ChangelogXMLParser(targetLanguage: language)
        return parser.parse(data: data)
    }

    public func downloadAndVerify(entry: FreeClipOTAFileEntry, to destination: URL) async throws -> (bytes: Int, sha256: String) {
        let (data, _) = try await session.data(from: entry.downloadURL)
        let digest = SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
        if !entry.sha256.isEmpty && digest != entry.sha256.uppercased() {
            throw FreeClipOTAError.checksumMismatch(expected: entry.sha256.uppercased(), actual: digest)
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        return (data.count, digest)
    }
}

// MARK: - Minimal XML Parsers

private final class FileListXMLParser: NSObject, XMLParserDelegate {
    private let baseURL: URL
    private var entries: [FreeClipOTAFileEntry] = []
    private var inFile = false
    private var currentTag = ""
    private var fields: [String: String] = [:]

    init(baseURL: URL) { self.baseURL = baseURL }

    func parse(data: Data) -> [FreeClipOTAFileEntry] {
        let p = XMLParser(data: data)
        p.delegate = self
        p.parse()
        return entries
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "file" {
            inFile = true
            fields.removeAll()
        } else if inFile {
            currentTag = elementName
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inFile, !currentTag.isEmpty else { return }
        fields[currentTag, default: ""] += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "file" {
            inFile = false
            let spath = (fields["spath"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !spath.isEmpty {
                let size = Int((fields["size"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                let sha = (fields["sha256"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let md5 = (fields["md5"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let url = baseURL.appendingPathComponent("full/\(spath)")
                entries.append(FreeClipOTAFileEntry(path: spath, size: size, sha256: sha, md5: md5, downloadURL: url))
            }
        } else {
            currentTag = ""
        }
    }
}

private final class ChangelogXMLParser: NSObject, XMLParserDelegate {
    private let targetLanguage: String
    private var inTargetLang = false
    private var inFeature = false
    private var currentText = ""
    private var features: [String] = []

    init(targetLanguage: String) { self.targetLanguage = targetLanguage.lowercased() }

    func parse(data: Data) -> [String] {
        let p = XMLParser(data: data)
        p.delegate = self
        p.parse()
        return features
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "language" {
            let lang = (attributeDict["name"] ?? "").lowercased()
            inTargetLang = (lang == targetLanguage)
        } else if inTargetLang && elementName == "feature" {
            inFeature = true
            currentText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inFeature { currentText += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "language" {
            inTargetLang = false
        } else if inFeature && elementName == "feature" {
            inFeature = false
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { features.append(trimmed) }
        }
    }
}
