import Foundation

public enum SubSliceAction: Sendable, Equatable {
    case separateConvert(TargetFormat)
    case mergePDF
    case customPipeline(String)
    case previousPage
    case nextPage
    case custom(identifier: String)
}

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

    public static let backSlice = SubSliceOption(
        id: "sub_nav_back",
        displayName: "Back",
        systemImageName: "arrow.uturn.backward",
        action: .custom(identifier: "nav_back")
    )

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

public protocol SliceSubOptionsProvider: Sendable {
    func subOptions(
        for item: LemonSliceItem,
        sourceURLs: [URL],
        pageIndex: Int,
        pageSize: Int
    ) -> (options: [SubSliceOption], totalPages: Int)
}

extension SliceSubOptionsProvider {
    public func subOptions(for item: LemonSliceItem, sourceURLs: [URL]) -> [SubSliceOption] {
        return subOptions(for: item, sourceURLs: sourceURLs, pageIndex: 0, pageSize: 4).options
    }
}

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

            if safePage > 0 {
                result.append(.prevPage)
            }

            for p in pagePipelines {
                result.append(SubSliceOption(
                    id: "sub_pipe_\(p.id)",
                    displayName: p.name,
                    systemImageName: p.icon,
                    action: .customPipeline(p.id)
                ))
            }

            if safePage < totalPages - 1 {
                result.append(.nextPage)
            }

            return (options: result, totalPages: totalPages)

        case .pipeline, .previousPage, .nextPage:
            return (options: [], totalPages: 0)
        }
    }
}
