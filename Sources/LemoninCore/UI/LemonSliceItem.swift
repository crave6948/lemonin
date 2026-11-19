import Foundation

/// Item representing a radial slice option: either a direct TargetFormat, a custom ConversionPipeline, or a consolidated Pipelines Hub.
public enum LemonSliceItem: Identifiable, Sendable, Equatable {
    case format(TargetFormat)
    case pipeline(ConversionPipeline)
    case pipelinesHub(count: Int)

    public var id: String {
        switch self {
        case .format(let fmt): return "fmt_\(fmt.rawValue)"
        case .pipeline(let p): return "pipe_\(p.id)"
        case .pipelinesHub: return "hub_pipelines"
        }
    }

    public var displayName: String {
        switch self {
        case .format(let fmt): return fmt.displayName
        case .pipeline(let p): return p.name
        case .pipelinesHub(let count): return count > 0 ? "Pipelines (\(count))" : "Pipelines"
        }
    }

    public var systemImageName: String {
        switch self {
        case .format(let fmt): return fmt.systemImageName
        case .pipeline(let p): return p.icon
        case .pipelinesHub: return "bolt.horizontal.fill"
        }
    }
}
