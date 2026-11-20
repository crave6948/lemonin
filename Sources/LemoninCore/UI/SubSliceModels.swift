import Foundation

/// Action executed when a Layer 2 sub-slice is selected or dropped upon.
public enum SubSliceAction: Sendable, Equatable {
    /// Standard 1:1 separate conversion for each input file.
    case separateConvert(TargetFormat)
    /// Merges all input files into a single master PDF.
    case mergePDF
    /// Custom conversion pipeline.
    case customPipeline(String)
    /// Navigate to previous page in paginated sub-layer.
    case previousPage
    /// Navigate to next page in paginated sub-layer.
    case nextPage
    /// Extensible custom action identifier.
    case custom(identifier: String)
}

/// Represents a secondary-layer slice option (Layer 2).
public struct SubSliceOption: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let systemImageName: String
    public let action: SubSliceAction

    public init(
        id: String,
        displayName: String,
        systemImageName: String,
        action: SubSliceAction
    ) {
        self.id = id
        self.displayName = displayName
        self.systemImageName = systemImageName
        self.action = action
    }

    /// Pre-defined standard options for Stage 9 PDF multi-file conversions.
    public static let pdfSingle = SubSliceOption(
        id: "sub_pdf_single",
        displayName: "1/pdf",
        systemImageName: "doc.badge.plus",
        action: .separateConvert(.pdf)
    )

    public static let pdfMerge = SubSliceOption(
        id: "sub_pdf_merge",
        displayName: "All/pdf",
        systemImageName: "doc.on.doc",
        action: .mergePDF
    )

    /// Pre-defined Back navigation slice for Style B (Drill-down).
    public static let backSlice = SubSliceOption(
        id: "sub_nav_back",
        displayName: "Back",
        systemImageName: "arrow.uturn.backward",
        action: .custom(identifier: "nav_back")
    )

    /// Pagination Controls for Sub-layers
    public static let prevPage = SubSliceOption(
        id: "sub_nav_prev",
        displayName: "← Prev",
        systemImageName: "chevron.left",
        action: .previousPage
    )

    public static let nextPage = SubSliceOption(
        id: "sub_nav_next",
        displayName: "Next →",
        systemImageName: "chevron.right",
        action: .nextPage
    )
}

/// Protocol providing sub-layer slice options for radial items with pagination support.
public protocol SliceSubOptionsProvider: Sendable {
    /// Returns secondary sub-options for a given slice item, dragged URLs, and current pagination page.
    func subOptions(
        for item: LemonSliceItem,
        sourceURLs: [URL],
        pageIndex: Int,
        pageSize: Int
    ) -> (options: [SubSliceOption], totalPages: Int)
}

extension SliceSubOptionsProvider {
    /// Backward-compatible convenience accessor returning first page with default page size 4.
    public func subOptions(for item: LemonSliceItem, sourceURLs: [URL]) -> [SubSliceOption] {
        return subOptions(for: item, sourceURLs: sourceURLs, pageIndex: 0, pageSize: 4).options
    }
}

/// Default implementation providing Stage 9 sub-options and paginated pipeline options.
public struct DefaultSliceSubOptionsProvider: SliceSubOptionsProvider {
    public let pipelines: [ConversionPipeline]

    public init(pipelines: [ConversionPipeline] = []) {
        self.pipelines = pipelines
    }

    public func subOptions(
        for item: LemonSliceItem,
        sourceURLs: [URL],
        pageIndex: Int,
        pageSize: Int
    ) -> (options: [SubSliceOption], totalPages: Int) {
        switch item {
        case .format(let format):
            let supportsPDFMerge = sourceURLs.count > 1 && sourceURLs.allSatisfy { url in
                let category = SourceCategory.from(url: url)
                return category == .image || category == .pdf
            }
            if format == .pdf && supportsPDFMerge {
                return (options: [.pdfSingle, .pdfMerge], totalPages: 1)
            }
            return (options: [], totalPages: 0)

        case .pipelinesHub:
            guard !pipelines.isEmpty else {
                return (options: [], totalPages: 0)
            }
            let totalPages = max(1, Int(ceil(Double(pipelines.count) / Double(pageSize))))
            let safePage = min(max(0, pageIndex), totalPages - 1)
            let startIndex = safePage * pageSize
            let endIndex = min(startIndex + pageSize, pipelines.count)
            let pagePipelines = Array(pipelines[startIndex..<endIndex])

            var result: [SubSliceOption] = []

            // Add previous page button if not on first page
            if safePage > 0 {
                result.append(.prevPage)
            }

            // Add pipeline items for the current page
            for p in pagePipelines {
                result.append(SubSliceOption(
                    id: "sub_pipe_\(p.id)",
                    displayName: p.name,
                    systemImageName: p.icon,
                    action: .customPipeline(p.id)
                ))
            }

            // Add next page button if not on last page
            if safePage < totalPages - 1 {
                result.append(.nextPage)
            }

            return (options: result, totalPages: totalPages)

        case .pipeline:
            return (options: [], totalPages: 0)
        }
    }
}
