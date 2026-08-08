import CoreGraphics
import Foundation

/// Headless pipeline check (`PromptBrush --selftest`): builds a synthetic image, fakes a
/// model response with a deliberate global tint plus an edit inside the mask, runs the
/// full crop → dilate → harmonize → composite → paste pipeline, and verifies containment:
/// pixels outside the mask window must survive untouched, pixels inside must change.
enum SelfTest {
    static func run() -> Bool {
        let size = 512
        guard let ctx = Imaging.rgbaContext(size, size) else { return report(false, "context") }
        for row in 0..<8 {
            for column in 0..<8 {
                ctx.setFillColor(CGColor(
                    red: Double(column) / 8, green: Double(row) / 8, blue: 0.5, alpha: 1))
                ctx.fill(CGRect(x: column * 64, y: row * 64, width: 64, height: 64))
            }
        }
        guard let original = ctx.makeImage() else { return report(false, "original") }

        // Brush a blob near the center (top-left image coordinates).
        let strokes = [MaskStroke(
            shape: .brush(points: [CGPoint(x: 250, y: 240), CGPoint(x: 290, y: 260)], diameter: 60),
            erase: false)]
        guard let bounds = Imaging.maskBounds(of: strokes) else { return report(false, "bounds") }
        let fullRect = CGRect(x: 0, y: 0, width: size, height: size)
        let padding = max(96, 0.4 * max(bounds.width, bounds.height))
        let window = bounds.insetBy(dx: -padding, dy: -padding).intersection(fullRect).integral

        guard let fullMask = Imaging.renderMask(
                  strokes: strokes, width: size, height: size,
                  strokeColor: CGColor(gray: 1, alpha: 1),
                  background: CGColor(gray: 0, alpha: 1)),
              let cropImage = original.cropping(to: window),
              let cropMask = fullMask.cropping(to: window) else { return report(false, "mask/crop") }
        let sendMask = Imaging.dilated(cropMask, radius: 4)

        // Fake model response: whole crop tinted brighter (tests harmonization) and the
        // masked area painted magenta (the "edit").
        guard let fakeCtx = Imaging.rgbaContext(Int(window.width), Int(window.height)) else {
            return report(false, "fake ctx")
        }
        fakeCtx.draw(cropImage, in: CGRect(origin: .zero, size: window.size))
        fakeCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
        fakeCtx.fill(CGRect(origin: .zero, size: window.size))
        fakeCtx.setFillColor(CGColor(red: 1, green: 0, blue: 1, alpha: 1))
        let editRect = CGRect(
            x: bounds.midX - window.minX - 25,
            y: CGFloat(window.height) - (bounds.midY - window.minY) - 25,
            width: 50, height: 50)
        fakeCtx.fill(editRect)
        guard let fakeResponse = fakeCtx.makeImage() else { return report(false, "fake response") }

        let harmonized = Imaging.harmonized(
            response: fakeResponse, reference: cropImage, mask: sendMask)
        guard let mergedCrop = Imaging.compositeMasked(
                  original: cropImage, revised: harmonized, maskLuminance: sendMask,
                  featherSigma: 2),
              let result = Imaging.pasted(mergedCrop, into: original, at: window) else {
            return report(false, "composite/paste")
        }

        guard let before = Imaging.rgbaBytes(original),
              let after = Imaging.rgbaBytes(result),
              let mask = Imaging.rgbaBytes(fullMask) else { return report(false, "readback") }

        var outsideMax = 0
        var insideChanged = 0
        let dilationGuard = 12 // dilation + feather legitimately touch a ring near the mask
        for y in 0..<size {
            for x in 0..<size {
                let offset = (y * size + x) * 4
                let delta = max(
                    abs(Int(before[offset]) - Int(after[offset])),
                    max(abs(Int(before[offset + 1]) - Int(after[offset + 1])),
                        abs(Int(before[offset + 2]) - Int(after[offset + 2]))))
                let nearMask = isNear(
                    maskBytes: mask, x: x, y: y, size: size, radius: dilationGuard)
                if !nearMask {
                    outsideMax = max(outsideMax, delta)
                } else if mask[offset] > 200, delta > 40 {
                    insideChanged += 1
                }
            }
        }
        let contained = outsideMax <= 2
        let edited = insideChanged > 300
        print("selftest: outside-mask max delta = \(outsideMax) (want ≤2)")
        print("selftest: strongly-changed masked pixels = \(insideChanged) (want >300)")
        return report(contained && edited, contained ? "edit applied" : "leak outside mask")
    }

    private static func isNear(maskBytes: [UInt8], x: Int, y: Int, size: Int, radius: Int) -> Bool {
        var yy = max(0, y - radius)
        while yy <= min(size - 1, y + radius) {
            var xx = max(0, x - radius)
            while xx <= min(size - 1, x + radius) {
                if maskBytes[(yy * size + xx) * 4] > 16 { return true }
                xx += 4
            }
            yy += 4
        }
        return false
    }

    private static func report(_ ok: Bool, _ detail: String) -> Bool {
        print(ok ? "selftest: PASS (\(detail))" : "selftest: FAIL (\(detail))")
        return ok
    }
}
