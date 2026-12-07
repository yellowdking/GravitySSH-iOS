import Foundation

struct DiagnosticEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    var seq: Int
    var timestamp: String
    var level: String
    var domain: String
    var stage: String
    var code: String
    var durationMs: Int
    var source: String
    var detail: String

    var id: Int { seq }
    var isError: Bool { level.lowercased() == "error" }

    init(
        seq: Int = 0, timestamp: String = "", level: String = "info", domain: String = "",
        stage: String = "", code: String = "", durationMs: Int = 0, source: String = "", detail: String = ""
    ) {
        self.seq = seq; self.timestamp = timestamp; self.level = level; self.domain = domain
        self.stage = stage; self.code = code; self.durationMs = durationMs
        self.source = source; self.detail = detail
    }

    enum CodingKeys: String, CodingKey {
        case seq, timestamp, level, domain, stage, code, durationMs, source, detail
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seq = c.decodeInt(.seq, default: 0)
        timestamp = c.decodeString(.timestamp)
        level = c.decodeString(.level)
        domain = c.decodeString(.domain)
        stage = c.decodeString(.stage)
        code = c.decodeString(.code)
        durationMs = c.decodeInt(.durationMs, default: 0)
        source = c.decodeString(.source)
        detail = c.decodeString(.detail)
    }
}

struct DiagnosticSummary: Codable, Equatable, Hashable, Sendable {
    var totalRecorded: Int
    var errorCount: Int
    var entries: [DiagnosticEntry]

    init(totalRecorded: Int = 0, errorCount: Int = 0, entries: [DiagnosticEntry] = []) {
        self.totalRecorded = totalRecorded; self.errorCount = errorCount; self.entries = entries
    }

    enum CodingKeys: String, CodingKey { case totalRecorded, errorCount, entries }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalRecorded = c.decodeInt(.totalRecorded, default: 0)
        errorCount = c.decodeInt(.errorCount, default: 0)
        entries = (try? c.decode([DiagnosticEntry].self, forKey: .entries)) ?? []
    }
}
