import SwiftUI

struct ControlsView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox("Model") {
                VStack(alignment: .leading, spacing: 8) {
                    SecureField("Gemini API key", text: $state.apiKey)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Picker("", selection: $state.model) {
                            ForEach(state.models, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        Button {
                            state.refreshModels()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .help("List image models available to this key")
                        .disabled(state.busy)
                    }
                }
                .padding(4)
            }

            GroupBox("Prompt") {
                VStack(alignment: .leading, spacing: 8) {
                    TextEditor(text: $state.prompt)
                        .font(.body)
                        .frame(height: 110)
                        .overlay(RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Color.secondary.opacity(0.3)))
                    HStack {
                        Picker("Size", selection: $state.imageSize) {
                            ForEach(AppState.sizes, id: \.self) { Text($0) }
                        }
                        .frame(maxWidth: 110)
                        Picker("Aspect", selection: $state.aspect) {
                            ForEach(AppState.aspects, id: \.self) { Text($0) }
                        }
                        .frame(maxWidth: 130)
                    }
                    HStack {
                        Button("Generate") { state.generate() }
                            .buttonStyle(.borderedProminent)
                            .disabled(state.busy)
                        Button("Remix Image") { state.remix() }
                            .disabled(state.busy || state.current == nil)
                            .help("Send the whole current image with the prompt — no mask")
                    }
                }
                .padding(4)
            }

            GroupBox("Edit Region") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("", selection: $state.tool) {
                        ForEach(MaskTool.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    HStack {
                        Text("Brush").font(.caption).foregroundStyle(.secondary)
                        Slider(value: $state.brushSize, in: 6...400)
                        Text("\(Int(state.brushSize))px")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                    HStack {
                        Button("Undo Stroke") { state.undoStroke() }
                            .disabled(!state.hasMask)
                        Button("Clear") { state.clearMask() }
                            .disabled(!state.hasMask)
                    }
                    HStack {
                        Button("Revise Masked") { state.reviseMasked() }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .disabled(state.busy || state.current == nil || !state.hasMask)
                            .help("Apply the prompt inside the painted region only — edited as a full-detail crop, then composited back")
                        Button("Remove Object") { state.removeObject() }
                            .disabled(state.busy || state.current == nil || !state.hasMask)
                            .help("Erase whatever is painted and reconstruct the background behind it — no prompt needed")
                    }
                }
                .padding(4)
            }

            GroupBox("Output") {
                HStack {
                    Button("Export…") { state.exportCurrentPanel() }
                        .disabled(state.current == nil)
                    Button("Autosave Folder") { state.openAutosaveFolder() }
                }
                .padding(4)
            }

            Spacer()

            HStack(alignment: .top, spacing: 8) {
                if state.busy { ProgressView().controlSize(.small) }
                Text(state.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(width: 330)
    }
}
