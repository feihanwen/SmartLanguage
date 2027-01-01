import Foundation

public enum URLRuleMatcher {
    private static let internalBrowserPrefixes = [
        "chrome://", "edge://", "brave://", "vivaldi://", "opera://", "arc://",
        "about:", "safari-resource://", "chrome-extension://",
        "favorites://", "topsites://", "bookmarks://"
    ]

    private static let newTabURLs = [
        "about:blank", "about:newtab", "about:home", "about:startpage",
        "favorites://", "topsites://", "bookmarks://",
        "chrome://newtab", "chrome://new-tab-page", "chrome://new-tab-page-third-party",
        "chrome://startpage", "chrome://vivaldi-webui/startpage",
        "edge://newtab", "brave://newtab", "vivaldi://newtab", "opera://startpage", "arc://newtab"
    ]

    private struct UTF8Range {
        let start: Int
        let end: Int
        var count: Int { end - start }
        var isEmpty: Bool { end <= start }
    }

    private struct ParsedURL {
        let full: UTF8Range
        let schemeStripped: UTF8Range
        let host: UTF8Range
        let path: UTF8Range
        let hasQuery: Bool
        let query: UTF8Range
    }

    @inline(__always)
    private static func lowerASCII(_ byte: UInt8) -> UInt8 {
        (byte >= 65 && byte <= 90) ? (byte &+ 32) : byte
    }

    @inline(__always)
    private static func isTrimByte(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 9 || byte == 10 || byte == 13
    }

    @inline(__always)
    private static func trimRange(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> UTF8Range {
        var s = start
        var e = end
        while s < e && isTrimByte(buf[s]) { s &+= 1 }
        while e > s && isTrimByte(buf[e &- 1]) { e &-= 1 }
        return UTF8Range(start: s, end: e)
    }

    @inline(__always)
    private static func trimTrailingSlashes(_ buf: UnsafeBufferPointer<UInt8>, range: UTF8Range) -> UTF8Range {
        var e = range.end
        while e > range.start && buf[e &- 1] == 47 { e &-= 1 }
        return UTF8Range(start: range.start, end: e)
    }

    @inline(__always)
    private static func findByte(_ buf: UnsafeBufferPointer<UInt8>, range: UTF8Range, byte: UInt8) -> Int? {
        var i = range.start
        while i < range.end {
            if buf[i] == byte { return i }
            i &+= 1
        }
        return nil
    }

    @inline(__always)
    private static func findByte2(_ buf: UnsafeBufferPointer<UInt8>, range: UTF8Range, b1: UInt8, b2: UInt8) -> Int? {
        var i = range.start
        while i < range.end {
            let b = buf[i]
            if b == b1 || b == b2 { return i }
            i &+= 1
        }
        return nil
    }

    @inline(__always)
    private static func findByte3(_ buf: UnsafeBufferPointer<UInt8>, range: UTF8Range, b1: UInt8, b2: UInt8, b3: UInt8) -> Int? {
        var i = range.start
        while i < range.end {
            let b = buf[i]
            if b == b1 || b == b2 || b == b3 { return i }
            i &+= 1
        }
        return nil
    }

    @inline(__always)
    private static func findSchemeEnd(_ buf: UnsafeBufferPointer<UInt8>, range: UTF8Range) -> Int? {
        var i = range.start
        let limit = range.end &- 2
        while i < limit {
            if buf[i] == 58 && buf[i &+ 1] == 47 && buf[i &+ 2] == 47 {
                return i &+ 3
            }
            i &+= 1
        }
        return nil
    }

    @inline(__always)
    private static func stripWWW(_ buf: UnsafeBufferPointer<UInt8>, range: UTF8Range) -> UTF8Range {
        if range.count > 4
            && lowerASCII(buf[range.start]) == 119
            && lowerASCII(buf[range.start &+ 1]) == 119
            && lowerASCII(buf[range.start &+ 2]) == 119
            && buf[range.start &+ 3] == 46 {
            return UTF8Range(start: range.start &+ 4, end: range.end)
        }
        return range
    }

    @inline(__always)
    private static func bytesEqualCI(_ a: UnsafeBufferPointer<UInt8>, _ ar: UTF8Range, _ b: UnsafeBufferPointer<UInt8>, _ br: UTF8Range) -> Bool {
        let len = ar.count
        guard len == br.count else { return false }
        var i = 0
        while i < len {
            if lowerASCII(a[ar.start &+ i]) != lowerASCII(b[br.start &+ i]) { return false }
            i &+= 1
        }
        return true
    }

    @inline(__always)
    private static func bytesHasPrefixCI(_ a: UnsafeBufferPointer<UInt8>, _ ar: UTF8Range, _ b: UnsafeBufferPointer<UInt8>, _ br: UTF8Range) -> Bool {
        let len = br.count
        guard ar.count >= len else { return false }
        var i = 0
        while i < len {
            if lowerASCII(a[ar.start &+ i]) != lowerASCII(b[br.start &+ i]) { return false }
            i &+= 1
        }
        return true
    }

    @inline(__always)
    private static func bytesHasPrefixCI(_ a: UnsafeBufferPointer<UInt8>, _ ar: UTF8Range, _ literal: String) -> Bool {
        var matched = false
        var s = literal
        s.withUTF8 { lb in
            matched = bytesHasPrefixCI(a, ar, lb, UTF8Range(start: 0, end: lb.count))
        }
        return matched
    }

    @inline(__always)
    private static func bytesHasSuffixCI(_ a: UnsafeBufferPointer<UInt8>, _ ar: UTF8Range, _ b: UnsafeBufferPointer<UInt8>, _ br: UTF8Range) -> Bool {
        let len = br.count
        guard ar.count >= len else { return false }
        let offset = ar.end &- len
        var i = 0
        while i < len {
            if lowerASCII(a[offset &+ i]) != lowerASCII(b[br.start &+ i]) { return false }
            i &+= 1
        }
        return true
    }

    @inline(__always)
    private static func bytesContainsCI(_ a: UnsafeBufferPointer<UInt8>, _ ar: UTF8Range, _ b: UnsafeBufferPointer<UInt8>, _ br: UTF8Range) -> Bool {
        let nLen = br.count
        guard nLen > 0 else { return true }
        guard ar.count >= nLen else { return false }
        let first = lowerASCII(b[br.start])
        let maxStart = ar.end &- nLen
        var i = ar.start
        while i <= maxStart {
            if lowerASCII(a[i]) == first {
                var j = 1
                while j < nLen && lowerASCII(a[i &+ j]) == lowerASCII(b[br.start &+ j]) {
                    j &+= 1
                }
                if j == nLen { return true }
            }
            i &+= 1
        }
        return false
    }

    @inline(__always)
    private static func isAllASCII(_ buf: UnsafeBufferPointer<UInt8>, _ r: UTF8Range) -> Bool {
        var i = r.start
        while i < r.end {
            if buf[i] >= 0x80 { return false }
            i &+= 1
        }
        return true
    }

    private static func parseURL(_ buf: UnsafeBufferPointer<UInt8>) -> ParsedURL? {
        let full = trimRange(buf, start: 0, end: buf.count)
        guard !full.isEmpty else { return nil }

        let bodyStart: Int
        if let schemeEnd = findSchemeEnd(buf, range: full) {
            // Reject empty scheme or whitespace inside scheme.
            guard schemeEnd - 3 > full.start else { return nil }
            bodyStart = schemeEnd
        } else {
            bodyStart = full.start
        }
        let schemeStrippedFull = UTF8Range(start: bodyStart, end: full.end)
        guard !schemeStrippedFull.isEmpty else { return nil }

        let authorityEnd = findByte3(buf, range: schemeStrippedFull, b1: 47, b2: 63, b3: 35) ?? full.end
        var authority = UTF8Range(start: bodyStart, end: authorityEnd)
        if let atIdx = findByte(buf, range: authority, byte: 64) {
            authority = UTF8Range(start: atIdx &+ 1, end: authority.end)
        }

        let hostEnd: Int
        if !authority.isEmpty && buf[authority.start] == 91 {
            hostEnd = findByte(buf, range: authority, byte: 93).map { $0 &+ 1 } ?? authority.end
        } else {
            hostEnd = findByte(buf, range: authority, byte: 58) ?? authority.end
        }
        let host = UTF8Range(start: authority.start, end: hostEnd)
        guard !host.isEmpty else { return nil }

        let pathStart = authorityEnd
        let pathEnd: Int
        let queryStart: Int
        let queryEnd: Int
        var hasQuery = false

        if pathStart < full.end && buf[pathStart] == 47 {
            let afterPath = findByte2(buf, range: UTF8Range(start: pathStart, end: full.end), b1: 63, b2: 35) ?? full.end
            pathEnd = afterPath
            if afterPath < full.end && buf[afterPath] == 63 {
                hasQuery = true
                queryStart = afterPath &+ 1
                queryEnd = findByte(buf, range: UTF8Range(start: queryStart, end: full.end), byte: 35) ?? full.end
            } else {
                queryStart = afterPath
                queryEnd = afterPath
            }
        } else {
            pathEnd = pathStart
            if pathStart < full.end && buf[pathStart] == 63 {
                hasQuery = true
                queryStart = pathStart &+ 1
                queryEnd = findByte(buf, range: UTF8Range(start: queryStart, end: full.end), byte: 35) ?? full.end
            } else {
                queryStart = pathStart
                queryEnd = pathStart
            }
        }

        let schemeStrippedEnd = hasQuery ? queryEnd : pathEnd
        return ParsedURL(
            full: full,
            schemeStripped: UTF8Range(start: bodyStart, end: schemeStrippedEnd),
            host: host,
            path: UTF8Range(start: pathStart, end: pathEnd),
            hasQuery: hasQuery,
            query: UTF8Range(start: queryStart, end: queryEnd)
        )
    }

    private static func normalizeDomainPattern(
        _ buf: UnsafeBufferPointer<UInt8>,
        range: UTF8Range
    ) -> (host: UTF8Range, path: UTF8Range) {
        var r = range
        if let schemeEnd = findSchemeEnd(buf, range: r) {
            r = UTF8Range(start: schemeEnd, end: r.end)
        }
        if r.count >= 2 && buf[r.start] == 42 && buf[r.start &+ 1] == 46 {
            r = UTF8Range(start: r.start &+ 2, end: r.end)
        }
        if let cutoff = findByte2(buf, range: r, b1: 63, b2: 35) {
            r = UTF8Range(start: r.start, end: cutoff)
        }

        var host: UTF8Range
        let path: UTF8Range
        if let slash = findByte(buf, range: r, byte: 47) {
            host = UTF8Range(start: r.start, end: slash)
            path = trimTrailingSlashes(buf, range: UTF8Range(start: slash, end: r.end))
        } else {
            host = r
            path = UTF8Range(start: r.end, end: r.end)
        }
        if let colon = findByte(buf, range: host, byte: 58) {
            host = UTF8Range(start: host.start, end: colon)
        }
        return (stripWWW(buf, range: host), path)
    }

    @inline(__always)
    private static func hostMatchesDomain(
        _ targetBuf: UnsafeBufferPointer<UInt8>,
        _ targetHost: UTF8Range,
        _ patBuf: UnsafeBufferPointer<UInt8>,
        _ patHost: UTF8Range
    ) -> (matched: Bool, exact: Bool) {
        if targetHost.count == patHost.count {
            let eq = bytesEqualCI(targetBuf, targetHost, patBuf, patHost)
            return (eq, eq)
        }
        if targetHost.count > patHost.count
            && targetBuf[targetHost.end &- patHost.count &- 1] == 46
            && bytesHasSuffixCI(targetBuf, targetHost, patBuf, patHost) {
            return (true, false)
        }
        return (false, false)
    }

    public static func isInternalBrowserURL(_ urlString: String) -> Bool {
        var copy = urlString
        return copy.withUTF8 { buf in
            let r = trimRange(buf, start: 0, end: buf.count)
            guard !r.isEmpty else { return false }
            return internalBrowserPrefixes.contains { bytesHasPrefixCI(buf, r, $0) }
        }
    }

    public static func isBrowserNewTabURL(_ urlString: String?) -> Bool {
        guard var copy = urlString else { return true }
        return copy.withUTF8 { buf in
            var r = trimRange(buf, start: 0, end: buf.count)
            if r.isEmpty { return true }
            if let cutoff = findByte2(buf, range: r, b1: 63, b2: 35) {
                r = UTF8Range(start: r.start, end: cutoff)
            }
            r = trimTrailingSlashes(buf, range: r)
            if r.isEmpty { return true }

            for candidate in newTabURLs {
                var cand = candidate
                let matched = cand.withUTF8 { cb -> Bool in
                    let cr = UTF8Range(start: 0, end: cb.count)
                    if cr.count >= 3 && cb[cr.end &- 3] == 58 && cb[cr.end &- 2] == 47 && cb[cr.end &- 1] == 47 {
                        let trimmedCand = trimTrailingSlashes(cb, range: cr)
                        return bytesHasPrefixCI(buf, r, cb, cr) || bytesEqualCI(buf, r, cb, trimmedCand)
                    }
                    let trimmedCand = trimTrailingSlashes(cb, range: cr)
                    if bytesEqualCI(buf, r, cb, trimmedCand) { return true }
                    return r.count > trimmedCand.count
                        && buf[r.start &+ trimmedCand.count] == 47
                        && bytesHasPrefixCI(buf, r, cb, trimmedCand)
                }
                if matched { return true }
            }
            return false
        }
    }

    public static func extractHost(from urlString: String) -> String? {
        var copy = urlString
        return copy.withUTF8 { buf in
            guard let parsed = parseURL(buf), !parsed.host.isEmpty else { return nil }
            let clean = stripWWW(buf, range: parsed.host)
            guard !clean.isEmpty else { return nil }
            let slice = UnsafeBufferPointer(rebasing: buf[clean.start..<clean.end])
            let raw = String(decoding: slice, as: UTF8.self)
            return raw.lowercased()
        }
    }

    public static func match(urlString: String, rules: [URLRule]) -> URLRule? {
        guard !rules.isEmpty else { return nil }
        var copy = urlString
        return copy.withUTF8 { targetBuf in
            guard let parsed = parseURL(targetBuf) else { return nil }
            let targetASCII = isAllASCII(targetBuf, parsed.full)

            var bestRule: URLRule?
            var bestScore = Int.min

            for rule in rules where rule.isEnabled {
                var pattern = rule.pattern
                let score: Int? = pattern.withUTF8 { patBuf in
                    let patRange = trimRange(patBuf, start: 0, end: patBuf.count)
                    guard !patRange.isEmpty else { return nil }

                    switch rule.matchMode {
                    case .domain:
                        let norm = normalizeDomainPattern(patBuf, range: patRange)
                        guard !norm.host.isEmpty else { return nil }

                        let hm = hostMatchesDomain(targetBuf, parsed.host, patBuf, norm.host)
                        if !hm.matched {
                            if targetASCII && isAllASCII(patBuf, norm.host) { return nil }
                            let th = String(decoding: targetBuf[parsed.host.start..<parsed.host.end], as: UTF8.self).lowercased()
                            let ph = String(decoding: patBuf[norm.host.start..<norm.host.end], as: UTF8.self).lowercased()
                            guard th == ph || th.hasSuffix("." + ph) else { return nil }
                        }

                        if !norm.path.isEmpty {
                            let targetPath = parsed.path
                            let pathMatches: Bool
                            if bytesEqualCI(targetBuf, targetPath, patBuf, norm.path) {
                                pathMatches = true
                            } else if bytesHasPrefixCI(targetBuf, targetPath, patBuf, norm.path)
                                && (patBuf[norm.path.end &- 1] == 47 || (targetPath.count > norm.path.count && targetBuf[targetPath.start &+ norm.path.count] == 47)) {
                                pathMatches = true
                            } else if !targetASCII || !isAllASCII(patBuf, norm.path) {
                                let tp = String(decoding: targetBuf[targetPath.start..<targetPath.end], as: UTF8.self).lowercased()
                                let pp = String(decoding: patBuf[norm.path.start..<norm.path.end], as: UTF8.self).lowercased()
                                pathMatches = tp == pp || tp.hasPrefix(pp.hasSuffix("/") ? pp : pp + "/")
                            } else {
                                pathMatches = false
                            }
                            guard pathMatches else { return nil }
                            return 30_000 + norm.host.count * 10 + norm.path.count
                        }

                        let exactBoost = (parsed.host.count == norm.host.count) ? 5 : 0
                        return 20_000 + norm.host.count * 10 + exactBoost

                    case .prefix:
                        let strippedRange: UTF8Range
                        if let schemeEnd = findSchemeEnd(patBuf, range: patRange) {
                            strippedRange = UTF8Range(start: schemeEnd, end: patRange.end)
                        } else {
                            strippedRange = patRange
                        }
                        if targetASCII && isAllASCII(patBuf, patRange) {
                            let matchesFull = bytesHasPrefixCI(targetBuf, parsed.full, patBuf, patRange)
                            let matchesStripped: Bool
                            if !strippedRange.isEmpty {
                                // Match stripped URL against target host + path (+ query when present).
                                if bytesHasPrefixCI(targetBuf, parsed.schemeStripped, patBuf, strippedRange) {
                                    matchesStripped = true
                                } else if !parsed.hasQuery && bytesHasPrefixCI(targetBuf, UTF8Range(start: parsed.host.start, end: parsed.path.end), patBuf, strippedRange) {
                                    matchesStripped = true
                                } else {
                                    // Handle port between host and path when pattern omits port.
                                    let hostLen = parsed.host.count
                                    if strippedRange.count >= hostLen
                                        && bytesHasPrefixCI(targetBuf, parsed.host, patBuf, UTF8Range(start: strippedRange.start, end: strippedRange.start &+ hostLen)) {
                                        let restPat = UTF8Range(start: strippedRange.start &+ hostLen, end: strippedRange.end)
                                        let restTarget = UTF8Range(start: parsed.path.start, end: parsed.hasQuery ? parsed.query.end : parsed.path.end)
                                        matchesStripped = bytesHasPrefixCI(targetBuf, restTarget, patBuf, restPat)
                                    } else {
                                        matchesStripped = false
                                    }
                                }
                            } else {
                                matchesStripped = false
                            }
                            guard matchesFull || matchesStripped else { return nil }
                            return 10_000 + strippedRange.count
                        } else {
                            let fullLower = String(decoding: targetBuf[parsed.full.start..<parsed.full.end], as: UTF8.self).lowercased()
                            let patLower = String(decoding: patBuf[patRange.start..<patRange.end], as: UTF8.self).lowercased()
                            let hostLower = String(decoding: targetBuf[parsed.host.start..<parsed.host.end], as: UTF8.self).lowercased()
                            let pathLower = String(decoding: targetBuf[parsed.path.start..<parsed.path.end], as: UTF8.self).lowercased()
                            let querySuffix = parsed.hasQuery
                                ? "?" + String(decoding: targetBuf[parsed.query.start..<parsed.query.end], as: UTF8.self).lowercased()
                                : ""
                            let strippedTarget = hostLower + pathLower + querySuffix
                            let strippedPat = String(decoding: patBuf[strippedRange.start..<strippedRange.end], as: UTF8.self).lowercased()
                            guard fullLower.hasPrefix(patLower) || (!strippedPat.isEmpty && strippedTarget.hasPrefix(strippedPat)) else {
                                return nil
                            }
                            return 10_000 + strippedPat.count
                        }

                    case .contains:
                        if targetASCII && isAllASCII(patBuf, patRange) {
                            guard bytesContainsCI(targetBuf, parsed.full, patBuf, patRange) else { return nil }
                            return patRange.count
                        }
                        let fullLower = String(decoding: targetBuf[parsed.full.start..<parsed.full.end], as: UTF8.self).lowercased()
                        let patLower = String(decoding: patBuf[patRange.start..<patRange.end], as: UTF8.self).lowercased()
                        guard fullLower.contains(patLower) else { return nil }
                        return patLower.count
                    }
                }

                if let score, score > bestScore {
                    bestScore = score
                    bestRule = rule
                }
            }

            return bestRule
        }
    }

    static func makeURLComponents(from raw: String) -> URLComponents? {
        let candidate = raw.contains("://") ? raw : "https://\(raw)"
        return URLComponents(string: candidate)
    }

    static func stripLeadingWWW(_ host: String) -> String {
        if host.hasPrefix("www.") && host.count > 4 {
            return String(host.dropFirst(4))
        }
        return host
    }
}
