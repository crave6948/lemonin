import Foundation
import LemoninCore

struct PipelineBuilderHelperTests {
    static func runAll() throws {
        print("  Running PipelineBuilderHelperTests...")
        testIsAdvancedPipeline()
        testNormalizeSimpleModeSteps()
        testCompatibleNextSteps()
        testGenerateResultSummary()
        testCommandValidation()
        testMakeSimpleCommandConfig()
        print("  ✔ PipelineBuilderHelperTests passed.")
    }

    static func testIsAdvancedPipeline() {
        // Preset 1: webpToClipboard is Simple
        assert(PipelineBuilderHelper.isAdvancedPipeline(ConversionPipeline.webpToClipboard) == false,
               "webpToClipboard should be classified as simple")

        // Preset 2: imageToPdfAndReveal is Simple
        assert(PipelineBuilderHelper.isAdvancedPipeline(ConversionPipeline.imageToPdfAndReveal) == false,
               "imageToPdfAndReveal should be classified as simple")

        // Preset 4: webpToPngToJpegToClipboard is Simple (no intermediate saveOutput == true)
        assert(PipelineBuilderHelper.isAdvancedPipeline(ConversionPipeline.webpToPngToJpegToClipboard) == false,
               "webpToPngToJpegToClipboard should be classified as simple")

        // Preset 3: dualPngAndPdf is Advanced (intermediate convert has saveOutput: true followed by convert)
        assert(PipelineBuilderHelper.isAdvancedPipeline(ConversionPipeline.dualPngAndPdf) == true,
               "dualPngAndPdf should be classified as advanced")

        // Preset 5: videoRebuild is Advanced (isDirectOutput, custom workingDirectory)
        assert(PipelineBuilderHelper.isAdvancedPipeline(ConversionPipeline.videoRebuild) == true,
               "videoRebuild should be classified as advanced")

        // Non-zsh shell interpreter is Advanced
        var bashPipeline = ConversionPipeline.webpToClipboard
        bashPipeline.shellInterpreter = "/bin/bash"
        assert(PipelineBuilderHelper.isAdvancedPipeline(bashPipeline) == true,
               "Non-zsh interpreter should be classified as advanced")

        // Optional nil pipeline
        assert(PipelineBuilderHelper.isAdvancedPipeline(nil as ConversionPipeline?) == false,
               "nil pipeline should be classified as simple")
    }

    static func testNormalizeSimpleModeSteps() {
        // Case 1: [convert(png, save: true), convert(pdf, save: true)]
        let steps1: [PipelineStep] = [
            .convert(target: .png, saveOutput: true),
            .convert(target: .pdf, saveOutput: true)
        ]
        let norm1 = PipelineBuilderHelper.normalizeSimpleModeSteps(steps1)
        assert(norm1.count == 2)
        if case .convert(let t, let s) = norm1[0].kind {
            assert(t == .png && s == false, "Intermediate step should normalize to saveOutput == false")
        } else {
            assertionFailure("Expected convert step")
        }
        if case .convert(let t, let s) = norm1[1].kind {
            assert(t == .pdf && s == true, "Final step should normalize to saveOutput == true")
        } else {
            assertionFailure("Expected convert step")
        }

        // Case 2: [convert(png, save: true), action(copyToClipboard)]
        let steps2: [PipelineStep] = [
            .convert(target: .png, saveOutput: true),
            .action(.copyToClipboard)
        ]
        let norm2 = PipelineBuilderHelper.normalizeSimpleModeSteps(steps2)
        assert(norm2.count == 2)
        if case .convert(let t, let s) = norm2[0].kind {
            assert(t == .png && s == false, "Clipboard-only ending should normalize saveOutput to false")
        } else {
            assertionFailure("Expected convert step")
        }
        if case .action(let a) = norm2[1].kind {
            assert(a == .copyToClipboard)
        } else {
            assertionFailure("Expected action step")
        }

        // Case 3: [convert(png, save: false), action(revealInFinder)]
        let steps3: [PipelineStep] = [
            .convert(target: .png, saveOutput: false),
            .action(.revealInFinder)
        ]
        let norm3 = PipelineBuilderHelper.normalizeSimpleModeSteps(steps3)
        assert(norm3.count == 2)
        if case .convert(let t, let s) = norm3[0].kind {
            assert(t == .png && s == true, "RevealInFinder ending must normalize saveOutput to true")
        } else {
            assertionFailure("Expected convert step")
        }

        // Case 4: [convert(png, save: false), action(copyToClipboard), action(revealInFinder)]
        let steps4: [PipelineStep] = [
            .convert(target: .png, saveOutput: false),
            .action(.copyToClipboard),
            .action(.revealInFinder)
        ]
        let norm4 = PipelineBuilderHelper.normalizeSimpleModeSteps(steps4)
        assert(norm4.count == 3)
        if case .convert(let t, let s) = norm4[0].kind {
            assert(t == .png && s == true, "Multi-action with disk action must normalize saveOutput to true")
        } else {
            assertionFailure("Expected convert step")
        }
    }

    static func testCompatibleNextSteps() {
        // Empty steps with Image source
        let optEmpty = PipelineBuilderHelper.compatibleNextSteps(for: [], sourceCategories: [.image])
        assert(optEmpty.allowedFormats == SourceCategory.image.defaultTargetFormats)
        assert(optEmpty.allowedActions.isEmpty)
        assert(optEmpty.canAddCommand == true)
        assert(optEmpty.isTerminalActionOnly == false)

        // After action step (copyToClipboard)
        let stepsAction: [PipelineStep] = [
            .convert(target: .png, saveOutput: false),
            .action(.copyToClipboard)
        ]
        let optAction = PipelineBuilderHelper.compatibleNextSteps(for: stepsAction, sourceCategories: [.image])
        assert(optAction.allowedFormats.isEmpty, "No conversions allowed after terminal action")
        assert(optAction.allowedActions.contains(.revealInFinder))
        assert(optAction.allowedActions.contains(.openWithDefaultApp))
        assert(!optAction.allowedActions.contains(.copyToClipboard), "Should not allow duplicate action")
        assert(optAction.canAddCommand == false, "No command allowed after action")
        assert(optAction.isTerminalActionOnly == true)

        // After convert step (pdf)
        let stepsConvert: [PipelineStep] = [
            .convert(target: .pdf, saveOutput: true)
        ]
        let optConvert = PipelineBuilderHelper.compatibleNextSteps(for: stepsConvert, sourceCategories: [.pdf])
        assert(optConvert.allowedFormats.contains(.png))
        assert(optConvert.allowedFormats.contains(.jpeg))
        assert(!optConvert.allowedFormats.contains(.pdf), "Should not allow converting PDF to PDF")
        assert(!optConvert.allowedActions.isEmpty)
        assert(optConvert.canAddCommand == true)
        assert(optConvert.isTerminalActionOnly == false)

        // After runCommand step
        let cfg = PipelineBuilderHelper.makeSimpleCommandConfig(command: "echo {input}", targetExtension: "png")
        let stepsCmd: [PipelineStep] = [.runCommand(config: cfg)]
        let optCmd = PipelineBuilderHelper.compatibleNextSteps(for: stepsCmd, sourceCategories: [.image])
        assert(optCmd.allowedFormats == TargetFormat.allCases)
        assert(optCmd.allowedActions == PipelineAction.allCases)
        assert(optCmd.canAddCommand == true)
        assert(optCmd.isTerminalActionOnly == false)
    }

    static func testGenerateResultSummary() {
        // Empty steps
        let emptySummary = PipelineBuilderHelper.generateResultSummary(for: [])
        assert(!emptySummary.isEmpty)

        // Single convert + clipboard
        let steps1: [PipelineStep] = [
            .convert(target: .png, saveOutput: false),
            .action(.copyToClipboard)
        ]
        let summary1 = PipelineBuilderHelper.generateResultSummary(for: steps1)
        assert(summary1 == "Converts to PNG (temporary), copies to clipboard.",
               "Expected exact summary match, got: \(summary1)")

        // Single convert + reveal
        let steps2: [PipelineStep] = [
            .convert(target: .pdf, saveOutput: true),
            .action(.revealInFinder)
        ]
        let summary2 = PipelineBuilderHelper.generateResultSummary(for: steps2)
        assert(summary2 == "Saves PDF next to original file, reveals in Finder.",
               "Expected exact summary match, got: \(summary2)")

        // Custom command
        let cfg = PipelineBuilderHelper.makeSimpleCommandConfig(command: "ffmpeg -i {input} {output}", targetExtension: "mp4")
        let steps3: [PipelineStep] = [.runCommand(config: cfg)]
        let summary3 = PipelineBuilderHelper.generateResultSummary(for: steps3)
        assert(summary3 == "Runs custom command.",
               "Expected exact summary match, got: \(summary3)")
    }

    static func testCommandValidation() {
        // Empty command
        let emptyRes = PipelineBuilderHelper.validateCommandTemplate("")
        assert(emptyRes.isValid == false)
        assert(emptyRes.isMissingInput == false)
        assert(emptyRes.warningMessage != nil)

        // Whitespace command
        let wsRes = PipelineBuilderHelper.validateCommandTemplate("   \n\t  ")
        assert(wsRes.isValid == false)
        assert(wsRes.isMissingInput == false)

        // Missing {input}
        let missingInputRes = PipelineBuilderHelper.validateCommandTemplate("ffmpeg -i test.mp4 out.mp4")
        assert(missingInputRes.isValid == false)
        assert(missingInputRes.isMissingInput == true)
        assert(missingInputRes.warningMessage?.contains("{input}") == true)

        // Valid command
        let validRes = PipelineBuilderHelper.validateCommandTemplate("ffmpeg -i {input} -vf scale=640:-1 {output}")
        assert(validRes.isValid == true)
        assert(validRes.isMissingInput == false)
        assert(validRes.warningMessage == nil)
    }

    static func testMakeSimpleCommandConfig() {
        // With extension
        let cfg1 = PipelineBuilderHelper.makeSimpleCommandConfig(
            command: "ffmpeg -i {input} {output}",
            targetExtension: "mp4"
        )
        assert(cfg1.command == "ffmpeg -i {input} {output}")
        assert(cfg1.isDirectOutput == false)
        assert(cfg1.customArguments == "")
        assert(cfg1.expectedOutputPath == "{filename}_output.mp4")
        assert(cfg1.workingDirectory == nil)
        assert(cfg1.onErrorCommand == nil)

        // With leading dot in extension
        let cfg2 = PipelineBuilderHelper.makeSimpleCommandConfig(
            command: "cwebp {input} -o {output}",
            targetExtension: ".webp"
        )
        assert(cfg2.expectedOutputPath == "{filename}_output.webp")

        // Without extension
        let cfg3 = PipelineBuilderHelper.makeSimpleCommandConfig(
            command: "optipng {input}",
            targetExtension: nil
        )
        assert(cfg3.expectedOutputPath == nil)
        assert(cfg3.isDirectOutput == false)
    }
}
