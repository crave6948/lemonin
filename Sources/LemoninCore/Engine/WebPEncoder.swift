import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public enum WebPEncoder {
    
    @discardableResult
    public static func encode(
        cgImage: CGImage,
        to destinationURL: URL,
        quality: Double = 0.85
    ) async throws -> URL {
        let destDirectory = destinationURL.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: destDirectory) else {
            throw ConversionError.fileWriteFailed(destinationURL, reason: "Destination folder is not writable")
        }
        
        guard let binaryURL = resolveCWebPBinaryURL() else {
            throw ConversionError.encodingFailed(.webp, reason: "cwebp binary not found or not executable")
        }
        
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
        
        guard FileManager.default.fileExists(atPath: destinationURL.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path),
              let size = attrs[.size] as? UInt64, size > 0 else {
            throw ConversionError.fileWriteFailed(destinationURL, reason: "Output WebP file was not created or is empty")
        }
        
        return destinationURL
    }
    
    public static func resolveCWebPBinaryURL() -> URL? {
        var candidates: [URL] = []
        
        if let bundleResource = Bundle.main.resourceURL?.appendingPathComponent("bin/cwebp") {
            candidates.append(bundleResource)
        }
        if let bundleURL = Bundle.main.url(forResource: "cwebp", withExtension: nil, subdirectory: "bin") {
            candidates.append(bundleURL)
        }
        
        let fileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = fileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(repoRoot.appendingPathComponent("Resources/bin/cwebp"))
        
        let workingDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(workingDir.appendingPathComponent("Resources/bin/cwebp"))
        candidates.append(URL(fileURLWithPath: "Resources/bin/cwebp"))
        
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
