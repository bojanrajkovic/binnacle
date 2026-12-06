import SwiftUI

/// A divider above a pane that you drag up or down to change the pane's height.
public struct ResizeHandle: View {
    @Binding var height: Double
    let range: ClosedRange<Double>
    @State private var heightAtStart: Double?

    public init(height: Binding<Double>, range: ClosedRange<Double>) {
        _height = height
        self.range = range
    }

    public var body: some View {
        Divider()
            .overlay {
                // A taller strip than the 1 pt line, so the handle is easy to grab.
                Color.clear
                    .frame(height: 8)
                    .contentShape(Rectangle())
                    .pointerStyle(.rowResize)
                    .gesture(
                        DragGesture(coordinateSpace: .global)
                            .onChanged { drag in
                                let start = heightAtStart ?? height
                                heightAtStart = start
                                // Dragging up makes the pane below taller.
                                height = min(max(start - drag.translation.height, range.lowerBound), range.upperBound)
                            }
                            .onEnded { _ in heightAtStart = nil })
            }
            .accessibilityHidden(true)
    }
}
