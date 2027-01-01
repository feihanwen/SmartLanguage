import Foundation
import os

public enum URLRuleMatcher {
    private static let internalBrowserPrefixBytes: [[UInt8]] = [
        "chrome://", "edge://", "brave://", "vivaldi://", "opera://", "arc://",
        "about:", "safari-resource://", "chrome-extension://",
        "favorites://", "topsites://", "bookmarks://"
    ].map { Array($0.utf8) }

    private struct NewTabEntry: Sendable {
        let bytes: [UInt8]
        let trimmedCount: Int
        let isSchemeOnly: Bool
    }

    private static let newTabEntries: [NewTabEntry] = [
        "about:blank", "about:newtab", "about:home", "about:startpage",
        "favorites://", "topsites://", "bookmarks://",
        "chrome://newtab", "chrome://new-tab-page", "chrome://new-tab-page-third-party",
        "chrome://startpage", "chrome://vivaldi-webui/startpage",
        "edge://newtab", "brave://newtab", "vivaldi://newtab", "opera://startpage", "arc://newtab"
    ].map { candidate in
        let b = Array(candidate.utf8)
        let n = b.count
        let isSchemeOnly = n >= 3 && b[n - 3] == 58 && b[n - 2] == 47 && b[n - 1] == 47
        var trimmed = n
        while trimmed > 0 && b[trimmed - 1] == 47 { trimmed -= 1 }
        return NewTabEntry(bytes: b, trimmedCount: trimmed, isSchemeOnly: isSchemeOnly)
    }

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

    private struct CompiledDomainRule: Sendable {
        let rule: URLRule
        let hostBytes: [UInt8]
        let pathBytes: [UInt8]
        let isASCII: Bool
        let baseScore: Int
        let exactBoost: Int
        let order: Int
        let hostLowerString: String
        let pathLowerString: String
    }

    private struct CompiledPrefixRule: Sendable {
        let rule: URLRule
        let patBytes: [UInt8]
        let strippedBytes: [UInt8]
        let isASCII: Bool
        let score: Int
        let order: Int
        let patLowerString: String
        let strippedLowerString: String
    }

    private struct CompiledContainsRule: Sendable {
        let rule: URLRule
        let patBytes: [UInt8]
        let firstByte: UInt8
        let isASCII: Bool
        let score: Int
        let order: Int
        let patLowerString: String
    }

    private struct CompiledURLRuleIndex: Sendable {
        let domainByHost: [UInt64: [CompiledDomainRule]]
        let nonASCIIDomainRules: [CompiledDomainRule]
        let prefixRules: [CompiledPrefixRule]
        let containsRules: [CompiledContainsRule]
        let maxPrefixScore: Int
        let maxContainsScore: Int
        let hasDomainRules: Bool

        static func build(from rules: [URLRule]) -> CompiledURLRuleIndex {
            var domainByHost: [UInt64: [CompiledDomainRule]] = [:]
            var nonASCIIDomainRules: [CompiledDomainRule] = []
            var prefixRules: [CompiledPrefixRule] = []
            var containsRules: [CompiledContainsRule] = []
            var hasDomain = false

            for (order, rule) in rules.enumerated() where rule.isEnabled {
                var pattern = rule.pattern
                pattern.withUTF8 { patBuf in
                    let patRange = trimRange(patBuf, start: 0, end: patBuf.count)
                    guard !patRange.isEmpty else { return }

                    switch rule.matchMode {
                    case .domain:
                        let norm = normalizeDomainPattern(patBuf, range: patRange)
                        guard !norm.host.isEmpty else { return }
                        let hostASCII = isAllASCII(patBuf, norm.host)
                        let pathASCII = norm.path.isEmpty || isAllASCII(patBuf, norm.path)
                        let isASCII = hostASCII && pathASCII
                        let hostBytes = lowercasedASCIIBytes(patBuf, norm.host)
                        let pathBytes = norm.path.isEmpty ? [] : lowercasedASCIIBytes(patBuf, norm.path)
                        let baseScore = norm.path.isEmpty
                            ? (20_000 + norm.host.count * 10)
                            : (30_000 + norm.host.count * 10 + norm.path.count)
                        let exactBoost = norm.path.isEmpty ? 5 : 0
                        let compiled = CompiledDomainRule(
                            rule: rule,
                            hostBytes: hostBytes,
                            pathBytes: pathBytes,
                            isASCII: isASCII,
                            baseScore: baseScore,
                            exactBoost: exactBoost,
                            order: order,
                            hostLowerString: hostASCII ? "" : String(decoding: patBuf[norm.host.start..<norm.host.end], as: UTF8.self).lowercased(),
                            pathLowerString: pathASCII ? "" : String(decoding: patBuf[norm.path.start..<norm.path.end], as: UTF8.self).lowercased()
                        )
                        hasDomain = true
                        if hostASCII {
                            let h = fnv1aRightToLeft(patBuf, start: norm.host.start, end: norm.host.end)
                            domainByHost[h, default: []].append(compiled)
                        } else {
                            nonASCIIDomainRules.append(compiled)
                        }

                    case .prefix:
                        let strippedRange: UTF8Range
                        if let schemeEnd = findSchemeEnd(patBuf, range: patRange) {
                            strippedRange = UTF8Range(start: schemeEnd, end: patRange.end)
                        } else {
                            strippedRange = patRange
                        }
                        let isASCII = isAllASCII(patBuf, patRange)
                        let patBytes = lowercasedASCIIBytes(patBuf, patRange)
                        let strippedBytes = strippedRange.isEmpty ? [] : lowercasedASCIIBytes(patBuf, strippedRange)
                        let patLower = isASCII ? "" : String(decoding: patBuf[patRange.start..<patRange.end], as: UTF8.self).lowercased()
                        let strippedLower = isASCII ? "" : String(decoding: patBuf[strippedRange.start..<strippedRange.end], as: UTF8.self).lowercased()
                        let score = 10_000 + (isASCII ? strippedRange.count : strippedLower.count)
                        prefixRules.append(CompiledPrefixRule(
                            rule: rule,
                            patBytes: patBytes,
                            strippedBytes: strippedBytes,
                            isASCII: isASCII,
                            score: score,
                            order: order,
                            patLowerString: patLower,
                            strippedLowerString: strippedLower
                        ))

                    case .contains:
                        let isASCII = isAllASCII(patBuf, patRange)
                        let patBytes = lowercasedASCIIBytes(patBuf, patRange)
                        let patLower = isASCII ? "" : String(decoding: patBuf[patRange.start..<patRange.end], as: UTF8.self).lowercased()
                        let score = isASCII ? patRange.count : patLower.count
                        containsRules.append(CompiledContainsRule(
                            rule: rule,
                            patBytes: patBytes,
                            firstByte: patBytes[0],
                            isASCII: isASCII,
                            score: score,
                            order: order,
                            patLowerString: patLower
                        ))
                    }
                }
            }

            prefixRules.sort { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
            containsRules.sort { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }

            return CompiledURLRuleIndex(
                domainByHost: domainByHost,
                nonASCIIDomainRules: nonASCIIDomainRules,
                prefixRules: prefixRules,
                containsRules: containsRules,
                maxPrefixScore: prefixRules.first?.score ?? Int.min,
                maxContainsScore: containsRules.first?.score ?? Int.min,
                hasDomainRules: hasDomain
            )
        }

        func match(targetBuf: UnsafeBufferPointer<UInt8>, parsed: ParsedURL, targetASCII: Bool) -> URLRule? {
            var bestRule: URLRule?
            var bestScore = Int.min
            var bestOrder = Int.max

            @inline(__always)
            func consider(score: Int, order: Int, rule: URLRule) {
                if score > bestScore || (score == bestScore && order < bestOrder) {
                    bestScore = score
                    bestOrder = order
                    bestRule = rule
                }
            }

            if hasDomainRules {
                if !domainByHost.isEmpty {
                    let hostStart = parsed.host.start
                    let hostEnd = parsed.host.end
                    var h: UInt64 = 0xcbf29ce484222325
                    var i = hostEnd
                    while i > hostStart {
                        i &-= 1
                        h ^= UInt64(lowerASCII(targetBuf[i]))
                        h &*= 0x100000001b3
                        let isExact = (i == hostStart)
                        if isExact || targetBuf[i &- 1] == 46 {
                            if let bucket = domainByHost[h] {
                                let suffixLen = hostEnd &- i
                                for cand in bucket {
                                    guard cand.hostBytes.count == suffixLen else { continue }
                                    guard bytesEqualPreLowered(targetBuf, start: i, pat: cand.hostBytes) else { continue }
                                    if !cand.pathBytes.isEmpty {
                                        guard domainPathMatches(targetBuf: targetBuf, targetPath: parsed.path, cand: cand, targetASCII: targetASCII) else {
                                            continue
                                        }
                                    }
                                    consider(score: cand.baseScore + (isExact ? cand.exactBoost : 0), order: cand.order, rule: cand.rule)
                                }
                            }
                        }
                    }
                }

                if !targetASCII && !nonASCIIDomainRules.isEmpty {
                    let targetHostLower = String(decoding: targetBuf[parsed.host.start..<parsed.host.end], as: UTF8.self).lowercased()
                    for cand in nonASCIIDomainRules {
                        let isExact = (targetHostLower == cand.hostLowerString)
                        guard isExact || targetHostLower.hasSuffix("." + cand.hostLowerString) else { continue }
                        if !cand.pathBytes.isEmpty {
                            guard domainPathMatches(targetBuf: targetBuf, targetPath: parsed.path, cand: cand, targetASCII: false) else {
                                continue
                            }
                        }
                        consider(score: cand.baseScore + (isExact ? cand.exactBoost : 0), order: cand.order, rule: cand.rule)
                    }
                }
            }

            if !prefixRules.isEmpty && maxPrefixScore >= bestScore {
                var lazyFullLower: String?
                var lazyStrippedTarget: String?
                for cand in prefixRules {
                    if cand.score < bestScore { break }
                    if cand.score == bestScore && cand.order >= bestOrder { continue }
                    let matched: Bool
                    if targetASCII && cand.isASCII {
                        matched = prefixMatchesASCII(targetBuf: targetBuf, parsed: parsed, cand: cand)
                    } else {
                        if lazyFullLower == nil {
                            lazyFullLower = String(decoding: targetBuf[parsed.full.start..<parsed.full.end], as: UTF8.self).lowercased()
                            let hostLower = String(decoding: targetBuf[parsed.host.start..<parsed.host.end], as: UTF8.self).lowercased()
                            let pathLower = String(decoding: targetBuf[parsed.path.start..<parsed.path.end], as: UTF8.self).lowercased()
                            let querySuffix = parsed.hasQuery
                                ? "?" + String(decoding: targetBuf[parsed.query.start..<parsed.query.end], as: UTF8.self).lowercased()
                                : ""
                            lazyStrippedTarget = hostLower + pathLower + querySuffix
                        }
                        let patLower = cand.isASCII ? String(decoding: cand.patBytes, as: UTF8.self) : cand.patLowerString
                        let strippedLower = cand.isASCII ? String(decoding: cand.strippedBytes, as: UTF8.self) : cand.strippedLowerString
                        matched = lazyFullLower!.hasPrefix(patLower) || (!strippedLower.isEmpty && lazyStrippedTarget!.hasPrefix(strippedLower))
                    }
                    if matched {
                        consider(score: cand.score, order: cand.order, rule: cand.rule)
                        break
                    }
                }
            }

            if !containsRules.isEmpty && maxContainsScore >= bestScore {
                var lazyFullLower: String?
                for cand in containsRules {
                    if cand.score < bestScore { break }
                    if cand.score == bestScore && cand.order >= bestOrder { continue }
                    let matched: Bool
                    if targetASCII && cand.isASCII {
                        matched = bytesContainsPreLowered(targetBuf, parsed.full, cand.patBytes, firstByte: cand.firstByte)
                    } else {
                        if lazyFullLower == nil {
                            lazyFullLower = String(decoding: targetBuf[parsed.full.start..<parsed.full.end], as: UTF8.self).lowercased()
                        }
                        let patLower = cand.isASCII ? String(decoding: cand.patBytes, as: UTF8.self) : cand.patLowerString
                        matched = lazyFullLower!.contains(patLower)
                    }
                    if matched {
                        consider(score: cand.score, order: cand.order, rule: cand.rule)
                        break
                    }
                }
            }

            return bestRule
        }

        @inline(__always)
        private func domainPathMatches(
            targetBuf: UnsafeBufferPointer<UInt8>,
            targetPath: UTF8Range,
            cand: CompiledDomainRule,
            targetASCII: Bool
        ) -> Bool {
            let patLen = cand.pathBytes.count
            if targetPath.count == patLen && bytesEqualPreLowered(targetBuf, start: targetPath.start, pat: cand.pathBytes) {
                return true
            }
            if targetPath.count >= patLen
                && bytesHasPrefixPreLowered(targetBuf, targetPath, cand.pathBytes)
                && (cand.pathBytes[patLen &- 1] == 47 || (targetPath.count > patLen && targetBuf[targetPath.start &+ patLen] == 47)) {
                return true
            }
            if !targetASCII || !cand.isASCII {
                let tp = String(decoding: targetBuf[targetPath.start..<targetPath.end], as: UTF8.self).lowercased()
                let pp = cand.pathLowerString.isEmpty ? String(decoding: cand.pathBytes, as: UTF8.self) : cand.pathLowerString
                return tp == pp || tp.hasPrefix(pp.hasSuffix("/") ? pp : pp + "/")
            }
            return false
        }

        @inline(__always)
        private func prefixMatchesASCII(
            targetBuf: UnsafeBufferPointer<UInt8>,
            parsed: ParsedURL,
            cand: CompiledPrefixRule
        ) -> Bool {
            if bytesHasPrefixPreLowered(targetBuf, parsed.full, cand.patBytes) {
                return true
            }
            guard !cand.strippedBytes.isEmpty else { return false }
            if bytesHasPrefixPreLowered(targetBuf, parsed.schemeStripped, cand.strippedBytes) {
                return true
            }
            if !parsed.hasQuery && bytesHasPrefixPreLowered(targetBuf, UTF8Range(start: parsed.host.start, end: parsed.path.end), cand.strippedBytes) {
                return true
            }
            let hostLen = parsed.host.count
            guard cand.strippedBytes.count >= hostLen else { return false }
            var i = 0
            while i < hostLen {
                if lowerASCII(targetBuf[parsed.host.start &+ i]) != cand.strippedBytes[i] { return false }
                i &+= 1
            }
            let restLen = cand.strippedBytes.count &- hostLen
            let restEnd = parsed.hasQuery ? parsed.query.end : parsed.path.end
            guard restEnd &- parsed.path.start >= restLen else { return false }
            var j = 0
            while j < restLen {
                if lowerASCII(targetBuf[parsed.path.start &+ j]) != cand.strippedBytes[hostLen &+ j] { return false }
                j &+= 1
            }
            return true
        }
    }

    private struct CacheEntry: Sendable {
        let snapshot: [URLRule]
        let baseAddr: UInt
        let count: Int
        let index: CompiledURLRuleIndex
    }

    private static let maxCachedIndexes = 8
    private static let indexCache = OSAllocatedUnfairLock<[CacheEntry]>(initialState: [])

    private static func compiledIndex(for rules: [URLRule]) -> CompiledURLRuleIndex {
        let identity = rules.withContiguousStorageIfAvailable { buf -> (UInt, Int) in
            (buf.baseAddress.map { UInt(bitPattern: $0) } ?? 0, buf.count)
        } ?? (0, rules.count)

        guard identity.0 != 0 else {
            return CompiledURLRuleIndex.build(from: rules)
        }

        if let hit = indexCache.withLock({ entries -> CompiledURLRuleIndex? in
            for i in 0..<entries.count {
                if entries[i].baseAddr == identity.0 && entries[i].count == identity.1 {
                    let entry = entries[i]
                    if i != 0 {
                        entries.remove(at: i)
                        entries.insert(entry, at: 0)
                    }
                    return entry.index
                }
            }
            return nil
        }) {
            return hit
        }

        let built = CompiledURLRuleIndex.build(from: rules)
        indexCache.withLock { entries in
            for i in 0..<entries.count {
                if entries[i].baseAddr == identity.0 && entries[i].count == identity.1 {
                    return
                }
            }
            entries.insert(CacheEntry(snapshot: rules, baseAddr: identity.0, count: identity.1, index: built), at: 0)
            if entries.count > maxCachedIndexes {
                entries.removeLast(entries.count - maxCachedIndexes)
            }
        }
        return built
    }

    @inline(__always)
    private static func lowerASCII(_ byte: UInt8) -> UInt8 {
        (byte >= 65 && byte <= 90) ? (byte &+ 32) : byte
    }

    @inline(__always)
    private static func couldStartSpecialBrowserURL(_ byte: UInt8) -> Bool {
        switch lowerASCII(byte) {
        case 97, 98, 99, 101, 102, 111, 115, 116, 118:
            return true
        default:
            return false
        }
    }

    @inline(__always)
    private static func fnv1aRightToLeft(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        var i = end
        while i > start {
            i &-= 1
            h ^= UInt64(lowerASCII(buf[i]))
            h &*= 0x100000001b3
        }
        return h
    }

    private static func lowercasedASCIIBytes(_ buf: UnsafeBufferPointer<UInt8>, _ range: UTF8Range) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: range.count)
        var i = 0
        while i < range.count {
            out[i] = lowerASCII(buf[range.start &+ i])
            i &+= 1
        }
        return out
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
    private static func bytesEqualPreLowered(_ buf: UnsafeBufferPointer<UInt8>, start: Int, pat: [UInt8]) -> Bool {
        var i = 0
        let len = pat.count
        while i < len {
            if lowerASCII(buf[start &+ i]) != pat[i] { return false }
            i &+= 1
        }
        return true
    }

    @inline(__always)
    private static func bytesHasPrefixPreLowered(_ buf: UnsafeBufferPointer<UInt8>, _ range: UTF8Range, _ pat: [UInt8]) -> Bool {
        let len = pat.count
        guard range.count >= len else { return false }
        var i = 0
        while i < len {
            if lowerASCII(buf[range.start &+ i]) != pat[i] { return false }
            i &+= 1
        }
        return true
    }

    @inline(__always)
    private static func bytesHasPrefixPreLowered(_ buf: UnsafeBufferPointer<UInt8>, _ range: UTF8Range, _ pat: [UInt8], count: Int) -> Bool {
        guard range.count >= count else { return false }
        var i = 0
        while i < count {
            if lowerASCII(buf[range.start &+ i]) != pat[i] { return false }
            i &+= 1
        }
        return true
    }

    @inline(__always)
    private static func bytesContainsPreLowered(_ buf: UnsafeBufferPointer<UInt8>, _ range: UTF8Range, _ pat: [UInt8], firstByte: UInt8) -> Bool {
        let nLen = pat.count
        guard nLen > 0 else { return true }
        guard range.count >= nLen else { return false }
        let maxStart = range.end &- nLen
        var i = range.start
        while i <= maxStart {
            if lowerASCII(buf[i]) == firstByte {
                var j = 1
                while j < nLen && lowerASCII(buf[i &+ j]) == pat[j] {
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

    public static func isInternalBrowserURL(_ urlString: String) -> Bool {
        var copy = urlString
        return copy.withUTF8 { buf in
            let r = trimRange(buf, start: 0, end: buf.count)
            guard !r.isEmpty, couldStartSpecialBrowserURL(buf[r.start]) else { return false }
            for prefix in internalBrowserPrefixBytes {
                if bytesHasPrefixPreLowered(buf, r, prefix) { return true }
            }
            return false
        }
    }

    public static func isBrowserNewTabURL(_ urlString: String?) -> Bool {
        guard var copy = urlString else { return true }
        return copy.withUTF8 { buf in
            var r = trimRange(buf, start: 0, end: buf.count)
            if r.isEmpty { return true }
            guard couldStartSpecialBrowserURL(buf[r.start]) else { return false }
            if let cutoff = findByte2(buf, range: r, b1: 63, b2: 35) {
                r = UTF8Range(start: r.start, end: cutoff)
            }
            r = trimTrailingSlashes(buf, range: r)
            if r.isEmpty { return true }

            for entry in newTabEntries {
                if entry.isSchemeOnly {
                    if bytesHasPrefixPreLowered(buf, r, entry.bytes)
                        || (r.count == entry.trimmedCount && bytesHasPrefixPreLowered(buf, r, entry.bytes, count: entry.trimmedCount)) {
                        return true
                    }
                } else {
                    if r.count == entry.trimmedCount && bytesHasPrefixPreLowered(buf, r, entry.bytes, count: entry.trimmedCount) {
                        return true
                    }
                    if r.count > entry.trimmedCount
                        && buf[r.start &+ entry.trimmedCount] == 47
                        && bytesHasPrefixPreLowered(buf, r, entry.bytes, count: entry.trimmedCount) {
                        return true
                    }
                }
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
            var alreadyLowerASCII = true
            var i = clean.start
            while i < clean.end {
                let b = buf[i]
                if b >= 0x80 || (b >= 65 && b <= 90) {
                    alreadyLowerASCII = false
                    break
                }
                i &+= 1
            }
            let raw = String(decoding: buf[clean.start..<clean.end], as: UTF8.self)
            return alreadyLowerASCII ? raw : raw.lowercased()
        }
    }

    public static func match(urlString: String, rules: [URLRule]) -> URLRule? {
        guard !rules.isEmpty else { return nil }
        let index = compiledIndex(for: rules)
        var copy = urlString
        return copy.withUTF8 { targetBuf in
            guard let parsed = parseURL(targetBuf) else { return nil }
            let targetASCII = isAllASCII(targetBuf, parsed.full)
            return index.match(targetBuf: targetBuf, parsed: parsed, targetASCII: targetASCII)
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
