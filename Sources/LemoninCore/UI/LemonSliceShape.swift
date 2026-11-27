import SwiftUI

public struct LemonSliceShape: Shape, Sendable {
    public var startAngle: Angle
    public var endAngle: Angle
    public var innerRadius: CGFloat
    public var outerRadius: CGFloat

    public typealias AnimatableData = AnimatablePair<
        AnimatablePair<Double, Double>,
        AnimatablePair<CGFloat, CGFloat>
    >

    public var animatableData: AnimatableData {
        get {
            AnimatablePair(
                AnimatablePair(startAngle.degrees, endAngle.degrees),
                AnimatablePair(innerRadius, outerRadius)
            )
        }
        set {
            startAngle = Angle(degrees: newValue.first.first)
            endAngle = Angle(degrees: newValue.first.second)
            innerRadius = newValue.second.first
            outerRadius = newValue.second.second
        }
    }

    public init(
        startAngle: Angle,
        endAngle: Angle,
        innerRadius: CGFloat = 42.0,
        outerRadius: CGFloat = 120.0
    ) {
        self.startAngle = startAngle
        self.endAngle = endAngle
        self.innerRadius = innerRadius
        self.outerRadius = outerRadius
    }

    public func path(in rect: CGRect) -> Path {
        guard outerRadius > innerRadius + 0.5,
              endAngle.degrees > startAngle.degrees + 0.1 else {
            return Path()
        }

        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)

        path.addArc(
            center: center,
            radius: outerRadius,
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: false
        )

        path.addArc(
            center: center,
            radius: innerRadius,
            startAngle: endAngle,
            endAngle: startAngle,
            clockwise: true
        )

        path.closeSubpath()
        return path
    }
}

/// Open outer rim arc shape used for `D1 · Outer Rim Arc Sweep` dwell progress indicators.
public struct LemonRimArcShape: Shape, Sendable {
    public var startAngle: Angle
    public var endAngle: Angle
    public var radius: CGFloat

    public typealias AnimatableData = AnimatablePair<
        AnimatablePair<Double, Double>,
        CGFloat
    >

    public var animatableData: AnimatableData {
        get {
            AnimatablePair(
                AnimatablePair(startAngle.degrees, endAngle.degrees),
                radius
            )
        }
        set {
            startAngle = Angle(degrees: newValue.first.first)
            endAngle = Angle(degrees: newValue.first.second)
            radius = newValue.second
        }
    }

    public init(
        startAngle: Angle,
        endAngle: Angle,
        radius: CGFloat
    ) {
        self.startAngle = startAngle
        self.endAngle = endAngle
        self.radius = radius
    }

    public func path(in rect: CGRect) -> Path {
        guard radius > 0.5,
              endAngle.degrees > startAngle.degrees + 0.1 else {
            return Path()
        }

        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        path.addArc(
            center: center,
            radius: radius,
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: false
        )
        return path
    }
}
