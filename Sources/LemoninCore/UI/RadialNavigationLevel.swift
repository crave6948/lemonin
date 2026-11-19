import Foundation

/// Navigation state of the radial menu supporting sub-layers and pagination.
public enum RadialNavigationLevel: Sendable, Equatable {
    /// Main level displaying top-level formats and the single Pipelines Hub slice.
    case main
    /// Sub-layer active after dwelling on a parent slice (PDF or Pipelines Hub).
    case subLayer(
        parentIndex: Int,
        parentItem: LemonSliceItem,
        subOptions: [SubSliceOption],
        pageIndex: Int,
        totalPages: Int
    )
}
