import Foundation
import AppKit
import LemoninCore
import LemoninApp

private final class MockDownloadURLProtocol: URLProtocol, @unchecked Sendable {
    struct StubResponse: Sendable {
        let statusCode: Int
        let headers: [String: String]
        let body: Data
        let redirectLocation: String?
    }

    private static let lock = NSLock()
    private static var handlers: [String: @Sendable (URLRequest) -> StubResponse] = [:]

    static func register(path: String, handler: @escaping @Sendable (URLRequest) -> StubResponse) {
        lock.lock()
        handlers[path] = handler
        lock.unlock()
    }

    static func clearAll() {
        lock.lock()
        handlers.removeAll()
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.lock.lock()
        let handler = Self.handlers[url.path]
        Self.lock.unlock()

        guard let handler else {
            let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        let stub = handler(request)
        if let redirectLoc = stub.redirectLocation, let redirectURL = URL(string: redirectLoc, relativeTo: url)?.absoluteURL {
            var headers = stub.headers
            headers["Location"] = redirectURL.absoluteString
            let resp = HTTPURLResponse(url: url, statusCode: stub.statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
            var nextReq = URLRequest(url: redirectURL)
            nextReq.httpMethod = "GET"
            client?.urlProtocol(self, wasRedirectedTo: nextReq, redirectResponse: resp)
            return
        }

        let resp = HTTPURLResponse(url: url, statusCode: stub.statusCode, httpVersion: "HTTP/1.1", headerFields: stub.headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        if !stub.body.isEmpty {
            client?.urlProtocol(self, didLoad: stub.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
enum URLSupportTests {
    private static func assertTrue(_ condition: Bool, _ message: String) {
        assert(condition, message)
    }

    private static func assertFalse(_ condition: Bool, _ message: String) {
        assert(!condition, message)
    }

    private static func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
        assert(actual == expected, "\(message) (actual: \(actual), expected: \(expected))")
    }

    static func runAll() async throws {
        try testWebURLClassifierAndHostValidation()
        try testWebURLCleanerPercentEncoding()
        try testURLMarkdownFormatAndPreferences()
        try await testURLConverterOutputsAndQRBounds()
        try await testRealWebDownloaderSecurity()
        try testMediaConverterAndAvailableTargetsRouting()
        try testDragSessionStateMachineURL()
        try await testClipboardConverterURL()
        try await testPipelineEngineURLAndChaining()
        try await testHistoryAndCleanURLSafety()
        try testDefaultURLPresetsAndOptInDownload()
    }

    private static func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lemonin_url_test_\(name)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func makeIsolatedPreferences() -> (prefs: AppPreferences, suiteName: String, dir: URL) {
        let suiteName = "com.lemonin.tests.url.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lemonin_url_prefs_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let prefs = AppPreferences(
            defaults: defaults,
            pipelinesDirectoryURL: dir.appendingPathComponent("Pipelines", isDirectory: true),
            backupsDirectoryURL: dir.appendingPathComponent("Backups", isDirectory: true)
        )
        return (prefs, suiteName, dir)
    }

    private static func testWebURLClassifierAndHostValidation() throws {
        assertTrue(WebURLClassifier.isValidWebURL(URL(string: "https://example.com/path?a=1")!), "HTTPS URL should be valid")
        assertTrue(WebURLClassifier.isValidWebURL(URL(string: "http://localhost:8080/test")!), "HTTP localhost URL should be valid")
        assertTrue(WebURLClassifier.isValidWebURL(URL(string: "https://[::1]:8443/test")!), "Bracketed IPv6 URL should be valid")

        // Strict scheme & file:// exclusion
        assertFalse(WebURLClassifier.isValidWebURL(URL(fileURLWithPath: "/Users/test/Downloads/file.png")), "file:// URL must be rejected")
        assertFalse(WebURLClassifier.isValidWebURL(URL(string: "file:///Users/test/Downloads/file.png")!), "explicit file:/// URL must be rejected")
        assertFalse(WebURLClassifier.isValidWebURL(URL(string: "javascript:alert(1)")!), "javascript: URL must be rejected")
        assertFalse(WebURLClassifier.isValidWebURL(URL(string: "data:text/plain;base64,SGVsbG8=")!), "data: URL must be rejected")

        // Adversarial hostnames & userinfo & control chars
        assertFalse(WebURLClassifier.isValidWebURL(URL(string: "https://--exec=id/foo")!), "Host starting with -- must be rejected")
        assertFalse(WebURLClassifier.isValidWebURL(URL(string: "https://-rf/foo")!), "Host starting with - must be rejected")
        assertFalse(WebURLClassifier.isValidWebURL(URL(string: "https://../foo")!), "Host '..' must be rejected")
        assertFalse(WebURLClassifier.isValidWebURL(URL(string: "https://user:secret@example.com/path")!), "URL with userinfo must be rejected")
        assertFalse(WebURLClassifier.isValidHost("foo;id"), "Host with semicolon must be rejected")
        assertFalse(WebURLClassifier.isValidHost("foo%20bar"), "Host with percent-encoding must be rejected")

        assertTrue(WebURLClassifier.parseWebURL(from: "  https://github.com/crave6948/lemonin  \n") != nil, "Trimmed single-line URL should parse")
        assertTrue(WebURLClassifier.parseWebURL(from: "file:///Users/test/Downloads") == nil, "file:/// text must NOT parse as web URL")
        assertTrue(WebURLClassifier.parseWebURL(from: "Check out https://example.com today") == nil, "Sentence containing URL must stay plain text")
        assertTrue(WebURLClassifier.parseWebURL(from: "https://a.com\nhttps://b.com") == nil, "Multi-line URLs must stay plain text")
        assertTrue(WebURLClassifier.parseWebURL(from: "https://example.com/" + String(repeating: "a", count: 20_000)) == nil, "Oversized text must fast-reject")
        assertEqual(SourceCategory.from(url: URL(string: "https://example.com/image.png")!), .url, "Web URL with .png path must still classify as .url")
        assertEqual(SourceCategory.from(url: URL(fileURLWithPath: "/tmp/image.png")), .image, "Local file .png must classify as .image")
        print("  ✅ WebURLClassifier & host validation passed")
    }

    private static func testWebURLCleanerPercentEncoding() throws {
        let dirty = URL(string: "https://www.youtube.com/watch?v=abc123&q=c%2B%2B&utm_source=twitter&si=xyz999&fbclid=fb123&ref=main&flag")!
        let cleaned = WebURLCleaner.clean(dirty)
        assertTrue(cleaned.absoluteString.contains("q=c%2B%2B"), "Percent-encoded %2B must NOT be corrupted to '+'")
        assertTrue(cleaned.absoluteString.contains("ref=main"), "Functional 'ref' query param must be preserved")
        assertTrue(cleaned.absoluteString.contains("&flag"), "Valueless query param must be preserved")
        assertFalse(cleaned.absoluteString.contains("utm_source"), "utm_source must be removed")
        assertFalse(cleaned.absoluteString.contains("fbclid"), "fbclid must be removed")
        assertFalse(cleaned.absoluteString.contains("si="), "si must be removed")

        let onlyTracking = URL(string: "https://example.com/post?utm_campaign=fall&gclid=123")!
        let cleanedEmpty = WebURLCleaner.clean(onlyTracking)
        assertEqual(cleanedEmpty.absoluteString, "https://example.com/post", "Empty query after cleaning should remove '?' completely")
        print("  ✅ WebURLCleaner percent-encoding preservation passed")
    }

    private static func testURLMarkdownFormatAndPreferences() throws {
        let url = URL(string: "https://github.com/crave6948/lemonin/issues/30")!
        assertEqual(
            URLMarkdownFormat.domainLabel.format(url: url),
            "[github.com/crave6948/lemonin/issues/30](https://github.com/crave6948/lemonin/issues/30)",
            "domainLabel format mismatch"
        )
        assertEqual(
            URLMarkdownFormat.autolink.format(url: url),
            "<https://github.com/crave6948/lemonin/issues/30>",
            "autolink format mismatch"
        )

        let wikiURL = URL(string: "https://en.wikipedia.org/wiki/Swift_(programming_language)")!
        let wikiMD = URLMarkdownFormat.domainLabel.format(url: wikiURL)
        assertTrue(wikiMD.contains("Swift_%28programming_language%29"), "Parentheses in markdown destination must be percent-encoded")
        assertTrue(wikiMD.contains("\\_"), "Underscores in markdown label must be escaped")

        let portURL = URL(string: "http://localhost:8080/api")!
        assertTrue(URLMarkdownFormat.buildLabel(for: portURL).hasPrefix("localhost:8080/api"), "Non-default port must be preserved in label")
        let ipv6URL = URL(string: "https://[::1]:8443/api")!
        assertTrue(URLMarkdownFormat.buildLabel(for: ipv6URL).hasPrefix("[::1]:8443/api"), "IPv6 brackets must be preserved in label")

        let (prefs, suite, dir) = makeIsolatedPreferences()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        assertEqual(prefs.urlMarkdownFormat, .domainLabel, "Default markdown format should be domainLabel")
        prefs.urlMarkdownFormat = .autolink
        assertEqual(prefs.urlMarkdownFormat, .autolink, "Markdown format should persist in UserDefaults")
        prefs.resetToDefaults()
        assertEqual(prefs.urlMarkdownFormat, .domainLabel, "resetToDefaults should restore default markdown format")
        print("  ✅ URLMarkdownFormat & AppPreferences passed")
    }

    private static func testURLConverterOutputsAndQRBounds() async throws {
        let destDir = try makeTempDir("outputs")
        defer { try? FileManager.default.removeItem(at: destDir) }

        let url = URL(string: "https://example.com/docs/guide?utm_source=test&page=2")!
        let converterDomain = URLConverter(markdownFormatProvider: { .domainLabel })

        let weblocURL = try await converterDomain.convert(from: url, to: .webloc, destinationFolder: destDir)
        assertEqual(weblocURL.pathExtension, "webloc", "Webloc extension mismatch")
        let plistData = try Data(contentsOf: weblocURL)
        let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: String]
        assertEqual(plist?["URL"], url.absoluteString, "Webloc plist URL mismatch")

        let mdDomainURL = try await converterDomain.convert(from: url, to: .md, destinationFolder: destDir)
        let mdDomainText = try String(contentsOf: mdDomainURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        assertTrue(mdDomainText.hasPrefix("[example.com/docs/guide"), "Domain label markdown should start with [host/path")

        let converterAuto = URLConverter(markdownFormatProvider: { .autolink })
        let mdAutoURL = try await converterAuto.convert(from: url, to: .md, destinationFolder: destDir)
        let mdAutoText = try String(contentsOf: mdAutoURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        assertEqual(mdAutoText, "<\(url.absoluteString)>", "Autolink markdown mismatch")

        let txtURL = try await converterDomain.convert(from: url, to: .txt, destinationFolder: destDir)
        let txtText = try String(contentsOf: txtURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        assertEqual(txtText, url.absoluteString, "TXT content mismatch")

        let qrURL = try await converterDomain.convert(from: url, to: .qrCode, destinationFolder: destDir)
        assertEqual(qrURL.pathExtension, "png", "QR Code output should be PNG")
        let qrData = try Data(contentsOf: qrURL)
        assertTrue(qrData.count > 100 && NSImage(data: qrData) != nil, "QR Code PNG must be valid non-empty image")

        // QR bounds: empty & oversized rejected
        var qrRejectedOversized = false
        do {
            _ = try URLConverter.generateQRCodePNGData(for: String(repeating: "a", count: 3000))
        } catch {
            qrRejectedOversized = true
        }
        assertTrue(qrRejectedOversized, "QR generator must reject input exceeding 2331 bytes")

        let mockClipboard = MockClipboardManager()
        let cleaned = try converterDomain.cleanAndCopy(url: url, clipboardManager: mockClipboard)
        assertEqual(cleaned.absoluteString, "https://example.com/docs/guide?page=2", "Cleaned URL mismatch")
        assertEqual(mockClipboard.copiedTexts.last, "https://example.com/docs/guide?page=2", "cleanAndCopy should copy cleaned URL to clipboard")
        print("  ✅ URLConverter outputs & QR bounds passed")
    }

    private static func testRealWebDownloaderSecurity() async throws {
        let destDir = try makeTempDir("webdl")
        defer {
            try? FileManager.default.removeItem(at: destDir)
            MockDownloadURLProtocol.clearAll()
        }

        let makeDownloader: (Int64) -> WebDownloader = { maxBytes in
            WebDownloader(
                maxDownloadBytes: maxBytes,
                maxRedirects: 3,
                configurationFactory: {
                    let config = WebDownloader.defaultSessionConfiguration()
                    config.protocolClasses = [MockDownloadURLProtocol.self]
                    return config
                },
                applyQuarantine: true
            )
        }

        // 1. Normal download + Quarantine xattr + collision naming
        MockDownloadURLProtocol.register(path: "/ok.png") { _ in
            .init(statusCode: 200, headers: ["Content-Type": "image/png"], body: Data("PNGDATA".utf8), redirectLocation: nil)
        }
        let dl = makeDownloader(1024)
        let file1 = try await dl.download(from: URL(string: "https://example.com/ok.png")!, to: destDir)
        let file2 = try await dl.download(from: URL(string: "https://example.com/ok.png")!, to: destDir)
        assertEqual(file1.pathExtension, "png", "Safe PNG extension should be preserved")
        assertTrue(file1.path != file2.path, "Repeated downloads must not overwrite existing files")
        let resourceValues = try file1.resourceValues(forKeys: [.quarantinePropertiesKey])
        assertTrue(resourceValues.quarantineProperties != nil, "Downloaded file must carry macOS com.apple.quarantine xattr")

        // 2. Executable extension neutralization + BiDi spoofing + % sanitization
        MockDownloadURLProtocol.register(path: "/spoof") { _ in
            .init(
                statusCode: 200,
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Disposition": "attachment; filename=\"invoice\u{202E}gpj.command\""
                ],
                body: Data("#!/bin/sh\necho hi".utf8),
                redirectLocation: nil
            )
        }
        let spoofFile = try await dl.download(from: URL(string: "https://example.com/spoof")!, to: destDir)
        assertEqual(spoofFile.pathExtension, "bin", "Executable .command extension must be neutralized to .bin")
        assertFalse(spoofFile.lastPathComponent.unicodeScalars.contains { $0.value == 0x202E }, "BiDi override scalar must be stripped from filename")

        // 3. Streaming size-cap abort (exceeds maxDownloadBytes)
        MockDownloadURLProtocol.register(path: "/huge.bin") { _ in
            .init(statusCode: 200, headers: ["Content-Type": "application/octet-stream"], body: Data(repeating: 0x41, count: 2048), redirectLocation: nil)
        }
        var sizeRejected = false
        do {
            _ = try await makeDownloader(512).download(from: URL(string: "https://example.com/huge.bin")!, to: destDir)
        } catch {
            sizeRejected = true
        }
        assertTrue(sizeRejected, "Streaming download exceeding maxDownloadBytes must fail immediately")

        // 4. HTTPS -> HTTP downgrade redirect blocked
        MockDownloadURLProtocol.register(path: "/downgrade") { _ in
            .init(statusCode: 302, headers: [:], body: Data(), redirectLocation: "http://example.com/ok.png")
        }
        var downgradeBlocked = false
        do {
            _ = try await dl.download(from: URL(string: "https://example.com/downgrade")!, to: destDir)
        } catch let err as ConversionError {
            if case .encodingFailed(.download, let reason) = err, reason.contains("downgrade") {
                downgradeBlocked = true
            }
        }
        assertTrue(downgradeBlocked, "HTTPS -> HTTP downgrade redirect must be blocked with clear reason")

        // 5. Public -> private loopback redirect blocked (SSRF guard)
        MockDownloadURLProtocol.register(path: "/ssrf") { _ in
            .init(statusCode: 302, headers: [:], body: Data(), redirectLocation: "https://127.0.0.1/secret")
        }
        var ssrfBlocked = false
        do {
            _ = try await dl.download(from: URL(string: "https://example.com/ssrf")!, to: destDir)
        } catch let err as ConversionError {
            if case .encodingFailed(.download, let reason) = err, reason.contains("private/local") {
                ssrfBlocked = true
            }
        }
        assertTrue(ssrfBlocked, "Redirect from public host to 127.0.0.1 must be blocked")

        // 6. Non-canonical SSRF host bypasses (FQDN trailing dot, decimal/octal/hex/shorthand IPv4, non-canonical/mapped IPv6)
        for bypassHost in [
            "localhost.", "sub.localhost.", "printer.local.",
            "127.1", "2130706433", "0177.0.0.1", "0x7f000001", "127.0.0.1.",
            "2852039166", "169.254.169.254", "10.0.0.1", "172.16.0.1", "192.168.1.1", "100.64.0.1",
            "[::1]", "[0::1]", "[0000::1]", "[::ffff:7f00:1]", "[0:0:0:0:0:ffff:127.0.0.1]", "[febf::1]", "[fc00::1]", "[ff02::1]"
        ] {
            assertTrue(WebDownloader.isPrivateOrLocalHost(bypassHost), "SSRF guard must flag '\(bypassHost)' as private/local")
        }
        assertFalse(WebDownloader.isPrivateOrLocalHost("example.com"), "Public host must not be flagged")
        assertFalse(WebDownloader.isPrivateOrLocalHost("1.1.1.1"), "Public IPv4 must not be flagged")

        // 7. HTTP 404, max redirects, non-HTTP redirect, expectedContentLength fast-reject, and executable extensions
        MockDownloadURLProtocol.register(path: "/notfound") { _ in
            .init(statusCode: 404, headers: [:], body: Data(), redirectLocation: nil)
        }
        var got404 = false
        do {
            _ = try await dl.download(from: URL(string: "https://example.com/notfound")!, to: destDir)
        } catch let err as ConversionError {
            if case .encodingFailed(.download, let reason) = err, reason.contains("404") { got404 = true }
        }
        assertTrue(got404, "HTTP 404 must fail with clear status error")

        MockDownloadURLProtocol.register(path: "/loop") { _ in
            .init(statusCode: 302, headers: [:], body: Data(), redirectLocation: "https://example.com/loop")
        }
        var gotMaxRedirects = false
        do {
            _ = try await dl.download(from: URL(string: "https://example.com/loop")!, to: destDir)
        } catch let err as ConversionError {
            if case .encodingFailed(.download, let reason) = err, reason.contains("Too many redirects") { gotMaxRedirects = true }
        }
        assertTrue(gotMaxRedirects, "Redirect loop must fail with Too many redirects")

        MockDownloadURLProtocol.register(path: "/tofile") { _ in
            .init(statusCode: 302, headers: [:], body: Data(), redirectLocation: "file:///etc/passwd")
        }
        var gotFileRedirectBlocked = false
        do {
            _ = try await dl.download(from: URL(string: "https://example.com/tofile")!, to: destDir)
        } catch let err as ConversionError {
            if case .encodingFailed(.download, let reason) = err, reason.contains("non-HTTP(S)") { gotFileRedirectBlocked = true }
        }
        assertTrue(gotFileRedirectBlocked, "Redirect to file:// must be blocked")

        MockDownloadURLProtocol.register(path: "/bigheader") { _ in
            .init(statusCode: 200, headers: ["Content-Length": "999999", "Content-Type": "application/octet-stream"], body: Data(), redirectLocation: nil)
        }
        var gotHeaderCap = false
        do {
            _ = try await makeDownloader(512).download(from: URL(string: "https://example.com/bigheader")!, to: destDir)
        } catch let err as ConversionError {
            if case .encodingFailed(.download, let reason) = err, reason.contains("exceeds maximum") { gotHeaderCap = true }
        }
        assertTrue(gotHeaderCap, "expectedContentLength > maxDownloadBytes must fail fast")

        assertEqual(WebDownloader.resolveSafeExtension(suggestedFilename: "evil.mobileconfig", mimeType: nil), "bin", ".mobileconfig must neutralize to .bin")
        assertEqual(WebDownloader.resolveSafeExtension(suggestedFilename: "page.html", mimeType: nil), "bin", ".html must neutralize to .bin")

        // 8. Sanitize '%', zero-width format scalars, and UTF-8 byte truncation
        let sanitizedPct = URLConverter.sanitizeFilenameComponent("%(title)s_\u{200B}file", fallback: "link", maxUTF8Bytes: 60)
        assertFalse(sanitizedPct.contains("%"), "sanitizeFilenameComponent must strip '%' characters")
        assertFalse(sanitizedPct.unicodeScalars.contains { $0.value == 0x200B }, "sanitizeFilenameComponent must strip zero-width format chars")
        let longCJK = String(repeating: "ก", count: 80) // 240 UTF-8 bytes
        let truncated = URLConverter.sanitizeFilenameComponent(longCJK, fallback: "link", maxUTF8Bytes: 60)
        assertTrue(truncated.utf8.count <= 60, "Filename must be truncated by UTF-8 byte count")

        // 9. Pre-cancelled Task must throw CancellationError (not ConversionError)
        let cancelledTask = Task { () throws -> URL in
            try await dl.download(from: URL(string: "https://example.com/ok.png")!, to: destDir)
        }
        cancelledTask.cancel()
        var threwCancellation = false
        do {
            _ = try await cancelledTask.value
        } catch is CancellationError {
            threwCancellation = true
        } catch {}
        assertTrue(threwCancellation, "Cancelled download task must throw CancellationError")

        print("  ✅ Real WebDownloader security & streaming tests passed")
    }

    private static func testMediaConverterAndAvailableTargetsRouting() throws {
        let engine = ConversionEngine()
        let gifWebURL = URL(string: "https://example.com/cat.gif")!
        assertFalse(engine.canConvert(from: gifWebURL, to: .mp4), "MediaConverter must NOT claim .gif web URLs")

        let mdWebURL = URL(string: "https://github.com/org/repo/blob/main/README.md")!
        let targets = engine.availableTargets(for: mdWebURL)
        assertTrue(targets.contains(.md), "availableTargets must NOT hide .md for web URLs ending in .md")
        assertTrue(targets.contains(.webloc) && targets.contains(.qrCode), "Web URL must expose URL targets")

        // Non-file, non-valid-web URLs (e.g., userinfo or ftp://) must classify as .unknown, NOT local file types
        assertEqual(SourceCategory.from(url: URL(string: "https://user:pass@example.com/tmp/note.txt")!), .unknown, "Userinfo URL must classify as .unknown")
        assertEqual(SourceCategory.from(url: URL(string: "ftp://evil.com/tmp/photo.png")!), .unknown, "ftp:// URL must classify as .unknown")
        print("  ✅ MediaConverter & availableTargets routing passed")
    }

    private static func testDragSessionStateMachineURL() throws {
        let webPayload = DragSessionStateMachine.classifyDragPasteboard(
            localFileURLs: [],
            hasRawImageData: false,
            plainText: "https://developer.apple.com/swift"
        )
        assertEqual(webPayload, .url(URL(string: "https://developer.apple.com/swift")!), "Single-line HTTP(S) string should classify as .url")

        let fileStringPayload = DragSessionStateMachine.classifyDragPasteboard(
            localFileURLs: [],
            hasRawImageData: false,
            plainText: "file:///Users/test/Downloads/doc.pdf"
        )
        assertEqual(fileStringPayload, .text("file:///Users/test/Downloads/doc.pdf"), "file:/// string must NOT classify as .url")

        let pboard = NSPasteboard.withUniqueName()
        pboard.clearContents()
        pboard.writeObjects([NSURL(string: "file:///Users/test/Downloads")!])
        let (rejectedPayload, hasRejected) = DragSessionStateMachine.readDragPayload(from: pboard)
        assertTrue(rejectedPayload == nil && hasRejected, "file:/// NSURL without existing local file must be rejected")

        var sm = DragSessionStateMachine()
        let testURL = URL(string: "https://example.com")!
        sm.handleDragStarted(payload: .url(testURL), isTriggerActive: true, mouseLocation: CGPoint(x: 100, y: 100))
        assertTrue(sm.isOverlayActive, "Overlay should be active for .url drag with trigger")
        assertEqual(sm.currentPayload, .url(testURL), "currentPayload should be .url")

        sm.handleDrop(target: .qrCode)
        assertEqual(sm.state, .convertingURL(url: testURL, target: .qrCode), "State should transition to .convertingURL")
        sm.finishConverting()
        assertEqual(sm.state, .idle, "finishConverting should reset state to .idle")
        print("  ✅ DragSessionStateMachine URL passed")
    }

    private static func testClipboardConverterURL() async throws {
        let destDir = try makeTempDir("clipboard")
        defer { try? FileManager.default.removeItem(at: destDir) }
        let (prefs, suite, dir) = makeIsolatedPreferences()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        let mockClipboard = MockClipboardManager()
        let sourceURL = URL(string: "https://example.com/watch?v=1&utm_source=ig")!
        mockClipboard.stagedContent = .webURL(sourceURL)

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)
        let targets = converter.availableTargets()
        assertTrue(targets.contains(.webloc) && targets.contains(.qrCode) && targets.contains(.cleanURL), "ClipboardConverter should expose default URL targets")

        let cleanResult = try await converter.convert(to: .cleanURL, destinationFolder: destDir)
        assertEqual(cleanResult.outputURL.absoluteString, "https://example.com/watch?v=1", "Clipboard cleanURL mismatch")
        assertEqual(mockClipboard.copiedTexts.last, "https://example.com/watch?v=1", "Clipboard should receive cleaned URL")

        let mdResult = try await converter.convert(to: .md, destinationFolder: destDir)
        assertTrue(FileManager.default.fileExists(atPath: mdResult.outputURL.path), "Clipboard URL -> .md file should exist")
        print("  ✅ ClipboardConverter URL passed")
    }

    private static func testPipelineEngineURLAndChaining() async throws {
        let destDir = try makeTempDir("pipeline")
        defer { try? FileManager.default.removeItem(at: destDir) }

        let url = URL(string: "https://example.com/watch?v=123&a=1&b=2;echo+pwned")!
        let pipeline = ConversionPipeline(
            id: "test-url-cmd",
            name: "Test URL Command",
            supportedSources: [.url],
            steps: [
                .runCommand(
                    config: CommandStepConfig(
                        command: "printf '%s|%s' {domain} {url} > {output}",
                        expectedOutputPath: "{filename}_url.txt",
                        outputMode: .file
                    )
                )
            ]
        )

        let engine = PipelineEngine()
        let result = try await engine.execute(
            pipeline: pipeline,
            sourceURL: url,
            destinationFolder: destDir,
            isSourcePersistent: false
        )
        assertEqual(result.savedOutputURLs.count, 1, "Pipeline should save 1 output file")
        let written = try String(contentsOf: result.savedOutputURLs[0], encoding: .utf8)
        assertEqual(written, "example.com|\(url.absoluteString)", "Pipeline should execute {domain} and {url} safely without shell injection")

        // Regression: stdoutText -> convert(.md) MUST convert stdout text, NOT original sourceWebURL
        let chainPipeline = ConversionPipeline(
            id: "test-url-stdout-chain",
            name: "Stdout to MD",
            supportedSources: [.url],
            steps: [
                .runCommand(
                    config: CommandStepConfig(
                        command: "printf 'CUSTOM_STDOUT_BODY'",
                        outputMode: .stdoutText,
                        stdoutBehavior: .passAsText
                    )
                ),
                .convert(target: .md, saveOutput: true)
            ]
        )
        let chainResult = try await engine.execute(
            pipeline: chainPipeline,
            sourceURL: url,
            destinationFolder: destDir,
            isSourcePersistent: false
        )
        assertEqual(chainResult.savedOutputURLs.count, 1, "Chained stdout->md pipeline must save 1 file")
        let chainedMD = try String(contentsOf: chainResult.savedOutputURLs[0], encoding: .utf8)
        assertTrue(chainedMD.contains("CUSTOM_STDOUT_BODY"), "Follow-up .convert(.md) must convert stdout artifact, not re-convert sourceWebURL")

        // Built-in presets end-to-end execution
        let mockClipboard = MockClipboardManager()
        let presetEngine = PipelineEngine(clipboardManager: mockClipboard)
        _ = try await presetEngine.execute(
            pipeline: .urlCleanToClipboard,
            sourceURL: URL(string: "https://example.com/a?utm_source=x&keep=1")!,
            destinationFolder: destDir,
            isSourcePersistent: false
        )
        assertEqual(mockClipboard.copiedTexts.last, "https://example.com/a?keep=1", "urlCleanToClipboard preset must copy cleaned URL")

        _ = try await presetEngine.execute(
            pipeline: .urlQrToClipboard,
            sourceURL: URL(string: "https://example.com/qr")!,
            destinationFolder: destDir,
            isSourcePersistent: false
        )
        assertEqual(mockClipboard.copyImageCallCount, 1, "urlQrToClipboard preset must copy QR image to clipboard")

        // Fail fast if {url} is used on non-URL local file
        let localTxt = destDir.appendingPathComponent("local.txt")
        try Data("hello".utf8).write(to: localTxt)
        let badPipeline = ConversionPipeline(
            id: "bad-url-on-file",
            name: "Bad URL On File",
            supportedSources: [.text],
            steps: [.runCommand(config: CommandStepConfig(command: "echo {url}", outputMode: .stdoutText))]
        )
        var failedFast = false
        do {
            _ = try await engine.execute(pipeline: badPipeline, sourceURL: localTxt, destinationFolder: destDir)
        } catch let pErr as PipelineError {
            if case .stepFailed(_, _, let reason) = pErr, reason.contains("not a web URL") {
                failedFast = true
            }
        }
        assertTrue(failedFast, "Using {url} on non-URL input must fail fast")

        // PipelineBuilderHelper: no follow-up convert formats after .webloc or .download
        let afterWebloc = PipelineBuilderHelper.compatibleNextSteps(
            for: [.convert(target: .webloc, saveOutput: true)],
            sourceCategories: [.url]
        )
        assertTrue(afterWebloc.allowedFormats.isEmpty, "No convert formats should be offered after .webloc")

        let validationQuoted = PipelineBuilderHelper.validateCommandTemplate("echo \"prefix-{url}\"")
        assertFalse(validationQuoted.isValid, "Quote-embedded \"prefix-{url}\" must be rejected")

        print("  ✅ PipelineEngine URL & chaining tests passed")
    }

    private static func testHistoryAndCleanURLSafety() async throws {
        let destDir = try makeTempDir("history")
        defer { try? FileManager.default.removeItem(at: destDir) }
        let (prefs, suite, dir) = makeIsolatedPreferences()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        // AppPreferences.resolveDestinationFolder must NOT treat web URLs as local file paths
        let resolvedForWeb = prefs.resolveDestinationFolder(for: URL(string: "https://example.com/foo")!)
        assertEqual(resolvedForWeb, prefs.configuredOutputFolderURL, "resolveDestinationFolder must ignore non-file URLs")

        // Clean URL history entry safety
        let cleanSrc = URL(string: "https://example.com/Applications?utm_source=x")!
        let cleanOut = URL(string: "https://example.com/Applications")!
        let cleanItem = ConversionHistoryItem(sourceURL: cleanSrc, outputURL: cleanOut, conversionKind: .format(.cleanURL))
        assertFalse(cleanItem.fileExists, "Web URL output must report fileExists == false even if path matches /Applications")
        let cleanEntry = ConversionHistoryMenuEntry(item: cleanItem, preferences: prefs)
        assertEqual(cleanEntry.copyOutputText, cleanOut.absoluteString, "Clean URL history entry must expose copyOutputText")
        assertFalse(ConversionHistoryActionHelper.openHistoryItem(outputURL: cleanOut, workspaceManager: MockWorkspaceManager()), "openHistoryItem must reject non-file URLs")

        // History deduplication for distinct web URLs sharing path "/"
        let historyMgr = ConversionHistoryManager(defaults: prefs.defaults, storageKey: "test.url.history.\(UUID().uuidString)")
        historyMgr.record(ConversionHistoryItem(sourceURL: URL(string: "https://a.com/?utm_source=1")!, outputURL: URL(string: "https://a.com/")!, conversionKind: .format(.cleanURL)))
        historyMgr.record(ConversionHistoryItem(sourceURL: URL(string: "https://b.com/?utm_source=2")!, outputURL: URL(string: "https://b.com/")!, conversionKind: .format(.cleanURL)))
        assertEqual(historyMgr.items.count, 2, "Distinct web URLs with '/' path must NOT clobber each other in history")

        // Repeat for web URL ending in .md
        let mdWebSrc = URL(string: "https://github.com/org/repo/README.md")!
        let outputFile = destDir.appendingPathComponent("readme.md")
        try Data("<https://github.com/org/repo/README.md>\n".utf8).write(to: outputFile)
        let mdItem = ConversionHistoryItem(sourceURL: mdWebSrc, outputURL: outputFile, conversionKind: .format(.md))
        let mdEntry = ConversionHistoryMenuEntry(item: mdItem, preferences: prefs)
        assertEqual(mdEntry.openSourceURL, mdWebSrc, "Menu entry should expose openSourceURL")
        assertTrue(mdEntry.repeatDescriptor.isAvailable, "Repeat should be available for web URL ending in .md")
        let repeated = try await ConversionHistoryActionHelper.repeatHistoryItem(
            mdItem,
            action: .format(.md),
            preferences: prefs,
            destinationFolder: destDir
        )
        assertEqual(repeated.count, 1, "Repeating .md conversion on web URL ending in .md should succeed")
        print("  ✅ History & Clean URL safety passed")
    }

    private static func testDefaultURLPresetsAndOptInDownload() throws {
        assertFalse(SourceCategory.url.defaultTargetFormats.contains(.download), ".download must be opt-in (excluded from defaultTargetFormats)")
        assertTrue(SourceCategory.url.allPossibleTargetFormats.contains(.download), ".download must remain available in allPossibleTargetFormats")
        assertTrue(TargetFormat.download.sliceBadgeLabel == nil, "Download slice must not show empty '()' badge")
        assertEqual(TargetFormat.cleanURL.sliceBadgeLabel, "clipboard", "Clean URL slice badge should say 'clipboard'")

        let urlPresets = ConversionPipeline.defaultPresets.filter { $0.supportedSources.contains(.url) }
        assertTrue(urlPresets.count >= 3, "Expected 3 URL presets in defaultPresets")
        for preset in urlPresets {
            assertFalse(preset.isEnabled, "URL preset '\(preset.id)' must be disabled by default")
        }

        // Verify seededPresetIDs does not resurrect a user-deleted URL preset on reload
        let (prefs, suite, dir) = makeIsolatedPreferences()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        assertTrue(prefs.pipelines.contains(where: { $0.id == "url-qr-to-clipboard" }), "Initial seed should include url-qr-to-clipboard")
        prefs.deletePipeline(id: "url-qr-to-clipboard")
        prefs.reloadPipelinesFromDisk()
        assertFalse(prefs.pipelines.contains(where: { $0.id == "url-qr-to-clipboard" }), "Deleted URL preset must NOT be resurrected on reload")
        print("  ✅ Default URL presets & opt-in download passed")
    }
}
