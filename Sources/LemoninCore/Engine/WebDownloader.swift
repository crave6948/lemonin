import Darwin
import Foundation
import UniformTypeIdentifiers

public struct WebDownloader: Sendable {
    public static let defaultMaxDownloadBytes: Int64 = 250 * 1024 * 1024
    public static let defaultMaxRedirects: Int = 10

    public static let blockedExecutableExtensions: Set<String> = [
        "command", "sh", "bash", "zsh", "csh", "ksh",
        "app", "scpt", "scptd", "applescript", "terminal",
        "inetloc", "fileloc", "ftploc", "afploc", "mailloc", "vncloc", "webloc",
        "tool", "workflow", "wflow", "action", "caction", "service", "shortcut",
        "pkg", "mpkg", "dmg", "pkgproj", "xip", "iso", "img", "cdr", "sparseimage", "sparsebundle",
        "mobileconfig", "ipa", "appex", "framework", "xpc", "osax",
        "jar", "jnlp", "exe", "bat", "cmd", "msi", "ps1", "vbs", "js", "jse",
        "wsf", "hta", "lnk", "scr", "com", "reg", "cpl",
        "py", "rb", "pl", "php", "macho", "dylib", "bundle", "kext",
        "prefpane", "qlgenerator", "saver", "plugin",
        "html", "htm", "xhtml", "svg", "webarchive"
    ]

    public let maxDownloadBytes: Int64
    public let maxRedirects: Int
    public let configurationFactory: @Sendable () -> URLSessionConfiguration
    public let applyQuarantine: Bool

    public init(
        maxDownloadBytes: Int64 = WebDownloader.defaultMaxDownloadBytes,
        maxRedirects: Int = WebDownloader.defaultMaxRedirects,
        configurationFactory: (@Sendable () -> URLSessionConfiguration)? = nil,
        applyQuarantine: Bool = true
    ) {
        self.maxDownloadBytes = max(1, maxDownloadBytes)
        self.maxRedirects = max(0, maxRedirects)
        self.configurationFactory = configurationFactory ?? { Self.defaultSessionConfiguration() }
        self.applyQuarantine = applyQuarantine
    }

    public static func defaultSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return config
    }

    /// Checks whether a hostname or IP literal (including FQDN trailing dots,
    /// shorthand/decimal/octal/hex IPv4, and canonical/non-canonical/mapped IPv6)
    /// resolves syntactically to a loopback, link-local, multicast, or private address.
    /// Note: This is a syntactic/literal check; DNS-based rebinding or public DNS records
    /// pointing to private IPs are out of scope for a local desktop URL utility.
    public static func isPrivateOrLocalHost(_ host: String) -> Bool {
        var normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.hasPrefix("[") && normalized.hasSuffix("]") {
            normalized = String(normalized.dropFirst().dropLast())
        }
        while normalized.hasSuffix(".") {
            normalized.removeLast()
        }
        guard !normalized.isEmpty else { return true }

        if normalized == "localhost"
            || normalized.hasSuffix(".localhost")
            || normalized.hasSuffix(".local")
            || normalized == "local" {
            return true
        }

        // Strip IPv6 zone identifier if present (e.g., fe80::1%en0)
        let ipCandidate: String
        if let pctIdx = normalized.firstIndex(of: "%") {
            ipCandidate = String(normalized[..<pctIdx])
        } else {
            ipCandidate = normalized
        }

        // Parse IPv6 using POSIX inet_pton
        var v6Addr = in6_addr()
        if ipCandidate.contains(":"), ipCandidate.withCString({ inet_pton(AF_INET6, $0, &v6Addr) }) == 1 {
            return isPrivateIPv6(v6Addr)
        }

        // Parse IPv4 using POSIX inet_aton (matches macOS resolver for dotted-quad, shorthand 127.1, decimal, octal, hex)
        var v4Addr = in_addr()
        if ipCandidate.withCString({ inet_aton($0, &v4Addr) }) == 1 {
            return isPrivateIPv4(v4Addr)
        }

        return false
    }

    private static func isPrivateIPv4(_ addr: in_addr) -> Bool {
        let hostOrder = UInt32(bigEndian: addr.s_addr)
        let a = UInt8((hostOrder >> 24) & 0xFF)
        let b = UInt8((hostOrder >> 16) & 0xFF)
        if a == 0 || a == 10 || a == 127 { return true }
        if a == 100 && (64...127).contains(b) { return true } // CGNAT 100.64.0.0/10
        if a == 169 && b == 254 { return true }              // Link-local 169.254.0.0/16
        if a == 172 && (16...31).contains(b) { return true } // RFC1918 172.16.0.0/12
        if a == 192 && b == 168 { return true }              // RFC1918 192.168.0.0/16
        if a >= 224 { return true }                          // Multicast 224/4 & Reserved 240/4
        return false
    }

    private static func isPrivateIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return true }

        let allZero = bytes.allSatisfy { $0 == 0 }
        if allZero { return true } // ::

        let isLoopback = bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
        if isLoopback { return true } // ::1

        // fc00::/7 (Unique Local Address)
        if (bytes[0] & 0xFE) == 0xFC { return true }
        // fe80::/10 (Link-Local)
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }
        // ff00::/8 (Multicast)
        if bytes[0] == 0xFF { return true }

        // ::ffff:0:0/96 (IPv4-mapped IPv6)
        let isV4Mapped = bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
        if isV4Mapped {
            let v4NetworkOrder = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return isPrivateIPv4(in_addr(s_addr: v4NetworkOrder.bigEndian))
        }

        return false
    }

    public static func resolveSafeExtension(suggestedFilename: String?, mimeType: String?) -> String {
        if let suggested = suggestedFilename {
            let rawExt = (suggested as NSString).pathExtension.lowercased()
            let asciiExt = String(rawExt.unicodeScalars.filter {
                ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x61 && $0.value <= 0x7A)
            })
            if !asciiExt.isEmpty && asciiExt.count <= 16 && asciiExt != "download" {
                if blockedExecutableExtensions.contains(asciiExt) {
                    return "bin"
                }
                return asciiExt
            }
        }
        if let mime = mimeType,
           let utType = UTType(mimeType: mime),
           let preferred = utType.preferredFilenameExtension?.lowercased() {
            let asciiExt = String(preferred.unicodeScalars.filter {
                ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x61 && $0.value <= 0x7A)
            })
            if !asciiExt.isEmpty && !blockedExecutableExtensions.contains(asciiExt) {
                return asciiExt
            }
        }
        return "bin"
    }

    public static func formatByteLimit(_ bytes: Int64) -> String {
        if bytes >= 1024 * 1024 {
            return "\(bytes / (1024 * 1024)) MB"
        } else if bytes >= 1024 {
            return "\(bytes / 1024) KB"
        } else {
            return "\(bytes) bytes"
        }
    }

    public func download(from sourceURL: URL, to destinationFolder: URL) async throws -> URL {
        guard WebURLClassifier.isValidWebURL(sourceURL) else {
            throw ConversionError.unsupportedConversion(from: SourceCategory.from(url: sourceURL), to: .download)
        }
        try Task.checkCancellation()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lemonin_dl_\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: tempDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw ConversionError.fileWriteFailed(tempDir, reason: error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempFileURL = tempDir.appendingPathComponent("payload.tmp")
        guard FileManager.default.createFile(
            atPath: tempFileURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw ConversionError.fileWriteFailed(tempFileURL, reason: "Failed to create temporary download file.")
        }

        let sourceIsPrivate = sourceURL.host.map(Self.isPrivateOrLocalHost) ?? false
        let delegate = StreamingDownloadDelegate(
            initialScheme: sourceURL.scheme?.lowercased() ?? "https",
            sourceWasPrivate: sourceIsPrivate,
            maxRedirects: maxRedirects,
            maxDownloadBytes: maxDownloadBytes,
            tempFileURL: tempFileURL
        )

        let config = configurationFactory()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: sourceURL)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        let httpResponse: HTTPURLResponse = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request)
                delegate.attach(continuation: continuation, task: task)
                task.resume()
            }
        } onCancel: {
            delegate.cancelForTaskCancellation()
        }

        try Task.checkCancellation()

        guard let finalURL = httpResponse.url, WebURLClassifier.isValidWebURL(finalURL) else {
            throw ConversionError.encodingFailed(.download, reason: "Download response URL is not a valid HTTP(S) URL.")
        }

        // Apply web quarantine BEFORE moving into the destination folder (no TOCTOU window)
        if applyQuarantine {
            try Self.applyWebQuarantine(to: tempFileURL, dataURL: finalURL, originURL: sourceURL)
        }

        let suggestedRaw = httpResponse.suggestedFilename ?? finalURL.lastPathComponent
        let effectiveExt = Self.resolveSafeExtension(
            suggestedFilename: suggestedRaw,
            mimeType: httpResponse.mimeType
        )
        let rawBase = (suggestedRaw as NSString).deletingPathExtension
        let fallbackBase = URLConverter.safeBaseName(for: finalURL)
        let safeBase = URLConverter.sanitizeFilenameComponent(
            rawBase.isEmpty ? fallbackBase : rawBase,
            fallback: fallbackBase,
            maxUTF8Bytes: 120
        )

        let syntheticSource = URL(fileURLWithPath: "/tmp/\(safeBase).\(effectiveExt)")
        var destinationURL = FileNaming.makeUniqueDestinationURL(
            from: syntheticSource,
            targetExtension: effectiveExt,
            in: destinationFolder
        )

        var moved = false
        var moveError: Error?
        for _ in 0..<5 {
            do {
                try FileManager.default.moveItem(at: tempFileURL, to: destinationURL)
                moved = true
                break
            } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileWriteFileExistsError {
                destinationURL = FileNaming.makeUniqueDestinationURL(
                    from: syntheticSource,
                    targetExtension: effectiveExt,
                    in: destinationFolder
                )
                moveError = err
            } catch {
                moveError = error
                break
            }
        }

        guard moved else {
            throw ConversionError.fileWriteFailed(
                destinationURL,
                reason: moveError?.localizedDescription ?? "Failed to save downloaded file."
            )
        }

        return destinationURL
    }

    private static func applyWebQuarantine(to fileURL: URL, dataURL: URL, originURL: URL) throws {
        var mutableURL = fileURL
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
            kLSQuarantineAgentNameKey as String: AppIdentity.displayName,
            kLSQuarantineDataURLKey as String: dataURL,
            kLSQuarantineOriginURLKey as String: originURL,
            kLSQuarantineTimeStampKey as String: Date()
        ]
        do {
            try mutableURL.setResourceValues(values)
        } catch {
            throw ConversionError.fileWriteFailed(
                fileURL,
                reason: "Failed to apply macOS quarantine attribute: \(error.localizedDescription)"
            )
        }
    }
}

private final class StreamingDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let initialScheme: String
    private let sourceWasPrivate: Bool
    private let maxRedirects: Int
    private let maxDownloadBytes: Int64
    private let tempFileURL: URL

    private let lock = NSLock()
    private var continuation: CheckedContinuation<HTTPURLResponse, Error>?
    private weak var activeTask: URLSessionDataTask?
    private var fileHandle: FileHandle?
    private var httpResponse: HTTPURLResponse?
    private var redirectCount: Int = 0
    private var bytesWritten: Int64 = 0
    private var terminalError: Error?
    private var cancelledByCaller: Bool = false

    init(
        initialScheme: String,
        sourceWasPrivate: Bool,
        maxRedirects: Int,
        maxDownloadBytes: Int64,
        tempFileURL: URL
    ) {
        self.initialScheme = initialScheme
        self.sourceWasPrivate = sourceWasPrivate
        self.maxRedirects = maxRedirects
        self.maxDownloadBytes = maxDownloadBytes
        self.tempFileURL = tempFileURL
    }

    func attach(continuation: CheckedContinuation<HTTPURLResponse, Error>, task: URLSessionDataTask) {
        lock.lock()
        let alreadyCancelled = cancelledByCaller
        if alreadyCancelled {
            lock.unlock()
            task.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        self.activeTask = task
        lock.unlock()
    }

    func cancelForTaskCancellation() {
        lock.lock()
        cancelledByCaller = true
        let task = activeTask
        let cont = continuation
        continuation = nil
        closeHandleLocked()
        lock.unlock()

        task?.cancel()
        cont?.resume(throwing: CancellationError())
    }

    private func closeHandleLocked() {
        if let fh = fileHandle {
            try? fh.close()
            fileHandle = nil
        }
    }

    private func finishLocked(result: Result<HTTPURLResponse, Error>) -> CheckedContinuation<HTTPURLResponse, Error>? {
        closeHandleLocked()
        let cont = continuation
        continuation = nil
        return cont
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        redirectCount += 1
        let currentCount = redirectCount
        lock.unlock()

        if currentCount > maxRedirects {
            failWithError(
                ConversionError.encodingFailed(.download, reason: "Too many redirects (exceeded \(maxRedirects))."),
                task: task
            )
            completionHandler(nil)
            return
        }

        guard let nextURL = request.url, WebURLClassifier.isValidWebURL(nextURL) else {
            failWithError(
                ConversionError.encodingFailed(.download, reason: "Blocked redirect to non-HTTP(S) or invalid URL."),
                task: task
            )
            completionHandler(nil)
            return
        }

        let nextScheme = nextURL.scheme?.lowercased() ?? ""
        if initialScheme == "https" && nextScheme != "https" {
            failWithError(
                ConversionError.encodingFailed(.download, reason: "Blocked insecure HTTPS-to-HTTP redirect downgrade."),
                task: task
            )
            completionHandler(nil)
            return
        }

        if !sourceWasPrivate, let nextHost = nextURL.host, WebDownloader.isPrivateOrLocalHost(nextHost) {
            failWithError(
                ConversionError.encodingFailed(.download, reason: "Blocked redirect from public host to private/local address (\(nextHost))."),
                task: task
            )
            completionHandler(nil)
            return
        }

        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        if terminalError != nil || cancelledByCaller {
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        lock.unlock()

        guard let httpResp = response as? HTTPURLResponse else {
            failWithError(
                ConversionError.encodingFailed(.download, reason: "Download did not receive an HTTP(S) response."),
                task: dataTask
            )
            completionHandler(.cancel)
            return
        }

        guard (200...299).contains(httpResp.statusCode) else {
            failWithError(
                ConversionError.encodingFailed(.download, reason: "Download failed with HTTP status \(httpResp.statusCode)."),
                task: dataTask
            )
            completionHandler(.cancel)
            return
        }

        if httpResp.expectedContentLength > 0 && httpResp.expectedContentLength > maxDownloadBytes {
            failWithError(
                ConversionError.encodingFailed(
                    .download,
                    reason: "File size exceeds maximum allowed limit (\(WebDownloader.formatByteLimit(maxDownloadBytes)))."
                ),
                task: dataTask
            )
            completionHandler(.cancel)
            return
        }

        do {
            let handle = try FileHandle(forWritingTo: tempFileURL)
            lock.lock()
            self.httpResponse = httpResp
            self.fileHandle = handle
            lock.unlock()
            completionHandler(.allow)
        } catch {
            failWithError(
                ConversionError.fileWriteFailed(tempFileURL, reason: error.localizedDescription),
                task: dataTask
            )
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if terminalError != nil || cancelledByCaller {
            lock.unlock()
            dataTask.cancel()
            return
        }

        let nextTotal = bytesWritten + Int64(data.count)
        if nextTotal > maxDownloadBytes {
            let err = ConversionError.encodingFailed(
                .download,
                reason: "Downloaded file exceeded maximum allowed limit (\(WebDownloader.formatByteLimit(maxDownloadBytes)))."
            )
            terminalError = err
            let cont = finishLocked(result: .failure(err))
            lock.unlock()
            dataTask.cancel()
            cont?.resume(throwing: err)
            return
        }

        bytesWritten = nextTotal
        guard let handle = fileHandle else {
            lock.unlock()
            return
        }
        do {
            try handle.write(contentsOf: data)
            lock.unlock()
        } catch {
            let err = ConversionError.fileWriteFailed(tempFileURL, reason: error.localizedDescription)
            terminalError = err
            let cont = finishLocked(result: .failure(err))
            lock.unlock()
            dataTask.cancel()
            cont?.resume(throwing: err)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let wasCancelled = cancelledByCaller
        let priorErr = terminalError
        let resp = httpResponse
        let cont = finishLocked(result: .failure(CancellationError()))
        lock.unlock()

        guard let cont else { return }

        if wasCancelled {
            cont.resume(throwing: CancellationError())
            return
        }
        if let priorErr {
            cont.resume(throwing: priorErr)
            return
        }
        if let error {
            if (error as? URLError)?.code == .cancelled {
                cont.resume(throwing: CancellationError())
            } else {
                cont.resume(throwing: ConversionError.encodingFailed(.download, reason: error.localizedDescription))
            }
            return
        }
        if let resp {
            cont.resume(returning: resp)
        } else {
            cont.resume(throwing: ConversionError.encodingFailed(.download, reason: "Download finished without an HTTP(S) response."))
        }
    }

    private func failWithError(_ error: Error, task: URLSessionTask) {
        lock.lock()
        if terminalError == nil {
            terminalError = error
        }
        let errToSend = terminalError ?? error
        let cont = finishLocked(result: .failure(errToSend))
        lock.unlock()
        task.cancel()
        cont?.resume(throwing: errToSend)
    }
}
