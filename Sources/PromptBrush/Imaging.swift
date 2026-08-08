import AppKit
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// A single mask mark: a freehand brush stroke or a rectangle, either painting or erasing.
/// Points and rects are in top-left-origin image pixel coordinates.
struct MaskStroke: Identifiable {
    enum Shape {
        case brush(points: [CGPoint], diameter: CGFloat)
        case rect(CGRect)
    }

    let id = UUID()
    var shape: Shape
    var erase: Bool
}

enum Imaging {
    private static let ciContext = CIContext()

    /// Decode any format the OS understands (PNG/JPEG/WebP/TIFF…) — Gemini often returns
    /// JPEG regardless of what was requested.
    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func pngData(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    static func rgbaContext(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func scaled(_ image: CGImage, toWidth width: Int, height: Int) -> CGImage? {
        guard let ctx = rgbaContext(width, height) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// Rasterize strokes. `background` nil → transparent (for the tinted screen overlay);
    /// pass black + white strokes to build the luminance mask sent to the API and used
    /// for compositing.
    static func renderMask(
        strokes: [MaskStroke], width: Int, height: Int,
        strokeColor: CGColor, background: CGColor?) -> CGImage?
    {
        guard let ctx = rgbaContext(width, height) else { return nil }
        // Strokes are stored top-left-origin; CG contexts are bottom-left. Flip once.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        if let background {
            ctx.setFillColor(background)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        for stroke in strokes {
            ctx.setBlendMode(stroke.erase ? .clear : .normal)
            ctx.setFillColor(strokeColor)
            ctx.setStrokeColor(strokeColor)
            switch stroke.shape {
            case .rect(let rect):
                ctx.fill(rect)
            case .brush(let points, let diameter):
                guard let first = points.first else { continue }
                if points.count == 1 {
                    ctx.fillEllipse(in: CGRect(
                        x: first.x - diameter / 2, y: first.y - diameter / 2,
                        width: diameter, height: diameter))
                } else {
                    ctx.setLineWidth(diameter)
                    ctx.setLineCap(.round)
                    ctx.setLineJoin(.round)
                    ctx.beginPath()
                    ctx.move(to: first)
                    for point in points.dropFirst() { ctx.addLine(to: point) }
                    ctx.strokePath()
                }
            }
        }
        return ctx.makeImage()
    }

    /// Geometric bounding box of the painting strokes (erase strokes only shrink the mask,
    /// so ignoring them is safely conservative).
    static func maskBounds(of strokes: [MaskStroke]) -> CGRect? {
        var bounds: CGRect?
        for stroke in strokes where !stroke.erase {
            let rect: CGRect
            switch stroke.shape {
            case .rect(let r):
                rect = r
            case .brush(let points, let diameter):
                guard let first = points.first else { continue }
                var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
                for point in points {
                    minX = min(minX, point.x); maxX = max(maxX, point.x)
                    minY = min(minY, point.y); maxY = max(maxY, point.y)
                }
                rect = CGRect(
                    x: minX - diameter / 2, y: minY - diameter / 2,
                    width: maxX - minX + diameter, height: maxY - minY + diameter)
            }
            bounds = bounds?.union(rect) ?? rect
        }
        return bounds
    }

    /// Grow the mask so the model has blend room at the edit boundary.
    static func dilated(_ mask: CGImage, radius: Double) -> CGImage {
        guard radius >= 1, let filter = CIFilter(name: "CIMorphologyMaximum") else { return mask }
        let input = CIImage(cgImage: mask)
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: input.extent),
              let result = ciContext.createCGImage(output, from: input.extent) else { return mask }
        return result
    }

    static func rgbaBytes(_ image: CGImage) -> [UInt8]? {
        let width = image.width, height = image.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? buffer : nil
    }

    /// Tone-match the model's patch to the original using only pixels OUTSIDE the mask
    /// (the ring the composite will keep from the original): per-channel linear fit of
    /// mean/deviation, applied on the GPU. Kills the visible tone step at the seam.
    static func harmonized(response: CGImage, reference: CGImage, mask: CGImage) -> CGImage {
        guard response.width == reference.width, response.height == reference.height,
              mask.width == response.width, mask.height == response.height,
              let responseBytes = rgbaBytes(response),
              let referenceBytes = rgbaBytes(reference),
              let maskBytes = rgbaBytes(mask) else { return response }
        let width = response.width, height = response.height
        var count = 0
        var sumResponse = [Double](repeating: 0, count: 3)
        var sumReference = [Double](repeating: 0, count: 3)
        var squaresResponse = [Double](repeating: 0, count: 3)
        var squaresReference = [Double](repeating: 0, count: 3)
        let stride = max(1, min(width, height) / 512)
        for y in Swift.stride(from: 0, to: height, by: stride) {
            for x in Swift.stride(from: 0, to: width, by: stride) {
                let offset = (y * width + x) * 4
                guard maskBytes[offset] < 16 else { continue } // outside the (white) mask
                for channel in 0..<3 {
                    let responseValue = Double(responseBytes[offset + channel]) / 255
                    let referenceValue = Double(referenceBytes[offset + channel]) / 255
                    sumResponse[channel] += responseValue
                    sumReference[channel] += referenceValue
                    squaresResponse[channel] += responseValue * responseValue
                    squaresReference[channel] += referenceValue * referenceValue
                }
                count += 1
            }
        }
        guard count >= 400 else { return response }
        var gain = [Double](repeating: 1, count: 3)
        var bias = [Double](repeating: 0, count: 3)
        for channel in 0..<3 {
            let meanResponse = sumResponse[channel] / Double(count)
            let meanReference = sumReference[channel] / Double(count)
            let varianceResponse = max(1e-6, squaresResponse[channel] / Double(count) - meanResponse * meanResponse)
            let varianceReference = max(0, squaresReference[channel] / Double(count) - meanReference * meanReference)
            var g = (varianceReference / varianceResponse).squareRoot()
            g = min(max(g, 0.6), 1.6) // never over-correct
            gain[channel] = g
            bias[channel] = meanReference - g * meanResponse
        }
        guard let filter = CIFilter(name: "CIColorPolynomial") else { return response }
        filter.setValue(CIImage(cgImage: response), forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: bias[0], y: gain[0], z: 0, w: 0), forKey: "inputRedCoefficients")
        filter.setValue(CIVector(x: bias[1], y: gain[1], z: 0, w: 0), forKey: "inputGreenCoefficients")
        filter.setValue(CIVector(x: bias[2], y: gain[2], z: 0, w: 0), forKey: "inputBlueCoefficients")
        let extent = CIImage(cgImage: response).extent
        guard let output = filter.outputImage,
              let result = ciContext.createCGImage(output, from: extent) else { return response }
        return result
    }

    /// Draw an edited patch back into the full image at `rect` (top-left-origin pixels).
    static func pasted(_ patch: CGImage, into base: CGImage, at rect: CGRect) -> CGImage? {
        guard let ctx = rgbaContext(base.width, base.height) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        let flippedY = CGFloat(base.height) - rect.maxY
        ctx.draw(patch, in: CGRect(x: rect.minX, y: flippedY, width: rect.width, height: rect.height))
        return ctx.makeImage()
    }

    /// Hard containment for revisions: revised pixels only inside the (feathered) mask,
    /// original pixels everywhere else — the model cannot leak changes outside the brush.
    static func compositeMasked(
        original: CGImage, revised: CGImage, maskLuminance: CGImage,
        featherSigma: Double = 3) -> CGImage?
    {
        let background = CIImage(cgImage: original)
        var foreground = CIImage(cgImage: revised)
        if revised.width != original.width || revised.height != original.height {
            let sx = CGFloat(original.width) / CGFloat(revised.width)
            let sy = CGFloat(original.height) / CGFloat(revised.height)
            foreground = foreground.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }
        let mask = CIImage(cgImage: maskLuminance)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: featherSigma)
            .cropped(to: background.extent)
        guard let filter = CIFilter(name: "CIBlendWithMask") else { return nil }
        filter.setValue(foreground, forKey: kCIInputImageKey)
        filter.setValue(background, forKey: kCIInputBackgroundImageKey)
        filter.setValue(mask, forKey: kCIInputMaskImageKey)
        guard let output = filter.outputImage else { return nil }
        return ciContext.createCGImage(output, from: background.extent)
    }
}
