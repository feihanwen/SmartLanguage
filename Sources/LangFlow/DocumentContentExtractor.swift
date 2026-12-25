// Reads sample text from Word, PowerPoint, and Google Docs/Slides to detect document language.
import AppKit
import ApplicationServices
import Carbon
import Foundation
import LangFlowCore
import os

/// Where the extracted document text came from.
public enum ExtractionSource: String, Sendable {
    case wordAppleScript
    case powerPointAppleScript
    case browserJavaScript
    case browserAXFallback
}

public struct ExtractedDocumentSample: Sendable {
    public let text: String
    public let isTitleOnly: Bool
    public let source: ExtractionSource
    public let browserJSBlocked: Bool

    public init(
        text: String,
        isTitleOnly: Bool,
        source: ExtractionSource,
        browserJSBlocked: Bool = false
    ) {
        self.text = text
        self.isTitleOnly = isTitleOnly
        self.source = source
        self.browserJSBlocked = browserJSBlocked
    }
}

private final class CompiledDocumentScriptRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.langflow.doc-applescript", qos: .utility)
    private var compiledScripts: [String: NSAppleScript] = [:]

    func hasAutomationPermissionSilently(bundleID: String) -> Bool {
        var target = AEAddressDesc()
        let statusCreate = bundleID.withCString { cStr -> OSErr in
            AECreateDesc(typeApplicationBundleID, cStr, strlen(cStr), &target)
        }
        guard statusCreate == noErr else { return false }
        defer { AEDisposeDesc(&target) }
        let status = AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false)
        return status == noErr
    }

    func fetchWordSample() async -> Result<String, Error> {
        await runCachedScript(key: "word-sample-range", source: Self.wordSampleRangeScript)
    }

    func fetchWordParagraphsFallback() async -> Result<String, Error> {
        await runCachedScript(key: "word-sample-paragraphs", source: Self.wordSampleParagraphsScript)
    }

    func fetchPowerPointSample() async -> Result<String, Error> {
        await runCachedScript(key: "ppt-sample", source: Self.powerPointSampleScript)
    }

    func executeBrowserJavaScript(_ js: String, browser: SupportedBrowser) async -> Result<String, Error> {
        let escapedJS = Self.escapeForAppleScriptString(js)
        let source: String
        switch browser.scriptKind {
        case .safari:
            source = """
            tell application id "\(browser.bundleIdentifier)"
                if (count of windows) > 0 then
                    return do JavaScript "\(escapedJS)" in current tab of front window
                end if
            end tell
            return ""
            """
        case .chromium:
            source = """
            tell application id "\(browser.bundleIdentifier)"
                if (count of windows) > 0 then
                    return execute active tab of front window javascript "\(escapedJS)"
                end if
            end tell
            return ""
            """
        }
        return await runUncachedScript(source: source)
    }

    private func runCachedScript(key: String, source: String) async -> Result<String, Error> {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: .failure(Self.makeError(code: -2, message: "Runner released")))
                    return
                }
                let script: NSAppleScript
                if let cached = self.compiledScripts[key] {
                    script = cached
                } else {
                    guard let created = NSAppleScript(source: source) else {
                        continuation.resume(returning: .failure(Self.makeError(code: -1, message: "Failed to create script")))
                        return
                    }
                    var compileError: NSDictionary?
                    guard created.compileAndReturnError(&compileError) else {
                        let msg = (compileError?[NSAppleScript.errorMessage] as? String) ?? "Compile error"
                        let code = (compileError?[NSAppleScript.errorNumber] as? Int) ?? -1
                        continuation.resume(returning: .failure(Self.makeError(code: code, message: msg)))
                        return
                    }
                    self.compiledScripts[key] = created
                    script = created
                }

                var execError: NSDictionary?
                let output = script.executeAndReturnError(&execError)
                if let execError {
                    let msg = (execError[NSAppleScript.errorMessage] as? String) ?? "Execution error"
                    let code = (execError[NSAppleScript.errorNumber] as? Int) ?? -1
                    continuation.resume(returning: .failure(Self.makeError(code: code, message: msg)))
                    return
                }
                continuation.resume(returning: .success(output.stringValue ?? ""))
            }
        }
    }

    private func runUncachedScript(source: String) async -> Result<String, Error> {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(returning: .failure(Self.makeError(code: -1, message: "Failed to create script")))
                    return
                }
                var execError: NSDictionary?
                let output = script.executeAndReturnError(&execError)
                if let execError {
                    let msg = (execError[NSAppleScript.errorMessage] as? String) ?? "Execution error"
                    let code = (execError[NSAppleScript.errorNumber] as? Int) ?? -1
                    continuation.resume(returning: .failure(Self.makeError(code: code, message: msg)))
                    return
                }
                continuation.resume(returning: .success(output.stringValue ?? ""))
            }
        }
    }

    private static func escapeForAppleScriptString(_ raw: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(raw.count + 32)
        for char in raw {
            switch char {
            case "\\": escaped.append("\\\\")
            case "\"": escaped.append("\\\"")
            case "\n": escaped.append("\\n")
            case "\r": escaped.append("\\r")
            default: escaped.append(char)
            }
        }
        return escaped
    }

    private static func makeError(code: Int, message: String) -> NSError {
        NSError(domain: "LangFlow.DocumentScript", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static let wordSampleRangeScript = """
    tell application id "com.microsoft.Word"
        if (count of documents) > 0 then
            set docRef to active document
            try
                set endPos to end of text object of docRef
                if endPos > 4000 then set endPos to 4000
                if endPos > 0 then
                    set r to create range docRef start 0 end endPos
                    return content of r
                end if
            end try
        end if
    end tell
    return ""
    """

    private static let wordSampleParagraphsScript = """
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
                        if t is not missing value then
                            set outText to outText & t & linefeed
                        end if
                    end try
                    if (length of outText) > 3500 then exit repeat
                end repeat
            end try
            return outText
        end if
    end tell
    return ""
    """

    private static let powerPointSampleScript = """
    tell application id "com.microsoft.Powerpoint"
        if (count of presentations) > 0 then
            set pres to active presentation
            set outText to ""
            try
                set sCount to count of slides of pres
                if sCount > 15 then set sCount to 15
                repeat with i from 1 to sCount
                    try
                        set s to slide i of pres
                        repeat with sh in shapes of s
                            try
                                if has text frame of sh then
                                    set tf to text frame of sh
                                    if has text of tf then
                                        set t to content of text range of tf
                                        if t is not missing value then
                                            set outText to outText & t & linefeed
                                        end if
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
    private static let logger = Logger(subsystem: "com.langflow.app", category: "doc-extract")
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

    public init() {}

    public func hasAutomationPermissionSilently(bundleID: String) -> Bool {
        scriptRunner.hasAutomationPermissionSilently(bundleID: bundleID)
    }

    public func extractSample(
        identity: DocumentIdentity,
        browser: SupportedBrowser?,
        pid: pid_t
    ) async -> ExtractedDocumentSample {
        switch identity.kind {
        case .microsoftWord:
            return await extractWordSample(fallbackTitle: identity.displayName)
        case .microsoftPowerPoint:
            return await extractPowerPointSample(fallbackTitle: identity.displayName)
        case .googleDocs:
            if let browser {
                return await extractGoogleDocsSample(
                    docID: identity.rawDocumentID,
                    fallbackTitle: identity.displayName,
                    browser: browser,
                    pid: pid
                )
            }
            return await extractBrowserAXFallback(pid: pid, fallbackTitle: identity.displayName)
        case .googleSlides:
            if let browser {
                return await extractGoogleSlidesSample(
                    docID: identity.rawDocumentID,
                    fallbackTitle: identity.displayName,
                    browser: browser,
                    pid: pid
                )
            }
            return await extractBrowserAXFallback(pid: pid, fallbackTitle: identity.displayName)
        case .googleSheets:
            return ExtractedDocumentSample(text: "", isTitleOnly: true, source: .browserAXFallback)
        }
    }

    // MARK: - Word & PowerPoint

    private func extractWordSample(fallbackTitle: String) async -> ExtractedDocumentSample {
        if case .success(let text) = await scriptRunner.fetchWordSample() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return ExtractedDocumentSample(
                    text: trimmed,
                    isTitleOnly: false,
                    source: .wordAppleScript
                )
            }
        }
        if case .success(let fallback) = await scriptRunner.fetchWordParagraphsFallback() {
            let trimmed = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return ExtractedDocumentSample(
                    text: trimmed,
                    isTitleOnly: false,
                    source: .wordAppleScript
                )
            }
        }
        // Only fall back to filename/title if we have a real name (avoid "Document1" falsely triggering EN)
        if Self.isMeaningfulTitle(fallbackTitle) {
            return ExtractedDocumentSample(text: fallbackTitle, isTitleOnly: true, source: .wordAppleScript)
        }
        return ExtractedDocumentSample(text: "", isTitleOnly: false, source: .wordAppleScript)
    }

    private func extractPowerPointSample(fallbackTitle: String) async -> ExtractedDocumentSample {
        if case .success(let text) = await scriptRunner.fetchPowerPointSample() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return ExtractedDocumentSample(
                    text: trimmed,
                    isTitleOnly: false,
                    source: .powerPointAppleScript
                )
            }
        }
        if Self.isMeaningfulTitle(fallbackTitle) {
            return ExtractedDocumentSample(text: fallbackTitle, isTitleOnly: true, source: .powerPointAppleScript)
        }
        return ExtractedDocumentSample(text: "", isTitleOnly: false, source: .powerPointAppleScript)
    }

    // MARK: - Google Docs & Slides (Layered: JS -> AX Fallback)

    private func extractGoogleDocsSample(
        docID: String?,
        fallbackTitle: String,
        browser: SupportedBrowser,
        pid: pid_t
    ) async -> ExtractedDocumentSample {
        guard let docID, !docID.isEmpty else {
            return await extractBrowserAXFallback(pid: pid, fallbackTitle: fallbackTitle)
        }

        let step1JS = Self.googleDocsStep1JS(docID: docID)
        switch await scriptRunner.executeBrowserJavaScript(step1JS, browser: browser) {
        case .success(let raw):
            if let parsed = Self.parseJSResult(raw) {
                if parsed.ready && parsed.text.count >= 20 {
                    return ExtractedDocumentSample(
                        text: parsed.text,
                        isTitleOnly: false,
                        source: .browserJavaScript
                    )
                }
                if parsed.text.count >= 100 {
                    return ExtractedDocumentSample(
                        text: parsed.text,
                        isTitleOnly: false,
                        source: .browserJavaScript
                    )
                }
                // Wait briefly for the same-origin export?format=txt fetch to populate window.__lfDocSample
                if parsed.fetchStarted {
                    try? await Task.sleep(for: .milliseconds(260))
                    let pollJS = Self.pollCachedSampleJS(docID: docID)
                    if case .success(let pollRaw) = await scriptRunner.executeBrowserJavaScript(pollJS, browser: browser),
                       let polled = Self.parseJSResult(pollRaw),
                       !polled.text.isEmpty {
                        return ExtractedDocumentSample(
                            text: polled.text,
                            isTitleOnly: false,
                            source: .browserJavaScript
                        )
                    }
                    // One more quick poll for slower network responses
                    try? await Task.sleep(for: .milliseconds(350))
                    if case .success(let pollRaw2) = await scriptRunner.executeBrowserJavaScript(pollJS, browser: browser),
                       let polled2 = Self.parseJSResult(pollRaw2),
                       !polled2.text.isEmpty {
                        return ExtractedDocumentSample(
                            text: polled2.text,
                            isTitleOnly: false,
                            source: .browserJavaScript
                        )
                    }
                }
                if !parsed.text.isEmpty {
                    return ExtractedDocumentSample(
                        text: parsed.text,
                        isTitleOnly: parsed.text.count < 40,
                        source: .browserJavaScript
                    )
                }
            }
            return await extractBrowserAXFallback(pid: pid, fallbackTitle: fallbackTitle, jsBlocked: false)

        case .failure(let error):
            let blocked = Self.isJavaScriptDisabledError(error)
            if blocked {
                Self.logger.info("Browser JS via Apple Events disabled for \(browser.bundleIdentifier, privacy: .public); using AX fallback")
            }
            return await extractBrowserAXFallback(pid: pid, fallbackTitle: fallbackTitle, jsBlocked: blocked)
        }
    }

    private func extractGoogleSlidesSample(
        docID: String?,
        fallbackTitle: String,
        browser: SupportedBrowser,
        pid: pid_t
    ) async -> ExtractedDocumentSample {
        guard let docID, !docID.isEmpty else {
            return await extractBrowserAXFallback(pid: pid, fallbackTitle: fallbackTitle)
        }

        let step1JS = Self.googleSlidesStep1JS(docID: docID)
        switch await scriptRunner.executeBrowserJavaScript(step1JS, browser: browser) {
        case .success(let raw):
            if let parsed = Self.parseJSResult(raw) {
                if parsed.text.count >= 40 {
                    return ExtractedDocumentSample(
                        text: parsed.text,
                        isTitleOnly: false,
                        source: .browserJavaScript
                    )
                }
                if parsed.fetchStarted {
                    try? await Task.sleep(for: .milliseconds(260))
                    let pollJS = Self.pollCachedSampleJS(docID: docID)
                    if case .success(let pollRaw) = await scriptRunner.executeBrowserJavaScript(pollJS, browser: browser),
                       let polled = Self.parseJSResult(pollRaw),
                       !polled.text.isEmpty {
                        return ExtractedDocumentSample(
                            text: polled.text,
                            isTitleOnly: false,
                            source: .browserJavaScript
                        )
                    }
                }
                if !parsed.text.isEmpty {
                    return ExtractedDocumentSample(
                        text: parsed.text,
                        isTitleOnly: parsed.text.count < 40,
                        source: .browserJavaScript
                    )
                }
            }
            return await extractBrowserAXFallback(pid: pid, fallbackTitle: fallbackTitle, jsBlocked: false)

        case .failure(let error):
            let blocked = Self.isJavaScriptDisabledError(error)
            return await extractBrowserAXFallback(pid: pid, fallbackTitle: fallbackTitle, jsBlocked: blocked)
        }
    }

    private func extractBrowserAXFallback(
        pid: pid_t,
        fallbackTitle: String,
        jsBlocked: Bool = false
    ) async -> ExtractedDocumentSample {
        let trusted = AXIsProcessTrusted()
        return await withCheckedContinuation { continuation in
            Self.axQueue.async {
                let sample = Self.extractBrowserAXFallbackSync(
                    pid: pid,
                    fallbackTitle: fallbackTitle,
                    jsBlocked: jsBlocked,
                    isTrusted: trusted
                )
                continuation.resume(returning: sample)
            }
        }
    }

    nonisolated private static func extractBrowserAXFallbackSync(
        pid: pid_t,
        fallbackTitle: String,
        jsBlocked: Bool,
        isTrusted: Bool
    ) -> ExtractedDocumentSample {
        let deadline = CFAbsoluteTimeGetCurrent() + 0.25
        var collectedTexts: [String] = []
        var totalChars = 0

        if isTrusted {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.10)
            if let window = copyAXElement(from: appElement, attribute: kAXFocusedWindowAttribute as String)
                ?? copyAXElement(from: appElement, attribute: kAXMainWindowAttribute as String) {
                AXUIElementSetMessagingTimeout(window, 0.10)
                if let webArea = findWebArea(in: window, deadline: deadline) {
                    collectAXContentTexts(from: webArea, into: &collectedTexts, totalChars: &totalChars, deadline: deadline)
                }
            }
        }

        let bodyText = collectedTexts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if bodyText.count >= 25 {
            return ExtractedDocumentSample(
                text: bodyText,
                isTitleOnly: false,
                source: .browserAXFallback,
                browserJSBlocked: jsBlocked
            )
        }

        let windowTitle = (isTrusted && CFAbsoluteTimeGetCurrent() < deadline)
            ? (DocumentWindowMonitor.focusedWindowTitleSync(forPID: pid)
                .flatMap { DocumentURLParser.cleanGoogleDocumentTitle($0) }
                ?? fallbackTitle)
            : fallbackTitle
        if isMeaningfulTitle(windowTitle) {
            return ExtractedDocumentSample(
                text: windowTitle,
                isTitleOnly: true,
                source: .browserAXFallback,
                browserJSBlocked: jsBlocked
            )
        }
        return ExtractedDocumentSample(
            text: "",
            isTitleOnly: true,
            source: .browserAXFallback,
            browserJSBlocked: jsBlocked
        )
    }

    // MARK: - JS Helpers

    private struct JSProbePayload {
        let ready: Bool
        let fetchStarted: Bool
        let text: String
    }

    private static func parseJSResult(_ raw: String) -> JSProbePayload? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("READY|") {
            return JSProbePayload(ready: true, fetchStarted: false, text: String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if trimmed.hasPrefix("FETCHING|") {
            return JSProbePayload(ready: false, fetchStarted: true, text: String(trimmed.dropFirst(9)).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return JSProbePayload(ready: false, fetchStarted: false, text: trimmed)
    }

    private static func googleDocsStep1JS(docID: String) -> String {
        let safeID = sanitizeDocID(docID)
        return """
        (function(){var id='\(safeID)';var c=window.__lfDocSample;if(c&&c.id===id&&c.done){return 'READY|'+(c.text||'').slice(0,4000);}var parts=[];var nodes=document.querySelectorAll('.navigation-item-content,.kix-paragraphrenderer,[role="textbox"]');for(var i=0;i<nodes.length&&parts.join(' ').length<3500;i++){var t=(nodes[i].innerText||'').trim();if(t&&t.length>1)parts.push(t);}var syncText=parts.join('\\n').slice(0,3500);if(syncText.length>=120){return 'READY|'+syncText;}if(!c||c.id!==id){window.__lfDocSample={id:id,done:false,text:''};var m=location.pathname.match(/\\/document(\\/u\\/\\d+)?\\/d\\//);var prefix=m?m[0]:'/document/d/';fetch(prefix+id+'/export?format=txt',{credentials:'same-origin'}).then(function(r){return r.ok?r.text():'';}).then(function(txt){window.__lfDocSample={id:id,done:true,text:(txt||'').slice(0,4000)};}).catch(function(){window.__lfDocSample={id:id,done:true,text:''};});}return 'FETCHING|'+syncText;})()
        """
    }

    private static func googleSlidesStep1JS(docID: String) -> String {
        let safeID = sanitizeDocID(docID)
        return """
        (function(){var id='\(safeID)';var c=window.__lfDocSample;if(c&&c.id===id&&c.done&&c.text){return 'READY|'+c.text.slice(0,4000);}var parts=[];var els=document.querySelectorAll('svg text');for(var i=0;i<els.length&&parts.join(' ').length<3500;i++){var t=(els[i].textContent||'').trim();if(t)parts.push(t);}var syncText=parts.join('\\n').slice(0,3500);if(syncText.length>=40){return 'READY|'+syncText;}if(!c||c.id!==id){window.__lfDocSample={id:id,done:false,text:''};var m=location.pathname.match(/\\/presentation(\\/u\\/\\d+)?\\/d\\//);var prefix=m?m[0]:'/presentation/d/';fetch(prefix+id+'/export/txt',{credentials:'same-origin'}).then(function(r){return r.ok?r.text():'';}).then(function(txt){window.__lfDocSample={id:id,done:true,text:(txt||'').slice(0,4000)};}).catch(function(){window.__lfDocSample={id:id,done:true,text:''};});}return 'FETCHING|'+syncText;})()
        """
    }

    private static func pollCachedSampleJS(docID: String) -> String {
        let safeID = sanitizeDocID(docID)
        return "(function(){var c=window.__lfDocSample;if(c&&c.id==='\(safeID)'&&c.done){return 'READY|'+(c.text||'').slice(0,4000);}return 'FETCHING|';})()"
    }

    private static func sanitizeDocID(_ raw: String) -> String {
        raw.filter { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_")
        }
    }

    private static func isJavaScriptDisabledError(_ error: Error) -> Bool {
        let nsError = error as NSError
        let msg = nsError.localizedDescription.lowercased()
        if msg.contains("javascript") && (msg.contains("apple events") || msg.contains("allow") || msg.contains("developer") || msg.contains("turned off")) {
            return true
        }
        if msg.contains("允许来自") || msg.contains("not authorized") || msg.contains("permission") {
            return true
        }
        return nsError.code == 12 || nsError.code == -1743
    }

    // MARK: - AX Helpers

    nonisolated private static func isMeaningfulTitle(_ title: String) -> Bool {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        let generic: Set<String> = [
            "untitled document", "untitled presentation", "untitled",
            "无标题文档", "无标题演示文稿", "未命名文档", "未命名",
            "google doc", "google slides", "word document", "powerpoint"
        ]
        if generic.contains(lower) { return false }
        if lower.range(of: #"^(document|文稿|presentation|演示文稿)\s*\d+$"#, options: .regularExpression) != nil {
            return false
        }
        return true
    }

    nonisolated private static func findWebArea(in window: AXUIElement, deadline: CFAbsoluteTime) -> AXUIElement? {
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        while !queue.isEmpty && visited < 50 {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            let (node, depth) = queue.removeFirst()
            visited += 1
            AXUIElementSetMessagingTimeout(node, 0.10)
            let role = InputFocusMonitor.stringAttribute(node, key: kAXRoleAttribute as String)
            if role == "AXWebArea" {
                return node
            }
            guard depth < 6 else { continue }
            if role == "AXMenuBar" || role == "AXMenu" || role == "AXButton" || role == "AXImage" || role == "AXStaticText" {
                continue
            }
            if let children = copyChildren(of: node) {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }

    nonisolated private static func collectAXContentTexts(from root: AXUIElement, into out: inout [String], totalChars: inout Int, deadline: CFAbsoluteTime) {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        let maxNodes = 80
        let maxDepth = 8
        let maxChars = 1500

        while !queue.isEmpty && visited < maxNodes && totalChars < maxChars {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            let (node, depth) = queue.removeFirst()
            visited += 1
            AXUIElementSetMessagingTimeout(node, 0.10)
            let role = InputFocusMonitor.stringAttribute(node, key: kAXRoleAttribute as String)

            if role == "AXStaticText" || role == "AXHeading" || role == "AXTextArea" {
                if let value = InputFocusMonitor.stringAttribute(node, key: kAXValueAttribute as String)
                    ?? InputFocusMonitor.stringAttribute(node, key: kAXTitleAttribute as String) {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.count >= 2 && !googleDocsUIChrome.contains(trimmed.lowercased()) {
                        out.append(trimmed)
                        totalChars += trimmed.count
                    }
                }
            }

            guard depth < maxDepth else { continue }
            if role == "AXMenuBar" || role == "AXMenu" || role == "AXToolbar" || role == "AXButton" || role == "AXImage" {
                continue
            }
            if let children = copyChildren(of: node) {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
    }

    nonisolated private static func copyAXElement(from element: AXUIElement, attribute: String) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(element, 0.10)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    nonisolated private static func copyChildren(of element: AXUIElement) -> [AXUIElement]? {
        AXUIElementSetMessagingTimeout(element, 0.10)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let array = value as? NSArray else {
            return nil
        }
        return array.compactMap { item in
            let ref = item as CFTypeRef
            guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(ref, to: AXUIElement.self)
        }
    }
}
