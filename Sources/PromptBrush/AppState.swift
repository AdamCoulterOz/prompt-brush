import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum MaskTool: String, CaseIterable, Identifiable {
    case brush = "Brush"
    case rect = "Rect"
    case erase = "Erase"
    var id: String { rawValue }
}

struct HistoryEntry: Identifiable {
    let id = UUID()
    let image: CGImage
    let label: String
    let date = Date()
}

@MainActor
final class AppState: ObservableObject {
    static let defaultModels = [
        "gemini-3.1-flash-image",
        "gemini-3.1-flash-lite-image",
        "gemini-3-pro-image",
        "gemini-2.5-flash-image",
    ]
    static let sizes = ["512", "1K", "2K", "4K"]
    static let aspects = ["1:1", "3:2", "2:3", "4:3", "3:4", "16:9", "9:16", "21:9"]

    // Image + history
    @Published var current: CGImage?
    @Published var history: [HistoryEntry] = []

    // Mask
    @Published var strokes: [MaskStroke] = [] { didSet { rebuildMaskOverlay() } }
    @Published var maskOverlay: CGImage?
    @Published var tool: MaskTool = .brush
    @Published var brushSize: Double = 60 // diameter, image pixels

    // View
    @Published var zoom: Double = 1.0

    // Generation settings
    @Published var prompt = ""
    @Published var apiKey = Keychain.load() { didSet { Keychain.save(apiKey) } }
    @Published var model = AppState.defaultModels[0]
    @Published var models = AppState.defaultModels
    @Published var imageSize = "2K"
    @Published var aspect = "1:1"

    // Status
    @Published var busy = false
    @Published var status = "Ready. Generate, ⌘O to open, drop or paste an image to start."

    var hasMask: Bool { !strokes.isEmpty }

    // MARK: - Actions

    func generate() {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return fail("Enter a prompt first.") }
        run(label: "generate") { client in
            let bytes = try await client.generateImage(
                model: self.model, prompt: text, imagePngs: [],
                imageSize: self.imageSize, aspectRatio: self.aspect)
            guard let image = Imaging.decode(bytes) else {
                throw GeminiError.noImage("undecodable image bytes")
            }
            self.strokes = []
            self.setCurrent(image, label: "generate")
        }
    }

    /// Whole-image iteration: current image + prompt, no mask, response replaces.
    func remix() {
        guard let source = current else { return fail("No image to remix.") }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return fail("Enter a prompt first.") }
        guard let png = Imaging.pngData(source) else { return fail("Could not encode image.") }
        run(label: "remix") { client in
            let instruction = """
            Edit this image: \(text)
            Keep the composition, style and dimensions of the input unless the instruction \
            says otherwise. Output only the edited image.
            """
            let bytes = try await client.generateImage(
                model: self.model, prompt: instruction, imagePngs: [png],
                imageSize: Self.sizeFor(source), aspectRatio: nil)
            guard let image = Imaging.decode(bytes) else {
                throw GeminiError.noImage("undecodable image bytes")
            }
            self.strokes = []
            self.setCurrent(image, label: "remix")
        }
    }

    /// Masked revision with the user's prompt.
    func reviseMasked() {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return fail("Enter a prompt describing the change.") }
        runRevision(label: "revise", edit: """
        \(text)
        Match the surrounding lighting, color grading, grain and sharpness so the edit is \
        undetectable.
        """)
    }

    /// One-click object removal — Clean-Up-style background reconstruction.
    func removeObject() {
        runRevision(label: "remove", edit: """
        Remove everything inside the masked region — including any shadow, reflection or \
        glow that the removed object casts nearby — and reconstruct the background that \
        would naturally be behind it: continue the surrounding surfaces, edges, textures, \
        lighting and shadows through the area. Add nothing new.
        """)
    }

    /// Inpainting pipeline (what makes small edits sharp): crop a padded window around
    /// the mask so the model spends its full resolution on the edit, send the mask as a
    /// SECOND (white-on-black, dilated) image so the model sees the unobscured pixels,
    /// tone-match the returned patch to its surroundings, hard-composite through the
    /// feathered mask, and paste the patch back into the untouched full-resolution image.
    private func runRevision(label: String, edit: String) {
        guard let source = current else { return fail("No image to revise.") }
        guard hasMask else { return fail("Paint or select a region first.") }
        guard let bounds = Imaging.maskBounds(of: strokes) else {
            return fail("Paint or select a region first.")
        }

        let fullRect = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let padding = max(96, 0.4 * max(bounds.width, bounds.height))
        var window = bounds.insetBy(dx: -padding, dy: -padding)
            .intersection(fullRect).integral
        // Tiny windows starve the model of context; huge ones defeat the point of cropping.
        if window.width < 256 || window.height < 256 {
            window = CGRect(
                x: max(0, window.midX - 128), y: max(0, window.midY - 128),
                width: 256, height: 256).intersection(fullRect).integral
        }
        let cropping = window.width * window.height < 0.55 * fullRect.width * fullRect.height
        if !cropping { window = fullRect }

        guard let fullMask = Imaging.renderMask(
                  strokes: strokes, width: source.width, height: source.height,
                  strokeColor: CGColor(gray: 1, alpha: 1),
                  background: CGColor(gray: 0, alpha: 1)),
              let cropImage = cropping ? source.cropping(to: window) : source,
              let cropMask = cropping ? fullMask.cropping(to: window) : fullMask,
              let cropPng = Imaging.pngData(cropImage) else {
            return fail("Could not build the mask.")
        }
        let dilateRadius = max(3.0, Double(max(window.width, window.height)) / 200)
        let sendMask = Imaging.dilated(cropMask, radius: dilateRadius)
        guard let maskPng = Imaging.pngData(sendMask) else {
            return fail("Could not build the mask.")
        }
        let featherSigma = max(2.0, Double(max(window.width, window.height)) / 350)

        run(label: label) { client in
            let instruction = """
            The first image is \(cropping
                ? "a cropped section of a larger photograph"
                : "the picture to edit"). The second image is a mask: the white region \
            marks the ONLY area you may change. Reproduce the first image exactly — same \
            framing, same dimensions, everything outside the mask pixel-identical — and \
            apply this change inside the masked region only: \(edit)
            Output only the edited image.
            """
            // Supersample: ask for one size tier above the crop and downscale into place —
            // the model renders more detail than 1:1 and the downscale sharpens the fill.
            let bytes = try await client.generateImage(
                model: self.model, prompt: instruction, imagePngs: [cropPng, maskPng],
                imageSize: Self.supersampledSizeFor(cropImage), aspectRatio: nil)
            guard let decoded = Imaging.decode(bytes) else {
                throw GeminiError.noImage("undecodable image bytes")
            }
            let revised = decoded.width == cropImage.width && decoded.height == cropImage.height
                ? decoded
                : Imaging.scaled(decoded, toWidth: cropImage.width, height: cropImage.height) ?? decoded
            let harmonized = Imaging.harmonized(
                response: revised, reference: cropImage, mask: sendMask)
            guard let mergedCrop = Imaging.compositeMasked(
                original: cropImage, revised: harmonized, maskLuminance: sendMask,
                featherSigma: featherSigma) else {
                throw GeminiError.noImage("composite failed")
            }
            let result: CGImage?
            if cropping {
                result = Imaging.pasted(mergedCrop, into: source, at: window)
            } else {
                result = mergedCrop
            }
            guard let result else { throw GeminiError.noImage("paste-back failed") }
            self.setCurrent(result, label: label)
            self.status = "\(label) done — edited a \(Int(window.width))×\(Int(window.height)) region at full detail."
        }
    }

    func refreshModels() {
        guard !apiKey.isEmpty else { return fail("Set the API key first.") }
        let client = GeminiClient(apiKey: apiKey)
        busy = true
        Task {
            defer { self.busy = false }
            do {
                let found = try await client.listImageModels()
                if !found.isEmpty {
                    self.models = found
                    if !found.contains(self.model) { self.model = found[0] }
                }
                self.status = "Models refreshed: \(found.count) image models."
            } catch {
                self.fail(error.localizedDescription)
            }
        }
    }

    // MARK: - Mask editing

    func commitBrush(points: [CGPoint], erase: Bool) {
        guard !points.isEmpty else { return }
        strokes.append(MaskStroke(
            shape: .brush(points: points, diameter: brushSize), erase: erase))
    }

    func commitRect(_ rect: CGRect) {
        guard rect.width > 2, rect.height > 2 else { return }
        strokes.append(MaskStroke(shape: .rect(rect), erase: false))
    }

    func undoStroke() {
        guard !strokes.isEmpty else { return }
        strokes.removeLast()
    }

    func clearMask() { strokes = [] }

    private func rebuildMaskOverlay() {
        guard let source = current, !strokes.isEmpty else {
            maskOverlay = nil
            return
        }
        maskOverlay = Imaging.renderMask(
            strokes: strokes, width: source.width, height: source.height,
            strokeColor: CGColor(red: 1, green: 0.1, blue: 0.1, alpha: 1),
            background: nil)
    }

    // MARK: - Image IO

    func setCurrent(_ image: CGImage, label: String) {
        current = image
        history.append(HistoryEntry(image: image, label: label))
        if history.count > 40 { history.removeFirst(history.count - 40) }
        rebuildMaskOverlay()
        autosave(image, label: label)
        status = "\(label) done — \(image.width)×\(image.height)."
    }

    func selectHistory(_ entry: HistoryEntry) {
        current = entry.image
        strokes = []
        status = "Switched to \(entry.label) (\(entry.image.width)×\(entry.image.height))."
    }

    func loadImageData(_ data: Data) {
        guard let image = Imaging.decode(data) else { return fail("Could not decode that image.") }
        strokes = []
        setCurrent(image, label: "import")
    }

    func openImagePanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url) else { return }
        loadImageData(data)
    }

    func exportCurrentPanel() {
        guard let image = current, let png = Imaging.pngData(image) else {
            return fail("Nothing to export.")
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "promptbrush-\(Self.stamp()).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try png.write(to: url)
            status = "Exported \(url.lastPathComponent)."
        } catch {
            fail("Export failed: \(error.localizedDescription)")
        }
    }

    func openAutosaveFolder() {
        NSWorkspace.shared.open(Self.autosaveDirectory())
    }

    // MARK: - Helpers

    private func run(label: String, _ work: @escaping (GeminiClient) async throws -> Void) {
        guard !busy else { return }
        guard !apiKey.isEmpty else { return fail("Set the API key first.") }
        let client = GeminiClient(apiKey: apiKey)
        busy = true
        status = "Running \(label) on \(model)…"
        Task {
            defer { self.busy = false }
            do {
                try await work(client)
            } catch {
                self.fail(error.localizedDescription)
            }
        }
    }

    private func fail(_ message: String) {
        status = "⚠ \(message)"
    }

    private func autosave(_ image: CGImage, label: String) {
        guard let png = Imaging.pngData(image) else { return }
        let dir = Self.autosaveDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? png.write(to: dir.appendingPathComponent("\(Self.stamp())-\(label).png"))
    }

    private static func autosaveDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PromptBrush", isDirectory: true)
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    /// Smallest size preset that preserves the source's resolution on a revise/remix.
    private static func sizeFor(_ image: CGImage) -> String {
        let side = max(image.width, image.height)
        if side <= 512 { return "512" }
        if side <= 1024 { return "1K" }
        if side <= 2048 { return "2K" }
        return "4K"
    }

    /// One tier above the crop's own size, for supersampled inpainting patches.
    private static func supersampledSizeFor(_ image: CGImage) -> String {
        let side = max(image.width, image.height)
        if side <= 512 { return "1K" }
        if side <= 1024 { return "2K" }
        return "4K"
    }
}
