import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import AVFoundation
import LemoninCore

public struct RealFileSampleTests {
    public static func runAll() async throws {
        print("  Running RealFileSampleTests with real sample files...")
        
        let fileManager = FileManager.default
        let currentDir = URL(fileURLWithPath: fileManager.currentDirectoryPath)
        let samplesInputDir = currentDir.appendingPathComponent("samples/input")
        let samplesOutputDir = currentDir.appendingPathComponent("samples/output")
        
        guard fileManager.fileExists(atPath: samplesInputDir.path) else {
            print("  ℹ️ samples/input directory not found. Skipping real sample conversion tests.")
            return
        }
        
        try fileManager.createDirectory(at: samplesOutputDir, withIntermediateDirectories: true)
        
        let engine = ConversionEngine()
        var testCount = 0
        var successCount = 0
        
        // Find all sample input files, ignoring hidden files
        let contents = try fileManager.contentsOfDirectory(at: samplesInputDir, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        
        guard !contents.isEmpty else {
            print("  ℹ️ samples/input is empty. Skipping real sample conversion tests.")
            return
        }
        
        print("    Found \(contents.count) real sample file(s) in samples/input:")
        for file in contents {
            let attrs = try? fileManager.attributesOfItem(atPath: file.path)
            let size = attrs?[.size] as? UInt64 ?? 0
            print("      • \(file.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))")
        }
        
        for sourceURL in contents {
            let availableTargets = engine.availableTargets(for: sourceURL)
            print("\n    ▶ Testing conversions for \(sourceURL.lastPathComponent):")
            print("      Available target formats: \(availableTargets.map { $0.displayName }.joined(separator: ", "))")
            
            for target in availableTargets {
                testCount += 1
                let startTime = Date()
                do {
                    let outputURL = try await engine.convert(
                        from: sourceURL,
                        to: target,
                        destinationFolder: samplesOutputDir
                    )
                    
                    let duration = Date().timeIntervalSince(startTime)
                    
                    // Verify output file existence and non-zero size
                    guard fileManager.fileExists(atPath: outputURL.path) else {
                        print("      ❌ [\(target.displayName)] Conversion reported success but output file missing: \(outputURL.path)")
                        continue
                    }
                    
                    let attrs = try fileManager.attributesOfItem(atPath: outputURL.path)
                    guard let fileSize = attrs[.size] as? UInt64, fileSize > 0 else {
                        print("      ❌ [\(target.displayName)] Output file is empty (0 bytes): \(outputURL.lastPathComponent)")
                        continue
                    }
                    
                    let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file)
                    let durationStr = String(format: "%.2fs", duration)
                    print("      ✔ [\(target.displayName)] -> \(outputURL.lastPathComponent) (\(sizeStr), \(durationStr))")
                    successCount += 1
                } catch let error as ConversionError {
                    // Silent videos naturally do not have an audio track for M4A extraction
                    if target == .m4a, case .encodingFailed(_, let reason) = error, reason.contains("No audio track") {
                        print("      ✔ [\(target.displayName)] Expected error handled: \(reason)")
                        successCount += 1
                    } else {
                        print("      ❌ [\(target.displayName)] Failed: \(error)")
                    }
                } catch {
                    print("      ❌ [\(target.displayName)] Failed: \(error)")
                }
            }
        }
        
        print("\n    Real Sample Test Summary: \(successCount)/\(testCount) conversions passed.")
        guard successCount == testCount else {
            fatalError("Some real sample conversions failed: \(successCount)/\(testCount) passed.")
        }
        print("  ✔ RealFileSampleTests passed.")
    }
}
