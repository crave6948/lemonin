import Foundation

/// Interaction style for multi-layer slice navigation.
public enum RadialMenuStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Style A: Sub-options fan out as an outer concentric ring around the hovered parent slice.
    case concentric = "concentric"
    /// Style B: The entire radial menu drills down into a sub-pie with a dedicated "Back" slice.
    case drillDown = "drillDown"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .concentric:
            return "Concentric Ring (Outer Layer)"
        case .drillDown:
            return "Drill-down Sub-pie (Step Inside)"
        }
    }

    public var detailDescription: String {
        switch self {
        case .concentric:
            return "Spreads sub-options as an outer ring around the hovered slice. Move cursor outward to select."
        case .drillDown:
            return "Transitions the radial menu into sub-options with a 'Back' slice to return to the main wheel."
        }
    }
}
