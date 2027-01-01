import AppKit
import ApplicationServices
import Carbon
import Foundation
import LangFlowCore

public enum ExtractionSource: String, Sendable {
    case wordAppleScript, powerPointAppleScript, browserJavaScript, browserAXFallback
}

public struct ExtractedDocumentSample: Sendable {
    public let text: String
    public let isTitleOnly: Bool
    public let source: ExtractionSource
    public let browserJSBlocked: Bool

    public init(text: String, isTitleOnly: Bool, source: ExtractionSource, browserJSBlocked: Bool = false) {
        self.text = text
        self.isTitleOnly = isTitleOnly
        self.source = source
        self.browserJSBlocked = browserJSBlocked
    }
}

private final class CompiledDocumentScriptRunner: @unchecked Sendable {
    private let runner = AppleScriptRunner(
        queueLabel: "com.langflow.doc-applescript",
        qos: .utility,
        errorDomain: "LangFlow.DocumentScript"
    )

    func fetchWordSample() async -> Result<String, Error> {
        await runner.runCachedString(key: "word-range", source: Self.wordRangeScript)
    }

    func fetchWordParagraphsFallback() async -> Result<String, Error> {
        await runner.runCachedString(key: "word-paragraphs", source: Self.wordParagraphsScript)
    }

    func fetchPowerPointSample() async -> Result<String, Error> {
        await runner.runCachedString(key: "ppt", source: Self.powerPointScript)
    }

    func executeBrowserJavaScript(_ js: String, browser: SupportedBrowser) async -> Result<String, Error> {
        let escaped = js.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        let cmd = browser.scriptKind == .safari
            ? "do JavaScript \"\(escaped)\" in current tab of front window"
            : "execute active tab of front window javascript \"\(escaped)\""
        return await runner.runUncachedString(source: "tell application id \"\(browser.bundleIdentifier)\"\nif (count of windows) > 0 then\nreturn \(cmd)\nend if\nend tell\nreturn \"\"")
    }

    private static let wordRangeScript = """
    tell application id "com.microsoft.Word"
        if (count of documents) > 0 then
            set docRef to active document
            try
                set endPos to end of text object of docRef
                if endPos > 4000 then set endPos to 4000
                if endPos > 0 then
                    return content of (create range docRef start 0 end endPos)
                end if
            end try
        end if
    end tell
    return ""
    """

    private static let wordParagraphsScript = """
    tell application id "com.microsoft.Word"
        if (count of documents) > 0 then
            set docRef to active document
            set outText to ""
            try
                set pCount to count of paragraphs of docRef
                if pCount > 40 then set pCount to 40
                repeat with i from 1 to pCount
                    try
                        set t to content of text object of paragraph i of docRef
                        if t is not missing value then set outText to outText & t & linefeed
                    end try
                    if (length of outText) > 3500 then exit repeat
                end repeat
            end try
            return outText
        end if
    end tell
    return ""
    """

    private static let powerPointScript = """
    tell application id "com.microsoft.Powerpoint"
        if (count of presentations) > 0 then
            set pres to active presentation
            set outText to ""
            try
                set sCount to count of slides of pres
                if sCount > 15 then set sCount to 15
                repeat with i from 1 to sCount
                    try
                        repeat with sh in shapes of (slide i of pres)
                            try
                                if has text frame of sh then
                                    set tf to text frame of sh
                                    if has text of tf then
                                        set t to content of text range of tf
                                        if t is not missing value then set outText to outText & t & linefeed
                                    end if
                                end if
                            end try
                            if (length of outText) > 3500 then exit repeat
                        end repeat
                    end try
                    if (length of outText) > 3500 then exit repeat
                end repeat
            end try
            return outText
        end if
    end tell
    return ""
    """
}

@MainActor
public final class DocumentContentExtractor {
    nonisolated private static let axQueue = DispatchQueue(label: "com.langflow.docextract.ax", qos: .utility)
    private let scriptRunner = CompiledDocumentScriptRunner()

    nonisolated private static let googleDocsUIChrome: Set<String> = [
        "file", "edit", "view", "insert", "format", "tools", "extensions", "help",
        "share", "editing", "suggesting", "viewing", "comments", "outline", "tabs",
        "google docs", "google slides", "google sheets", "star", "move", "see document status",
        "last edit", "normal text", "arial", "calibri", "times new roman",
        "文件", "编辑", "查看", "插入", "格式", "工具", "扩展程序", "帮助",
        "共享", "正在编辑", "建议", "查看模式", "评论", "大纲", "标签页",
        "google 文档", "google 幻灯片", "google 表格", "正文", "标题"
    ]
    nonisolated private static let webAreaSkipRoles: Set<String> = ["AXMenuBar", "AXMenu", "AXButton", "AXImage", "AXStaticText"]

    public init() {}

    public func hasAutomationPermissionSilently(bundleID: String) -> Bool {
        AutomationPermissionChecker.isAuthorizedSilently(bundleID: bundleID)
    }

    public func extractSample(identity: DocumentIdentity, browser: SupportedBrowser?, pid: pid_t) async -> ExtractedDocumentSample {
        switch identity.kind {
        case .microsoftWord:
            if case .success(let text) = await scriptRunner.fetchWordSample() {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return ExtractedDocumentSample(text: t, isTitleOnly: false, source: .wordAppleScript) }
            }
            if case .success(let fb) = await scriptRunner.fetchWordParagraphsFallback() {
                let t = fb.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return ExtractedDocumentSample(text: t, isTitleOnly: false, source: .wordAppleScript) }
            }
            return Self.makeOfficeFallback(title: identity.displayName, source: .wordAppleScript)

        case .microsoftPowerPoint:
            if case .success(let text) = await scriptRunner.fetchPowerPointSample() {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return ExtractedDocumentSample(text: t, isTitleOnly: false, source: .powerPointAppleScript) }
            }
            return Self.makeOfficeFallback(title: identity.displayName, source: .powerPointAppleScript)

        case .googleDocs:
            guard let browser else { return await extractBrowserAXFallback(pid: pid, fallbackTitle: identity.displayName) }
            return await extractGoogleSample(docID: identity.rawDocumentID, fallbackTitle: identity.displayName, browser: browser, pid: pid, step1JS: Self.googleDocsStep1JS, readyMin: 20, syncMin: 100, pollDelays: [260, 350])

        case .googleSlides:
            guard let browser else { return await extractBrowserAXFallback(pid: pid, fallbackTitle: identity.displayName) }
            return await extractGoogleSample(docID: identity.rawDocumentID, fallbackTitle: identity.displayName, browser: browser, pid: pid, step1JS: Self.googleSlidesStep1JS, readyMin: 40, syncMin: 40, pollDelays: [260])

        case .googleSheets:
            return ExtractedDocumentSample(text: "", isTitleOnly: true, source: .browserAXFallback)
        }
    }

    private static func makeOfficeFallback(title: String, source: ExtractionSource) -> ExtractedDocumentSample {
        ExtractedDocumentSample(text: isMeaningfulTitle(title) ? title : "", isTitleOnly: isMeaningfulTitle(title), source: source)
    }

    private func extractGoogleSample(
        docID: String?,
        fallbackTitle: String,
        browser: SupportedBrowser,
        pid: pid_t,
        step1JS: (String) -> String,
        readyMin: Int,
        syncMin: Int,
        pollDelays: [Int]
    ) async -> ExtractedDocumentSample {
        guard let docID, !docID.isEmpty else {
            return await extractBrowserAXFallback(pid: pid, fallbackTitle: fallbackTitle)
        }
        switch await scriptRunner.executeBrowserJavaScript(step1JS(docID), browser: browser) {
        case .success(let raw):
            if let parsed = Self.parseJSResult(raw) {
                if (parsed.ready && parsed.text.count >= readyMin) || parsed.text.count >= syncMin {
                    return ExtractedDocumentSample(text: parsed.text, isTitleOnly: false, source: .browserJavaScript)
                }
                if parsed.fetchStarted {
                    let pollJS = "(function(){var c=window.__lfDocSample;if(c&&c.id==='\(Self.sanitizeDocID(docID))'&&c.done){return 'READY|'+(c.text||'').slice(0,4000);}return 'FETCHING|';})()"
                    for delayMs in pollDelays {
                        try? await Task.sleep(for: .milliseconds(delayMs))
                        if case .success(let pollRaw) = await scriptRunner.executeBrowserJavaScript(pollJS, browser: browser),
                           let polled = Self.parseJSResult(pollRaw), !polled.text.isEmpty {
                            return ExtractedDocumentSample(text: polled.text, isTitleOnly: false, source: .browserJavaScript)
                        }
                    }
                }
                if !parsed.text.isEmpty {
                    return ExtractedDocumentSample(text: parsed.text, isTitleOnly: parsed.text.count < 40, source: .browserJavaScript)
                }
            }
            return await extractBrowserAXFallback(pid: pid, fallbackTitle: fallbackTitle)
        case .failure(let error):
            return await extractBrowserAXFallback(pid: pid, fallbackTitle: fallbackTitle, jsBlocked: Self.isJavaScriptDisabledError(error))
        }
    }

    private func extractBrowserAXFallback(pid: pid_t, fallbackTitle: String, jsBlocked: Bool = false) async -> ExtractedDocumentSample {
        let trusted = AccessibilityTrust.isFullyTrusted()
        return await withCheckedContinuation { continuation in
            Self.axQueue.async {
                let deadline = CFAbsoluteTimeGetCurrent() + 0.25
                var collected: [String] = []
                var totalChars = 0

                if trusted {
                    let appEl = AXUIElementCreateApplication(pid)
                    AXUIElementSetMessagingTimeout(appEl, 0.10)
                    if let win = AXElementHelper.focusedOrMainWindow(of: appEl, timeout: 0.10) {
                        AXUIElementSetMessagingTimeout(win, 0.10)
                        if let webArea = AXTreeWalker.findWebArea(in: win, maxNodes: 50, maxDepth: 6, deadline: deadline, skipRoles: Self.webAreaSkipRoles, timeout: 0.10) {
                            Self.collectAXContentTexts(from: webArea, into: &collected, totalChars: &totalChars, deadline: deadline)
                        }
                    }
                }

                let body = collected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if body.count >= 25 {
                    continuation.resume(returning: ExtractedDocumentSample(text: body, isTitleOnly: false, source: .browserAXFallback, browserJSBlocked: jsBlocked))
                    return
                }
                let title = (trusted && CFAbsoluteTimeGetCurrent() < deadline)
                    ? (DocumentWindowMonitor.focusedWindowTitleSync(forPID: pid).flatMap(DocumentURLParser.cleanGoogleDocumentTitle) ?? fallbackTitle)
                    : fallbackTitle
                continuation.resume(returning: ExtractedDocumentSample(text: Self.isMeaningfulTitle(title) ? title : "", isTitleOnly: true, source: .browserAXFallback, browserJSBlocked: jsBlocked))
            }
        }
    }

    private static func parseJSResult(_ raw: String) -> (ready: Bool, fetchStarted: Bool, text: String)? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("READY|") { return (true, false, String(t.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)) }
        if t.hasPrefix("FETCHING|") { return (false, true, String(t.dropFirst(9)).trimmingCharacters(in: .whitespacesAndNewlines)) }
        return (false, false, t)
    }

    private static func googleDocsStep1JS(_ docID: String) -> String {
        let safeID = sanitizeDocID(docID)
        return "(function(){var id='\(safeID)';var c=window.__lfDocSample;if(c&&c.id===id&&c.done){return 'READY|'+(c.text||'').slice(0,4000);}var parts=[];var nodes=document.querySelectorAll('.navigation-item-content,.kix-paragraphrenderer,[role=\"textbox\"]');for(var i=0;i<nodes.length&&parts.join(' ').length<3500;i++){var t=(nodes[i].innerText||'').trim();if(t&&t.length>1)parts.push(t);}var syncText=parts.join('\\n').slice(0,3500);if(syncText.length>=120){return 'READY|'+syncText;}if(!c||c.id!==id){window.__lfDocSample={id:id,done:false,text:''};var m=location.pathname.match(/\\/document(\\/u\\/\\d+)?\\/d\\//);var prefix=m?m[0]:'/document/d/';fetch(prefix+id+'/export?format=txt',{credentials:'same-origin'}).then(function(r){return r.ok?r.text():'';}).then(function(txt){window.__lfDocSample={id:id,done:true,text:(txt||'').slice(0,4000)};}).catch(function(){window.__lfDocSample={id:id,done:true,text:''};});}return 'FETCHING|'+syncText;})()"
    }

    private static func googleSlidesStep1JS(_ docID: String) -> String {
        let safeID = sanitizeDocID(docID)
        return "(function(){var id='\(safeID)';var c=window.__lfDocSample;if(c&&c.id===id&&c.done&&c.text){return 'READY|'+c.text.slice(0,4000);}var parts=[];var els=document.querySelectorAll('svg text');for(var i=0;i<els.length&&parts.join(' ').length<3500;i++){var t=(els[i].textContent||'').trim();if(t)parts.push(t);}var syncText=parts.join('\\n').slice(0,3500);if(syncText.length>=40){return 'READY|'+syncText;}if(!c||c.id!==id){window.__lfDocSample={id:id,done:false,text:''};var m=location.pathname.match(/\\/presentation(\\/u\\/\\d+)?\\/d\\//);var prefix=m?m[0]:'/presentation/d/';fetch(prefix+id+'/export/txt',{credentials:'same-origin'}).then(function(r){return r.ok?r.text():'';}).then(function(txt){window.__lfDocSample={id:id,done:true,text:(txt||'').slice(0,4000)};}).catch(function(){window.__lfDocSample={id:id,done:true,text:''};});}return 'FETCHING|'+syncText;})()"
    }

    private static func sanitizeDocID(_ raw: String) -> String {
        raw.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private static func isJavaScriptDisabledError(_ error: Error) -> Bool {
        let ns = error as NSError
        let msg = ns.localizedDescription.lowercased()
        if msg.contains("javascript") && (msg.contains("apple events") || msg.contains("allow") || msg.contains("developer") || msg.contains("turned off")) { return true }
        if msg.contains("允许来自") || msg.contains("not authorized") || msg.contains("permission") { return true }
        return ns.code == 12 || ns.code == -1743
    }

    nonisolated private static func isMeaningfulTitle(_ title: String) -> Bool {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        let generic: Set<String> = ["untitled document", "untitled presentation", "untitled", "无标题文档", "无标题演示文稿", "未命名文档", "未命名", "google doc", "google slides", "word document", "powerpoint"]
        if generic.contains(lower) { return false }
        return lower.range(of: #"^(document|文稿|presentation|演示文稿)\s*\d+$"#, options: .regularExpression) == nil
    }

    nonisolated private static func collectAXContentTexts(from root: AXUIElement, into out: inout [String], totalChars: inout Int, deadline: CFAbsoluteTime) {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var head = 0
        var visited = 0
        while head < queue.count && visited < 80 && totalChars < 1500 {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            let (node, depth) = queue[head]
            head += 1
            visited += 1
            AXUIElementSetMessagingTimeout(node, 0.10)
            let role = AXElementHelper.stringAttribute(node, key: kAXRoleAttribute as String)
            if (role == "AXStaticText" || role == "AXHeading" || role == "AXTextArea"),
               let val = AXElementHelper.stringAttribute(node, key: kAXValueAttribute as String) ?? AXElementHelper.stringAttribute(node, key: kAXTitleAttribute as String) {
                let t = val.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.count >= 2 && !googleDocsUIChrome.contains(t.lowercased()) {
                    out.append(t)
                    totalChars += t.count
                }
            }
            guard depth < 8, role != "AXMenuBar", role != "AXMenu", role != "AXToolbar", role != "AXButton", role != "AXImage" else { continue }
            if let children = AXElementHelper.copyChildren(of: node, timeout: 0.10) {
                for child in children { queue.append((child, depth + 1)) }
            }
        }
    }
}
