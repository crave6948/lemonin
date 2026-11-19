import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Shared internal encoder for converting CGImage to WebP using the bundled `cwebp` subprocess.
public enum WebPEncoder {
    
    /// Encodes a CGImage to a WebP file at destinationURL using the bundled `cwebp` binary.
    ///
    /// - Parameters:
    ///   - cgImage: The source image to encode.
    ///   - destinationURL: Target file URL for the output .webp file.
    ///   - quality: Compression quality (0.0 to 1.0, default: 0.85).
    /// - Returns: The written destination URL.
    /// - Throws: `ConversionError` if destination directory is unwritable, binary is missing, or encoding fails.
    @discardableResult
    public static func encode(
        cgImage: CGImage,
        to destinationURL: URL,
        quality: Double = 0.85
    ) async throws -> URL {
        // 1. Verify that the destination directory is writable
        let destDirectory = destinationURL.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: destDirectory) else {
            throw ConversionError.fileWriteFailed(destinationURL, reason: "Destination folder is not writable")
        }
        
        // 2. Resolve cwebp executable binary
        guard let binaryURL = resolveCWebPBinaryURL() else {
            throw ConversionError.encodingFailed(.webp, reason: "cwebp binary not found or not executable")
        }
        
        // 3. Write intermediate PNG to temporary directory
        let tempPNGURL = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_webp_\(UUID().uuidString).png")
        defer {
            try? FileManager.default.removeItem(at: tempPNGURL)
        }
        
        guard let pngDestination = CGImageDestinationCreateWithURL(
            tempPNGURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ConversionError.encodingFailed(.webp, reason: "Failed to initialize temporary image destination")
        }
        
        CGImageDestinationAddImage(pngDestination, cgImage, nil)
        guard CGImageDestinationFinalize(pngDestination) else {
            throw ConversionError.encodingFailed(.webp, reason: "Failed to write temporary image data")
        }
        
        // 4. Configure subprocess execution
        let process = Process()
        process.executableURL = binaryURL
        
        let clampedQuality = Int((max(0.0, min(1.0, quality)) * 100.0).rounded())
        process.arguments = [
            "-q", "\(clampedQuality)",
            "-metadata", "none",
            "-quiet",
            "-o", destinationURL.path,
            "--",
            tempPNGURL.path
        ]
        
        process.standardOutput = FileHandle.nullDevice
        let errorPipe = Pipe()
        process.standardError = errorPipe
        
        // 5. Run process asynchronously without blocking concurrency threads
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { proc in
                proc.terminationHandler = nil
                let status = proc.terminationStatus
                if status == 0 {
                    continuation.resume()
                } else {
                    let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                    let errorMsg = String(data: errorData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let message = errorMsg.isEmpty ? "cwebp subprocess exited with code \(status)" : errorMsg
                    continuation.resume(throwing: ConversionError.encodingFailed(.webp, reason: message))
                }
            }
            
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: ConversionError.encodingFailed(.webp, reason: error.localizedDescription))
            }
        }
        
        // 6. Verify that destination file was created and is non-empty
        guard FileManager.default.fileExists(atPath: destinationURL.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path),
              let size = attrs[.size] as? UInt64, size > 0 else {
            throw ConversionError.fileWriteFailed(destinationURL, reason: "Output WebP file was not created or is empty")
        }
        
        return destinationURL
    }
    
    /// Resolves the URL of the executable `cwebp` binary.
    ///
    /// Search precedence:
    /// 1. App Bundle resources (`bin/cwebp`)
    /// 2. Source file relative path (`Resources/bin/cwebp`)
    /// 3. Working directory relative path (`Resources/bin/cwebp`)
    /// 4. System fallbacks (`/opt/homebrew/bin/cwebp`, `/usr/local/bin/cwebp`)
    public static func resolveCWebPBinaryURL() -> URL? {
        var candidates: [URL] = []
        
        // 1. Bundle resources
        if let bundleResource = Bundle.main.resourceURL?.appendingPathComponent("bin/cwebp") {
            candidates.append(bundleResource)
        }
        if let bundleURL = Bundle.main.url(forResource: "cwebp", withExtension: nil, subdirectory: "bin") {
            candidates.append(bundleURL)
        }
        
        // 2. Relative to this source file
        let fileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = fileURL
            .deletingLastPathComponent() // Engine
            .deletingLastPathComponent() // LemoninCore
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // Repo root
        candidates.append(repoRoot.appendingPathComponent("Resources/bin/cwebp"))
        
        // 3. Relative to working directory
        let workingDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(workingDir.appendingPathComponent("Resources/bin/cwebp"))
        candidates.append(URL(fileURLWithPath: "Resources/bin/cwebp"))
        
        // 4. System paths fallback
        candidates.append(URL(fileURLWithPath: "/opt/homebrew/bin/cwebp"))
        candidates.append(URL(fileURLWithPath: "/usr/local/bin/cwebp"))
        
        for candidate in candidates {
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        
        return nil
    }
}
