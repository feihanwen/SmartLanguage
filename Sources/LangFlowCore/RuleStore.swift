// Reads and writes config.json and memory.json in Application Support.
import Foundation

/// Handles saving and loading user rules and remembered languages on disk.
public final class RuleStore: Sendable {
    public let configURL: URL
    public let memoryURL: URL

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

    /// Loads user settings from disk, or returns default settings if not found.
    public func load() -> AppConfig {
        readJSON(from: configURL, default: .default)
    }

    /// Saves user settings safely to config.json.
    @discardableResult
    public func save(_ config: AppConfig) -> Bool {
        writeJSON(config, to: configURL)
    }

    public func loadMemory() -> [String: String] {
        readJSON(from: memoryURL, default: [:])
    }

    @discardableResult
    public func saveMemory(_ memory: [String: String]) -> Bool {
        writeJSON(memory, to: memoryURL)
    }

    private func readJSON<T: Decodable>(from url: URL, default fallback: T) -> T {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return fallback
        }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            return fallback
        }
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) -> Bool {
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(value)
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }
}
