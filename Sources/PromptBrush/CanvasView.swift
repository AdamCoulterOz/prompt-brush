import SwiftUI

/// Displays the current image with the mask overlay, and turns drags into brush strokes
/// or rectangle selections. All stroke geometry is stored in image-pixel coordinates so
/// zoom never distorts the mask.
struct CanvasView: View {
    @EnvironmentObject var state: AppState
    @State private var livePoints: [CGPoint] = []      // image coords, in-progress brush
    @State private var rectStartImage: CGPoint?
    @State private var rectCurrentImage: CGPoint?
    @State private var hoverView: CGPoint?             // view coords

    var body: some View {
        Group {
            if let image = state.current {
                ScrollView([.horizontal, .vertical]) {
                    canvas(for: image)
                        .padding(24)
                }
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "paintbrush.pointed")
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
            Text("Generate an image, or start from your own:")
                .foregroundStyle(.secondary)
            HStack {
                Button("Open Image…") { state.openImagePanel() }
                Text("· drop a file · paste (⌘V)").foregroundStyle(.tertiary)
            }
        }
    }

    private func canvas(for image: CGImage) -> some View {
        let zoom = CGFloat(state.zoom)
        let width = CGFloat(image.width) * zoom
        let height = CGFloat(image.height) * zoom
        return ZStack(alignment: .topLeading) {
            CheckerboardBackground()
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(zoom >= 3 ? .none : .high)
            if let overlay = state.maskOverlay {
                Image(decorative: overlay, scale: 1)
                    .resizable()
                    .opacity(0.42)
                    .allowsHitTesting(false)
            }
            liveLayer(zoom: zoom)
                .allowsHitTesting(false)
            cursorLayer(zoom: zoom)
                .allowsHitTesting(false)
        }
        .frame(width: width, height: height)
        .overlay(Rectangle().strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1))
        .gesture(dragGesture(zoom: zoom, image: image))
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hoverView = point
            case .ended: hoverView = nil
            }
        }
    }

    /// In-progress stroke / rubber-band rectangle, drawn in view space.
    private func liveLayer(zoom: CGFloat) -> some View {
        Canvas { context, _ in
            let color = state.tool == .erase
                ? Color.blue.opacity(0.4)
                : Color.red.opacity(0.42)
            if livePoints.count >= 1 {
                var path = Path()
                let first = CGPoint(x: livePoints[0].x * zoom, y: livePoints[0].y * zoom)
                if livePoints.count == 1 {
                    let d = state.brushSize * zoom
                    path.addEllipse(in: CGRect(
                        x: first.x - d / 2, y: first.y - d / 2, width: d, height: d))
                    context.fill(path, with: .color(color))
                } else {
                    path.move(to: first)
                    for point in livePoints.dropFirst() {
                        path.addLine(to: CGPoint(x: point.x * zoom, y: point.y * zoom))
                    }
                    context.stroke(path, with: .color(color), style: StrokeStyle(
                        lineWidth: state.brushSize * zoom, lineCap: .round, lineJoin: .round))
                }
            }
            if let start = rectStartImage, let end = rectCurrentImage {
                let rect = CGRect(
                    x: min(start.x, end.x) * zoom, y: min(start.y, end.y) * zoom,
                    width: abs(end.x - start.x) * zoom, height: abs(end.y - start.y) * zoom)
                context.fill(Path(rect), with: .color(Color.red.opacity(0.3)))
                context.stroke(Path(rect), with: .color(.red), lineWidth: 1.5)
            }
        }
    }

    /// Brush-size circle following the pointer.
    private func cursorLayer(zoom: CGFloat) -> some View {
        Canvas { context, _ in
            guard let hover = hoverView, state.tool != .rect else { return }
            let d = state.brushSize * zoom
            let rect = CGRect(x: hover.x - d / 2, y: hover.y - d / 2, width: d, height: d)
            let color: Color = state.tool == .erase ? .blue : .red
            context.stroke(Path(ellipseIn: rect), with: .color(color.opacity(0.9)), lineWidth: 1.5)
        }
    }

    private func dragGesture(zoom: CGFloat, image: CGImage) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                hoverView = value.location
                let point = clampedImagePoint(value.location, zoom: zoom, image: image)
                switch state.tool {
                case .brush, .erase:
                    livePoints.append(point)
                case .rect:
                    if rectStartImage == nil { rectStartImage = point }
                    rectCurrentImage = point
                }
            }
            .onEnded { _ in
                switch state.tool {
                case .brush, .erase:
                    state.commitBrush(points: livePoints, erase: state.tool == .erase)
                    livePoints = []
                case .rect:
                    if let start = rectStartImage, let end = rectCurrentImage {
                        state.commitRect(CGRect(
                            x: min(start.x, end.x), y: min(start.y, end.y),
                            width: abs(end.x - start.x), height: abs(end.y - start.y)))
                    }
                    rectStartImage = nil
                    rectCurrentImage = nil
                }
            }
    }

    private func clampedImagePoint(_ viewPoint: CGPoint, zoom: CGFloat, image: CGImage) -> CGPoint {
        CGPoint(
            x: min(max(viewPoint.x / zoom, 0), CGFloat(image.width)),
            y: min(max(viewPoint.y / zoom, 0), CGFloat(image.height)))
    }
}

/// Light checker pattern so transparency is visible.
private struct CheckerboardBackground: View {
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 8
            let columns = Int(ceil(size.width / cell))
            let rows = Int(ceil(size.height / cell))
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.93)))
            var dark = Path()
            for row in 0..<rows {
                for column in 0..<columns where (row + column) % 2 == 0 {
                    dark.addRect(CGRect(
                        x: CGFloat(column) * cell, y: CGFloat(row) * cell,
                        width: cell, height: cell))
                }
            }
            context.fill(dark, with: .color(Color(white: 0.82)))
        }
    }
}
