// Matches browser URLs against user website rules (domain, prefix, or contains).
import Foundation

public enum URLRuleMatcher {
    private static let internalBrowserPrefixes: [String] = [
        "chrome://",
        "edge://",
        "brave://",
        "vivaldi://",
        "opera://",
        "arc://",
        "about:",
        "safari-resource://",
        "chrome-extension://",
        "favorites://",
        "topsites://",
        "bookmarks://"
    ]

    private static let newTabExactOrPrefixURLs: [String] = [
        "about:blank",
        "about:newtab",
        "about:home",
        "about:startpage",
        "favorites://",
        "topsites://",
        "bookmarks://",
        "chrome://newtab",
        "chrome://new-tab-page",
        "chrome://new-tab-page-third-party",
        "chrome://startpage",
        "chrome://vivaldi-webui/startpage",
        "edge://newtab",
        "brave://newtab",
        "vivaldi://newtab",
        "opera://startpage",
        "arc://newtab"
    ]

    private struct ParsedURL {
        let fullLowercased: String
        let schemeStripped: String
        let host: String
        let path: String
    }

    /// Returns `true` for internal browser pages (settings, extensions, new tab, etc.)
    /// that should never create ephemeral domain memory or trigger UI language detection.
    public static func isInternalBrowserURL(_ urlString: String) -> Bool {
        let lower = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return internalBrowserPrefixes.contains { lower.hasPrefix($0) }
    }

    /// Returns `true` when the URL represents a brand-new empty/start/new-tab page.
    public static func isBrowserNewTabURL(_ urlString: String?) -> Bool {
        guard let urlString else { return true }
        var normalized = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty { return true }

        // Strip query string and fragment before checking new-tab URLs
        if let cutoff = normalized.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            normalized = String(normalized[..<cutoff])
        }
        normalized = normalized.trimmingTrailingSlashes()
        if normalized.isEmpty { return true }

        for candidate in newTabExactOrPrefixURLs {
            let trimmedCandidate = candidate.trimmingTrailingSlashes()
            if candidate.hasSuffix("://") {
                // Scheme-only entries like favorites:// or topsites://
                if normalized.hasPrefix(candidate) || normalized == trimmedCandidate {
                    return true
                }
            } else if normalized == trimmedCandidate || normalized.hasPrefix(trimmedCandidate + "/") {
                return true
            }
        }
        return false
    }

    /// Extracts a clean display domain (without scheme, port, path, or leading `www.`).
    public static func extractHost(from urlString: String) -> String? {
        guard let parsed = parse(urlString), !parsed.host.isEmpty else {
            return nil
        }
        if parsed.host.hasPrefix("www.") && parsed.host.count > 4 {
            return String(parsed.host.dropFirst(4))
        }
        return parsed.host
    }

    /// Matches the most specific enabled URL rule against the provided URL string.
    public static func match(urlString: String, rules: [URLRule]) -> URLRule? {
        guard let parsed = parse(urlString) else {
            return nil
        }

        var bestRule: URLRule?
        var bestScore = Int.min

        for rule in rules where rule.isEnabled {
            let trimmed = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            guard let score = specificityScore(for: rule, pattern: trimmed, target: parsed) else {
                continue
            }
            if score > bestScore {
                bestScore = score
                bestRule = rule
            }
        }

        return bestRule
    }

    private static func specificityScore(for rule: URLRule, pattern: String, target: ParsedURL) -> Int? {
        switch rule.matchMode {
        case .domain:
            let normalized = normalizeDomainPattern(pattern)
            guard !normalized.host.isEmpty else { return nil }

            let hostMatches = (target.host == normalized.host) || target.host.hasSuffix("." + normalized.host)
            guard hostMatches else { return nil }

            if let pathPrefix = normalized.pathPrefix, !pathPrefix.isEmpty {
                let targetPath = target.path
                let pathMatches = targetPath == pathPrefix
                    || targetPath.hasPrefix(pathPrefix.hasSuffix("/") ? pathPrefix : pathPrefix + "/")
                guard pathMatches else { return nil }
                // Domain + path has highest specificity
                return 30_000 + normalized.host.count * 10 + pathPrefix.count
            }

            // Domain match: exact host gets a tiny boost over wildcard/parent match
            let exactBoost = (target.host == normalized.host) ? 5 : 0
            return 20_000 + normalized.host.count * 10 + exactBoost

        case .prefix:
            let lowerPattern = pattern.lowercased()
            let strippedPattern = stripScheme(lowerPattern)
            let matchesFull = target.fullLowercased.hasPrefix(lowerPattern)
            let matchesStripped = !strippedPattern.isEmpty && target.schemeStripped.hasPrefix(strippedPattern)
            guard matchesFull || matchesStripped else { return nil }
            return 10_000 + strippedPattern.count

        case .contains:
            let lowerPattern = pattern.lowercased()
            guard target.fullLowercased.contains(lowerPattern) else { return nil }
            return lowerPattern.count
        }
    }

    private static func parse(_ raw: String) -> ParsedURL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let candidate: String
        if trimmed.contains("://") {
            candidate = trimmed
        } else {
            candidate = "https://\(trimmed)"
        }

        guard let components = URLComponents(string: candidate),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }

        let normalizedPath = components.path.lowercased()
        let fullLowercased = trimmed.lowercased()
        let schemeStripped = "\(host)\(normalizedPath)"
            + (components.query.map { "?\($0.lowercased())" } ?? "")

        return ParsedURL(
            fullLowercased: fullLowercased,
            schemeStripped: schemeStripped,
            host: host,
            path: normalizedPath
        )
    }

    private static func normalizeDomainPattern(_ raw: String) -> (host: String, pathPrefix: String?) {
        var value = stripScheme(raw.lowercased())

        // Support optional wildcard prefix like *.github.com
        if value.hasPrefix("*.") {
            value = String(value.dropFirst(2))
        }

        // Drop query/fragment
        if let queryIndex = value.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            value = String(value[..<queryIndex])
        }

        let hostPart: String
        var pathPart: String?
        if let slashIndex = value.firstIndex(of: "/") {
            hostPart = String(value[..<slashIndex])
            let rawPath = String(value[slashIndex...]).trimmingTrailingSlashes()
            pathPart = rawPath.isEmpty ? nil : rawPath
        } else {
            hostPart = value
            pathPart = nil
        }

        var cleanHost = hostPart
        if let colonIndex = cleanHost.firstIndex(of: ":") {
            cleanHost = String(cleanHost[..<colonIndex])
        }
        if cleanHost.hasPrefix("www.") && cleanHost.count > 4 {
            cleanHost = String(cleanHost.dropFirst(4))
        }

        return (cleanHost, pathPart)
    }

    private static func stripScheme(_ lowercased: String) -> String {
        if let range = lowercased.range(of: "://") {
            return String(lowercased[range.upperBound...])
        }
        return lowercased
    }
}

private extension String {
    func trimmingTrailingSlashes() -> String {
        var result = self
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}
