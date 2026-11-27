import Foundation

public enum RadialNavigationLevel: Sendable, Equatable {
    case main
    case subLayer(
        parentIndex: Int,
        parentItem: LemonSliceItem,
        subOptions: [SubSliceOption],
        pageIndex: Int,
        totalPages: Int
    )
}
