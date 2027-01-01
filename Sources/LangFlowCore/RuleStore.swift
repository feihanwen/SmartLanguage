import Foundation

public final class RuleStore: Sendable {
    public let configURL: URL
    public let memoryURL: URL
    private let ioQueue = DispatchQueue(label: "com.langflow.rulestore.io", qos: .utility)

    public var hasExistingConfig: Bool {
        FileManager.default.fileExists(atPath: configURL.path)
    }

    public init(configURL: URL? = nil, memoryURL: URL? = nil) {
        if let configURL {
            self.configURL = configURL
            self.memoryURL = memoryURL ?? configURL.deletingLastPathComponent().appendingPathComponent("memory.json", isDirectory: false)
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            let baseDir = appSupport.appendingPathComponent("SmartLanguage", isDirectory: true)
            let legacyDir = appSupport.appendingPathComponent("LangFlow", isDirectory: true)
            if !FileManager.default.fileExists(atPath: baseDir.path),
               FileManager.default.fileExists(atPath: legacyDir.path) {
                try? FileManager.default.copyItem(at: legacyDir, to: baseDir)
            }
            self.configURL = baseDir.appendingPathComponent("config.json", isDirectory: false)
            self.memoryURL = memoryURL ?? baseDir.appendingPathComponent("memory.json", isDirectory: false)
        }
    }

    public func load() -> AppConfig { readJSON(from: configURL, default: .default) }

    @discardableResult
    public func save(_ config: AppConfig) -> Bool { Self.writeJSON(config, to: configURL) }

    public func saveAsync(_ config: AppConfig) {
        let url = configURL
        ioQueue.async { _ = Self.writeJSON(config, to: url) }
    }

    public func loadMemory() -> [String: String] { readJSON(from: memoryURL, default: [:]) }

    @discardableResult
    public func saveMemory(_ memory: [String: String]) -> Bool { Self.writeJSON(memory, to: memoryURL) }

    public func saveMemoryAsync(_ memory: [String: String]) {
        let url = memoryURL
        ioQueue.async { _ = Self.writeJSON(memory, to: url) }
    }

    public func flushPendingWrites() {
        ioQueue.sync {}
    }

    private func readJSON<T: Decodable>(from url: URL, default fallback: T) -> T {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return fallback
        }
        if let decoded = try? JSONDecoder().decode(T.self, from: data) {
            return decoded
        }
        if !data.isEmpty {
            let backupURL = url
                .deletingPathExtension()
                .appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).bak")
            try? FileManager.default.copyItem(at: url, to: backupURL)
        }
        return fallback
    }

    @discardableResult
    private static func writeJSON<T: Encodable>(_ value: T, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(value).write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }
}
