import Foundation

public enum DocumentKind: String, Codable, Equatable, Hashable, Sendable {
    case microsoftWord, microsoftPowerPoint, googleDocs, googleSlides, googleSheets

    public var supportsContentAutoDetection: Bool {
        self != .googleSheets
    }

    public var isNativeApp: Bool {
        self == .microsoftWord || self == .microsoftPowerPoint
    }

    public var appTag: String {
        switch self {
        case .microsoftWord: "word"
        case .microsoftPowerPoint: "ppt"
        case .googleDocs: "google:document"
        case .googleSlides: "google:presentation"
        case .googleSheets: "google:spreadsheets"
        }
    }

    public var defaultDisplayName: String {
        switch self {
        case .microsoftWord: "Word Document"
        case .microsoftPowerPoint: "PowerPoint"
        case .googleDocs: "Google Doc"
        case .googleSlides: "Google Slides"
        case .googleSheets: "Google Sheets"
        }
    }
}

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

public enum DocumentURLParser {
    private static let browserSuffixes = [
        " - Google Chrome", " - Safari", " - Microsoft Edge", " - Arc",
        " - Brave", " - Vivaldi", " - Chromium", " - Opera", " — Mozilla Firefox"
    ]
    private static let googleProductSuffixes = [
        " - Google Docs", " - Google Slides", " - Google Sheets",
        " - Google 文档", " - Google 幻灯片", " - Google 表格",
        " - Google 文件", " - Google 簡報", " - Google 試算表"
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
        guard !trimmed.isEmpty,
              let components = URLRuleMatcher.makeURLComponents(from: trimmed),
              let rawHost = components.host?.lowercased(),
              URLRuleMatcher.stripLeadingWWW(rawHost) == "docs.google.com" else {
            return nil
        }

        let segments = components.path.split(separator: "/").map(String.init)
        guard let first = segments.first?.lowercased() else { return nil }
        let kind: DocumentKind
        switch first {
        case "document": kind = .googleDocs
        case "presentation": kind = .googleSlides
        case "spreadsheets": kind = .googleSheets
        default: return nil
        }

        let docID: String?
        if segments.count >= 3, segments[1] == "d" {
            docID = segments[2]
        } else if segments.count >= 5, segments[1] == "u", Int(segments[2]) != nil, segments[3] == "d" {
            docID = segments[4]
        } else {
            docID = nil
        }

        guard let resolvedID = docID, isValidGoogleDocumentID(resolvedID) else { return nil }
        return DocumentIdentity(
            kind: kind,
            contextKey: "doc:\(kind.appTag):\(resolvedID)",
            displayName: cleanGoogleDocumentTitle(windowTitle) ?? kind.defaultDisplayName,
            isEphemeral: false,
            rawDocumentID: resolvedID,
            bundleIdentifier: browserBundleID
        )
    }

    public static func cleanGoogleDocumentTitle(_ rawTitle: String?) -> String? {
        stripTrailingSuffixes(rawTitle, suffixes: browserSuffixes + googleProductSuffixes)
    }

    private static func isValidGoogleDocumentID(_ id: String) -> Bool {
        guard id.count >= 8, !disallowedDocIDs.contains(id.lowercased()) else { return false }
        return id.unicodeScalars.allSatisfy { s in
            let v = s.value
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 45 || v == 95
        }
    }
}

public enum NativeDocumentIdentityParser {
    public static let wordBundleID = "com.microsoft.Word"
    public static let powerPointBundleID = "com.microsoft.Powerpoint"
    public static let supportedBundleIDs: Set<String> = [wordBundleID, powerPointBundleID]

    private static let ignoredSubroles: Set<String> = ["AXDialog", "AXSheet", "AXFloatingWindow", "AXSystemDialog", "AXUnknown"]
    private static let titleSuffixes = [
        " - Microsoft Word", " - Word", " - Microsoft PowerPoint", " - PowerPoint",
        " - Saved to my Mac", " - Saved", " - 已保存到我的 Mac", " - 已保存",
        " - Read-Only", " - 只读", " [Compatibility Mode]", " [兼容模式]", " (Read-Only)", " (只读)"
    ]
    private static let unsavedTitlePatterns = [
        #"^document\s*\d+$"#, #"^文稿\s*\d+$"#, #"^presentation\s*\d+$"#,
        #"^演示文稿\s*\d+$"#, #"^untitled(\s*\d+)?$"#, #"^未命名(\s*\d+)?$"#
    ]

    public static func isSupportedNativeApp(bundleIdentifier: String) -> Bool {
        supportedBundleIDs.contains(bundleIdentifier)
    }

    public static func documentKind(for bundleIdentifier: String) -> DocumentKind? {
        switch bundleIdentifier {
        case wordBundleID: .microsoftWord
        case powerPointBundleID: .microsoftPowerPoint
        default: nil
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
        guard let kind = documentKind(for: bundleIdentifier) else { return nil }
        if let subrole = windowSubrole, ignoredSubroles.contains(subrole) { return nil }

        let cleanedTitle = cleanNativeWindowTitle(windowTitle)
        if let canonicalDoc = canonicalizeDocumentURI(axDocument) {
            let last = (canonicalDoc as NSString).lastPathComponent
            return DocumentIdentity(
                kind: kind,
                contextKey: "doc:\(kind.appTag):\(canonicalDoc)",
                displayName: cleanedTitle ?? (last.isEmpty ? nil : last) ?? kind.defaultDisplayName,
                isEphemeral: false,
                rawDocumentID: canonicalDoc,
                bundleIdentifier: bundleIdentifier
            )
        }

        guard let title = cleanedTitle else { return nil }
        let lowerTitle = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let isUnsaved = unsavedTitlePatterns.contains { lowerTitle.range(of: $0, options: .regularExpression) != nil }
        let key = isUnsaved
            ? "doc-ephemeral:\(kind.appTag):\(pid):\(title.lowercased())"
            : "doc:\(kind.appTag):title:\(title.lowercased())"
        return DocumentIdentity(
            kind: kind,
            contextKey: key,
            displayName: title,
            isEphemeral: isUnsaved,
            rawDocumentID: nil,
            bundleIdentifier: bundleIdentifier
        )
    }

    public static func cleanNativeWindowTitle(_ rawTitle: String?) -> String? {
        stripTrailingSuffixes(rawTitle, suffixes: titleSuffixes)
    }

    private static func canonicalizeDocumentURI(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("file://") {
            if let url = URL(string: trimmed) { return "file://" + url.path.lowercased() }
            return (trimmed.removingPercentEncoding ?? trimmed).lowercased()
        }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() {
            return "\(scheme)://\(host)\(url.path.lowercased())"
        }
        return trimmed.lowercased()
    }
}

private func stripTrailingSuffixes(_ rawTitle: String?, suffixes: [String]) -> String? {
    guard var title = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
    var changed = true
    while changed {
        changed = false
        for suffix in suffixes where title.hasSuffix(suffix) {
            title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            changed = true
        }
    }
    return title.isEmpty ? nil : title
}
