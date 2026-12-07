import CryptoKit
import Foundation

struct SSHCacheEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { "\(host):\(port):\(algorithm)" }
    var host: String
    var port: Int
    var hostPort: String
    var algorithm: String
    var fingerprint: String

    init(host: String, port: Int = 22, hostPort: String = "", algorithm: String = "", fingerprint: String = "") {
        self.host = host
        self.port = port > 0 ? port : 22
        self.hostPort = hostPort.isEmpty ? (self.port == 22 ? host : "\(host):\(self.port)") : hostPort
        self.algorithm = algorithm
        self.fingerprint = fingerprint
    }

    enum CodingKeys: String, CodingKey { case host, port, hostPort, algorithm, keyType, fingerprint, keyPreview }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            host: c.decodeString(.host),
            port: max(1, c.decodeInt(.port, default: 22)),
            hostPort: c.decodeString(.hostPort),
            algorithm: c.decodeString(.algorithm, default: c.decodeString(.keyType)),
            fingerprint: c.decodeString(.fingerprint, default: c.decodeString(.keyPreview))
        )
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(host, forKey: .host); try c.encode(port, forKey: .port)
        try c.encode(hostPort, forKey: .hostPort); try c.encode(algorithm, forKey: .algorithm)
        try c.encode(fingerprint, forKey: .fingerprint)
    }

    static func parseKnownHostsFile(at path: String) -> [SSHCacheEntry] {
        guard !path.isEmpty, let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        var results: [SSHCacheEntry] = []
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("@revoked") { continue }
            var parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if let first = parts.first, first.hasPrefix("@") { parts.removeFirst() }
            guard parts.count >= 3 else { continue }
            let hostField = parts[0].split(separator: ",").first.map(String.init) ?? parts[0]
            if hostField.hasPrefix("|1|") { continue }
            let fp: String = {
                guard let keyData = Data(base64Encoded: parts[2]) else { return String(parts[2].prefix(16)) + "..." }
                let digest = Data(SHA256.hash(data: keyData)).base64EncodedString().replacingOccurrences(of: "=", with: "")
                return "SHA256:\(digest)"
            }()
            var parsedHost = hostField
            var parsedPort = 22
            if hostField.hasPrefix("["), let closeBracket = hostField.firstIndex(of: "]") {
                parsedHost = String(hostField[hostField.index(after: hostField.startIndex)..<closeBracket])
                let remainder = hostField[hostField.index(after: closeBracket)...]
                if remainder.hasPrefix(":"), let p = Int(remainder.dropFirst()), p > 0 { parsedPort = p }
            }
            results.append(SSHCacheEntry(host: parsedHost, port: parsedPort, algorithm: parts[1], fingerprint: fp))
        }
        return results
    }
}

struct SSHCacheInfo: Codable, Equatable, Hashable, Sendable {
    var knownHostsPath: String
    var knownHostCount: Int
    var dirCacheCount: Int
    var entries: [SSHCacheEntry]

    var path: String { knownHostsPath }
    var count: Int { max(knownHostCount, entries.count) }

    init(knownHostsPath: String = "", knownHostCount: Int = 0, dirCacheCount: Int = 0, entries: [SSHCacheEntry] = []) {
        self.knownHostsPath = knownHostsPath; self.knownHostCount = knownHostCount
        self.dirCacheCount = dirCacheCount; self.entries = entries
    }

    enum CodingKeys: String, CodingKey { case knownHostsPath, path, knownHostCount, count, dirCacheCount, entries }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let p = c.decodeString(.knownHostsPath, default: c.decodeString(.path))
        var decodedEntries: [SSHCacheEntry] = c.decodeArray(.entries)
        if decodedEntries.isEmpty && !p.isEmpty { decodedEntries = SSHCacheEntry.parseKnownHostsFile(at: p) }
        let decodedCount = c.decodeInt(.knownHostCount, default: c.decodeInt(.count, default: decodedEntries.count))
        knownHostsPath = p
        knownHostCount = max(decodedCount, decodedEntries.count)
        dirCacheCount = c.decodeInt(.dirCacheCount)
        entries = decodedEntries
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(knownHostsPath, forKey: .knownHostsPath)
        try c.encode(knownHostCount, forKey: .knownHostCount)
        try c.encode(dirCacheCount, forKey: .dirCacheCount)
        try c.encode(entries, forKey: .entries)
    }
}

struct SSHCacheClearResult: Codable, Equatable, Hashable, Sendable {
    var removedKnownHosts: Int
    var clearedDirCaches: Int
    var knownHostsPath: String

    init(removedKnownHosts: Int = 0, clearedDirCaches: Int = 0, knownHostsPath: String = "") {
        self.removedKnownHosts = removedKnownHosts; self.clearedDirCaches = clearedDirCaches
        self.knownHostsPath = knownHostsPath
    }

    enum CodingKeys: String, CodingKey { case removedKnownHosts, removed, clearedDirCaches, knownHostsPath, path }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        removedKnownHosts = c.decodeInt(.removedKnownHosts, default: c.decodeInt(.removed))
        clearedDirCaches = c.decodeInt(.clearedDirCaches)
        knownHostsPath = c.decodeString(.knownHostsPath, default: c.decodeString(.path))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(removedKnownHosts, forKey: .removedKnownHosts)
        try c.encode(clearedDirCaches, forKey: .clearedDirCaches)
        try c.encode(knownHostsPath, forKey: .knownHostsPath)
    }
}
