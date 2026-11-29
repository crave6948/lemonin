import Foundation
import LemoninCore

struct FileTypeTests {
    static func runAll() throws {
        print("  Running FileTypeTests...")
        testImageCategoryDetection()
        testPdfCategoryDetection()
        testVideoCategoryDetection()
        testDefaultSlices()
        testExtensionMatching()
        print("  ✔ FileTypeTests passed.")
    }

    static func testImageCategoryDetection() {
        let pngURL = URL(fileURLWithPath: "/path/to/cat.png")
        let jpgURL = URL(fileURLWithPath: "/path/to/dog.jpg")
        let heicURL = URL(fileURLWithPath: "/path/to/shot.heic")
        
        assert(SourceCategory.from(url: pngURL) == .image)
        assert(SourceCategory.from(url: jpgURL) == .image)
        assert(SourceCategory.from(url: heicURL) == .image)
    }

    static func testPdfCategoryDetection() {
        let pdfURL = URL(fileURLWithPath: "/path/to/invoice.pdf")
        assert(SourceCategory.from(url: pdfURL) == .pdf)
    }

    static func testVideoCategoryDetection() {
        let videoURL = URL(fileURLWithPath: "/path/to/screen_recording.mov")
        let gifURL = URL(fileURLWithPath: "/path/to/animation.gif")
        assert(SourceCategory.from(url: videoURL) == .video)
        assert(SourceCategory.from(url: gifURL) == .video, "GIF must be categorized under .video")
    }

    static func testDefaultSlices() {
        let imageSlices = SourceCategory.image.defaultTargetFormats
        assert(imageSlices == SourceCategory.image.allPossibleTargetFormats, "Image default slices must match allPossibleTargetFormats")
        assert(imageSlices.contains(.pdf))
        assert(imageSlices.contains(.webp))
        assert(imageSlices.contains(.jpeg))
        assert(imageSlices.contains(.heic), "Image default slices must include .heic")
        assert(imageSlices.contains(.gif), "Image default slices must include .gif")
        assert(!imageSlices.contains(.mp4), "Image slices must not include .mp4")
        
        let videoSlices = SourceCategory.video.defaultTargetFormats
        assert(videoSlices.contains(.m4a))
        assert(videoSlices.contains(.mp4))
        assert(videoSlices.contains(.gif))
    }

    static func testExtensionMatching() {
        assert(TargetFormat.jpeg.matches(fileExtension: "jpg"))
        assert(TargetFormat.jpeg.matches(fileExtension: "jpeg"))
        assert(TargetFormat.jpeg.matches(fileExtension: "JPG"))
        assert(TargetFormat.jpeg.matches(fileExtension: "JPEG"))
        assert(!TargetFormat.jpeg.matches(fileExtension: "png"))

        assert(TargetFormat.tiff.matches(fileExtension: "tif"))
        assert(TargetFormat.tiff.matches(fileExtension: "tiff"))
        assert(TargetFormat.tiff.matches(fileExtension: "TIF"))
        assert(TargetFormat.tiff.matches(fileExtension: "TIFF"))
        assert(!TargetFormat.tiff.matches(fileExtension: "pdf"))

        assert(TargetFormat.png.matches(fileExtension: "png"))
        assert(TargetFormat.pdf.matches(fileExtension: "pdf"))
        assert(TargetFormat.webp.matches(fileExtension: "webp"))
        assert(TargetFormat.m4a.matches(fileExtension: "m4a"))
        assert(TargetFormat.mp4.matches(fileExtension: "mp4"))
        assert(TargetFormat.gif.matches(fileExtension: "gif"))
    }
}
