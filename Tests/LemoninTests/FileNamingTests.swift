import Foundation
import LemoninCore

struct FileNamingTests {
    static func runAll() throws {
        print("  Running FileNamingTests...")
        try testNonExistingFile()
        try testCollisionHandling()
        print("  ✔ FileNamingTests passed.")
    }

    static func testNonExistingFile() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let sourceURL = tempDir.appendingPathComponent("sample_image.png")
        
        let destination = FileNaming.makeUniqueDestinationURL(
            from: sourceURL,
            targetExtension: "pdf",
            in: tempDir
        )
        
        assert(destination.lastPathComponent == "sample_image.pdf", "Expected sample_image.pdf, got \(destination.lastPathComponent)")
        assert(destination.pathExtension == "pdf", "Expected extension pdf, got \(destination.pathExtension)")
    }

    static func testCollisionHandling() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }
        
        // Create an existing file
        let existingPDF = tempDir.appendingPathComponent("document.pdf")
        try "test".write(to: existingPDF, atomically: true, encoding: .utf8)
        
        let sourceURL = tempDir.appendingPathComponent("document.png")
        let destination = FileNaming.makeUniqueDestinationURL(
            from: sourceURL,
            targetExtension: "pdf",
            in: tempDir
        )
        
        assert(destination.lastPathComponent == "document (1).pdf", "Expected document (1).pdf, got \(destination.lastPathComponent)")
    }
}
