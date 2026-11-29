import Foundation

public enum LemonSliceItem: Identifiable, Sendable, Equatable {
    case format(TargetFormat)
    case pipeline(ConversionPipeline)
    case pipelinesHub(count: Int)
    case previousPage
    case nextPage

    public var id: String {
        switch self {
        case .format(let fmt): return "fmt_\(fmt.rawValue)"
        case .pipeline(let p): return "pipe_\(p.id)"
        case .pipelinesHub: return "hub_pipelines"
        case .previousPage: return "nav_prev"
        case .nextPage: return "nav_next"
        }
    }

    public var displayName: String {
        switch self {
        case .format(let fmt): return fmt.displayName
        case .pipeline(let p): return p.name
        case .pipelinesHub(let count): return count > 0 ? "Pipelines (\(count))" : "Pipelines"
        case .previousPage: return "← Prev"
        case .nextPage: return "Next →"
        }
    }

    public var systemImageName: String {
        switch self {
        case .format(let fmt): return fmt.systemImageName
        case .pipeline(let p): return p.icon
        case .pipelinesHub: return "bolt.horizontal.fill"
        case .previousPage: return "chevron.left"
        case .nextPage: return "chevron.right"
        }
    }

    public var isPaginationControl: Bool {
        self == .previousPage || self == .nextPage
    }
}
