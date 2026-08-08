import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @State private var canvasSize: CGSize = .zero

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                zoomBar
                Divider()
                CanvasView()
                    .background(SizeReader(size: $canvasSize))
                if !state.history.isEmpty {
                    Divider()
                    historyStrip
                }
            }
            .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
            ControlsView()
        }
        .onDrop(of: [UTType.fileURL, UTType.image], isTargeted: nil) { providers in
            handleProviders(providers)
        }
        .onPasteCommand(of: [UTType.image, UTType.fileURL]) { providers in
            _ = handleProviders(providers)
        }
    }

    private var zoomBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            Slider(value: $state.zoom, in: 0.1...4)
                .frame(maxWidth: 220)
            Text("\(Int(state.zoom * 100))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)
            Button("Fit") { fitZoom() }
                .controlSize(.small)
                .disabled(state.current == nil)
            Button("100%") { state.zoom = 1 }
                .controlSize(.small)
            Spacer()
            if let image = state.current {
                Text("\(image.width)×\(image.height)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var historyStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(state.history.reversed()) { entry in
                    Button {
                        state.selectHistory(entry)
                    } label: {
                        VStack(spacing: 2) {
                            Image(decorative: entry.image, scale: 1)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 72, height: 54)
                                .background(Color(white: 0.9))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .overlay(RoundedRectangle(cornerRadius: 4)
                                    .strokeBorder(state.current === entry.image
                                        ? Color.accentColor : Color.secondary.opacity(0.3),
                                        lineWidth: state.current === entry.image ? 2 : 1))
                            Text(entry.label)
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
        }
        .frame(height: 84)
    }

    private func fitZoom() {
        guard let image = state.current, canvasSize.width > 60, canvasSize.height > 60 else { return }
        let fit = min(
            (canvasSize.width - 60) / CGFloat(image.width),
            (canvasSize.height - 60) / CGFloat(image.height))
        state.zoom = min(max(Double(fit), 0.1), 4)
    }

    private func handleProviders(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                    var url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let itemURL = item as? URL {
                        url = itemURL
                    }
                    guard let url, let data = try? Data(contentsOf: url) else { return }
                    DispatchQueue.main.async { state.loadImageData(data) }
                }
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    DispatchQueue.main.async { state.loadImageData(data) }
                }
                return true
            }
        }
        return false
    }
}

/// Reports the size of the view it backs, for fit-to-window zoom.
private struct SizeReader: View {
    @Binding var size: CGSize

    var body: some View {
        GeometryReader { geometry in
            Color.clear
                .onAppear { size = geometry.size }
                .onChange(of: geometry.size) { _, newSize in size = newSize }
        }
    }
}
