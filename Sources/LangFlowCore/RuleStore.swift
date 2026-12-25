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
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            return .default
        }
        do {
            let data = try Data(contentsOf: configURL)
            let decoder = JSONDecoder()
            return try decoder.decode(AppConfig.self, from: data)
        } catch {
            return .default
        }
    }

    /// Saves user settings safely to config.json.
    @discardableResult
    public func save(_ config: AppConfig) -> Bool {
        do {
            let directory = configURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(config)
            try data.write(to: configURL, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    public func loadMemory() -> [String: String] {
        guard FileManager.default.fileExists(atPath: memoryURL.path) else {
            return [:]
        }
        do {
            let data = try Data(contentsOf: memoryURL)
            let decoder = JSONDecoder()
            return try decoder.decode([String: String].self, from: data)
        } catch {
            return [:]
        }
    }

    @discardableResult
    public func saveMemory(_ memory: [String: String]) -> Bool {
        do {
            let directory = memoryURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(memory)
            try data.write(to: memoryURL, options: [.atomic])
            return true
        } catch {
            return false
        }
    }
}
