// Identifies open documents in Word, PowerPoint, and Google Docs/Slides/Sheets.
import Foundation

/// Supported document types that can remember their own language.
public enum DocumentKind: String, Codable, Equatable, Hashable, Sendable {
    case microsoftWord
    case microsoftPowerPoint
    case googleDocs
    case googleSlides
    case googleSheets

    public var supportsContentAutoDetection: Bool {
        switch self {
        case .microsoftWord, .microsoftPowerPoint, .googleDocs, .googleSlides:
            return true
        case .googleSheets:
            return false
        }
    }

    public var isNativeApp: Bool {
        switch self {
        case .microsoftWord, .microsoftPowerPoint:
            return true
        case .googleDocs, .googleSlides, .googleSheets:
            return false
        }
    }

    public var appTag: String {
        switch self {
        case .microsoftWord: return "word"
        case .microsoftPowerPoint: return "ppt"
        case .googleDocs: return "google:document"
        case .googleSlides: return "google:presentation"
        case .googleSheets: return "google:spreadsheets"
        }
    }

    public var defaultDisplayName: String {
        switch self {
        case .microsoftWord: return "Word Document"
        case .microsoftPowerPoint: return "PowerPoint"
        case .googleDocs: return "Google Doc"
        case .googleSlides: return "Google Slides"
        case .googleSheets: return "Google Sheets"
        }
    }
}

/// Unique info for one open document window or browser tab.
public struct DocumentIdentity: Equatable, Hashable, Sendable {
    public let kind: DocumentKind
    public let contextKey: String
    public let displayName: String
    public let isEphemeral: Bool
    public let rawDocumentID: String?
    public let bundleIdentifier: String

    public init(
        kind: DocumentKind,
        contextKey: String,
        displayName: String,
        isEphemeral: Bool,
        rawDocumentID: String? = nil,
        bundleIdentifier: String
    ) {
        self.kind = kind
        self.contextKey = contextKey
        self.displayName = displayName
        self.isEphemeral = isEphemeral
        self.rawDocumentID = rawDocumentID
        self.bundleIdentifier = bundleIdentifier
    }
}

/// Parses Google Docs, Slides, and Sheets URLs into a DocumentIdentity.
public enum DocumentURLParser {
    private static let browserSuffixes: [String] = [
        " - Google Chrome",
        " - Safari",
        " - Microsoft Edge",
        " - Arc",
        " - Brave",
        " - Vivaldi",
        " - Chromium",
        " - Opera",
        " — Mozilla Firefox"
    ]

    private static let googleProductSuffixes: [String] = [
        " - Google Docs",
        " - Google Slides",
        " - Google Sheets",
        " - Google 文档",
        " - Google 幻灯片",
        " - Google 表格",
        " - Google 文件",
        " - Google 簡報",
        " - Google 試算表"
    ]

    private static let disallowedDocIDs: Set<String> = [
        "create", "u", "edit", "view", "preview", "new", "open", "about", "home", "d"
    ]

    public static func parse(
        urlString: String,
        browserBundleID: String,
        windowTitle: String? = nil
    ) -> DocumentIdentity? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let components = URLComponents(string: candidate),
              let rawHost = components.host?.lowercased() else {
            return nil
        }

        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        guard host == "docs.google.com" else {
            return nil
        }

        let segments = components.path.split(separator: "/").map(String.init)
        guard let first = segments.first?.lowercased() else { return nil }

        let kind: DocumentKind
        switch first {
        case "document":
            kind = .googleDocs
        case "presentation":
            kind = .googleSlides
        case "spreadsheets":
            kind = .googleSheets
        default:
            return nil
        }

        // Support both /<type>/d/<DOC_ID>/... and /<type>/u/<N>/d/<DOC_ID>/...
        var docID: String?
        if segments.count >= 3, segments[1] == "d" {
            docID = segments[2]
        } else if segments.count >= 5,
                  segments[1] == "u",
                  Int(segments[2]) != nil,
                  segments[3] == "d" {
            docID = segments[4]
        }

        guard let resolvedID = docID,
              isValidGoogleDocumentID(resolvedID) else {
            return nil
        }

        let cleanTitle = cleanGoogleDocumentTitle(windowTitle) ?? kind.defaultDisplayName
        let contextKey = "doc:\(kind.appTag):\(resolvedID)"

        return DocumentIdentity(
            kind: kind,
            contextKey: contextKey,
            displayName: cleanTitle,
            isEphemeral: false,
            rawDocumentID: resolvedID,
            bundleIdentifier: browserBundleID
        )
    }

    public static func cleanGoogleDocumentTitle(_ rawTitle: String?) -> String? {
        guard var title = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else {
            return nil
        }

        // Remove trailing tab count / memory / audio suffixes sometimes added by browsers (e.g. " - Audio playing")
        var changed = true
        while changed {
            changed = false
            for suffix in browserSuffixes where title.hasSuffix(suffix) {
                title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
            for suffix in googleProductSuffixes where title.hasSuffix(suffix) {
                title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
        }

        return title.isEmpty ? nil : title
    }

    private static func isValidGoogleDocumentID(_ id: String) -> Bool {
        let lower = id.lowercased()
        guard id.count >= 8, !disallowedDocIDs.contains(lower) else {
            return false
        }
        return id.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57)   // 0-9
                || (v >= 65 && v <= 90)   // A-Z
                || (v >= 97 && v <= 122)  // a-z
                || v == 45                // -
                || v == 95                // _
        }
    }
}

/// Parses macOS Word and PowerPoint window info into a DocumentIdentity.
public enum NativeDocumentIdentityParser {
    public static let wordBundleID = "com.microsoft.Word"
    public static let powerPointBundleID = "com.microsoft.Powerpoint"

    public static let supportedBundleIDs: Set<String> = [
        wordBundleID,
        powerPointBundleID
    ]

    private static let ignoredSubroles: Set<String> = [
        "AXDialog",
        "AXSheet",
        "AXFloatingWindow",
        "AXSystemDialog",
        "AXUnknown"
    ]

    private static let titleSuffixes: [String] = [
        " - Microsoft Word",
        " - Word",
        " - Microsoft PowerPoint",
        " - PowerPoint",
        " - Saved to my Mac",
        " - Saved",
        " - 已保存到我的 Mac",
        " - 已保存",
        " - Read-Only",
        " - 只读",
        " [Compatibility Mode]",
        " [兼容模式]",
        " (Read-Only)",
        " (只读)"
    ]

    private static let unsavedTitlePatterns: [String] = [
        #"^document\s*\d+$"#,
        #"^文稿\s*\d+$"#,
        #"^presentation\s*\d+$"#,
        #"^演示文稿\s*\d+$"#,
        #"^untitled(\s*\d+)?$"#,
        #"^未命名(\s*\d+)?$"#
    ]

    public static func isSupportedNativeApp(bundleIdentifier: String) -> Bool {
        supportedBundleIDs.contains(bundleIdentifier)
    }

    public static func documentKind(for bundleIdentifier: String) -> DocumentKind? {
        switch bundleIdentifier {
        case wordBundleID:
            return .microsoftWord
        case powerPointBundleID:
            return .microsoftPowerPoint
        default:
            return nil
        }
    }

    public static func appTag(for bundleIdentifier: String) -> String? {
        documentKind(for: bundleIdentifier)?.appTag
    }

    public static func parse(
        bundleIdentifier: String,
        axDocument: String?,
        windowTitle: String?,
        windowSubrole: String?,
        pid: pid_t
    ) -> DocumentIdentity? {
        guard let kind = documentKind(for: bundleIdentifier) else {
            return nil
        }

        if let subrole = windowSubrole, ignoredSubroles.contains(subrole) {
            return nil
        }

        let cleanedTitle = cleanNativeWindowTitle(windowTitle)
        let canonicalDoc = canonicalizeDocumentURI(axDocument)

        if canonicalDoc == nil && cleanedTitle == nil {
            return nil
        }

        let displayName = cleanedTitle
            ?? canonicalDoc.flatMap { displayNameFromURI($0) }
            ?? kind.defaultDisplayName

        if let canonicalDoc {
            let contextKey = "doc:\(kind.appTag):\(canonicalDoc)"
            return DocumentIdentity(
                kind: kind,
                contextKey: contextKey,
                displayName: displayName,
                isEphemeral: false,
                rawDocumentID: canonicalDoc,
                bundleIdentifier: bundleIdentifier
            )
        }

        let title = cleanedTitle!
        if isGenericUnsavedTitle(title) {
            let contextKey = "doc-ephemeral:\(kind.appTag):\(pid):\(title.lowercased())"
            return DocumentIdentity(
                kind: kind,
                contextKey: contextKey,
                displayName: title,
                isEphemeral: true,
                rawDocumentID: nil,
                bundleIdentifier: bundleIdentifier
            )
        }

        let contextKey = "doc:\(kind.appTag):title:\(title.lowercased())"
        return DocumentIdentity(
            kind: kind,
            contextKey: contextKey,
            displayName: title,
            isEphemeral: false,
            rawDocumentID: nil,
            bundleIdentifier: bundleIdentifier
        )
    }

    public static func cleanNativeWindowTitle(_ rawTitle: String?) -> String? {
        guard var title = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else {
            return nil
        }

        var changed = true
        while changed {
            changed = false
            for suffix in titleSuffixes where title.hasSuffix(suffix) {
                title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
        }

        return title.isEmpty ? nil : title
    }

    private static func canonicalizeDocumentURI(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().hasPrefix("file://") {
            if let url = URL(string: trimmed) {
                return "file://" + url.path.lowercased()
            }
            let decoded = trimmed.removingPercentEncoding ?? trimmed
            return decoded.lowercased()
        }

        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() {
            let path = url.path.lowercased()
            return "\(scheme)://\(host)\(path)"
        }

        return trimmed.lowercased()
    }

    private static func displayNameFromURI(_ canonical: String) -> String? {
        let lastComponent = (canonical as NSString).lastPathComponent
        return lastComponent.isEmpty ? nil : lastComponent
    }

    private static func isGenericUnsavedTitle(_ title: String) -> Bool {
        let lower = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for pattern in unsavedTitlePatterns {
            if lower.range(of: pattern, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }
}
