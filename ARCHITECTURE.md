# Architecture

PromptBrush is a single-window macOS SwiftUI app (~1,300 lines of Swift, no third-party
dependencies) that talks directly to the Gemini image API. Everything runs locally; the
only network traffic is the generation call itself.

```
Package.swift                    SPM executable, swift-tools 5.9, macOS 14+
Sources/PromptBrush/
  PromptBrushApp.swift    (32)   @main, activation policy, --selftest hook, menu commands
  ContentView.swift      (134)   Split layout, zoom bar, history strip, drag-drop + paste
  CanvasView.swift       (172)   Image + mask display, brush/rect/erase input, cursor
  ControlsView.swift     (116)   Sidebar: model, prompt, tools, actions, status
  AppState.swift         (357)   @MainActor store — all actions and the revision pipeline
  Imaging.swift          (236)   CoreGraphics/CoreImage: mask raster, dilate, harmonize,
                                 composite, paste, decode/encode
  GeminiClient.swift     (120)   generateContent + model listing, defensive parsing
  Keychain.swift          (36)   API key storage
  SelfTest.swift         (110)   Headless pipeline verification
scripts/make-app.sh              Release build wrapped in a minimal .app bundle
```

## Layers

**View layer** (`ContentView`, `CanvasView`, `ControlsView`) is stateless apart from
in-progress gestures. Everything durable lives in `AppState`, injected as an
`@EnvironmentObject`.

**`AppState`** is `@MainActor` and owns: the current `CGImage`, the history stack, the
mask strokes, tool/brush settings, model settings, and the busy/status flags. Every
mutation of `strokes` triggers `rebuildMaskOverlay()` via `didSet`, so the red overlay is
always in sync with the model without explicit refresh calls.

**`Imaging`** is a stateless enum of pure functions over `CGImage`. It holds the single
shared `CIContext` (creating one per call is the classic CoreImage performance trap).

**`GeminiClient`** is a value type constructed per request from the current key. It knows
nothing about masks or the app — it takes a prompt plus a list of PNGs and returns image
bytes or throws a descriptive error.

## Data model

```swift
struct MaskStroke {
    enum Shape {
        case brush(points: [CGPoint], diameter: CGFloat)
        case rect(CGRect)
    }
    var shape: Shape
    var erase: Bool
}
```

**Coordinate invariant:** every stroke point and rect is stored in **image-pixel,
top-left-origin** coordinates — never view coordinates. The canvas converts on input
(`location / zoom`) and multiplies back by zoom when drawing the live preview. This is
why zoom, window resizing and scrolling can never desynchronise the mask from the image,
and why a mask painted at 25% zoom is pixel-exact at 100%.

CoreGraphics contexts are bottom-left origin, so `Imaging.renderMask` applies a single
flip transform up front and everything downstream reads naturally.

Erase strokes are stored, not applied destructively — they render with `.clear` blend
mode during rasterisation. That keeps `undoStroke()` trivially correct for both painting
and erasing.

## The three actions

| Action | Sends | Mask | Response handling |
|---|---|---|---|
| **Generate** | prompt only | — | Replaces the image |
| **Remix** | prompt + whole image | — | Replaces the image |
| **Revise Masked** / **Remove Object** | prompt + cropped window + mask | yes | Composited back into the original |

Generate and Remix are thin. The interesting one is the shared revision pipeline.

## The masked-revision pipeline

`AppState.runRevision(label:edit:)` — both *Revise Masked* and *Remove Object* call it,
differing only in the instruction text. This is an **inpainting** pipeline, not
whole-image regeneration; each step exists because of a specific failure mode.

1. **Bounding box** — `Imaging.maskBounds(of:)` over painting strokes only (erase strokes
   can only shrink the mask, so ignoring them is conservative).

2. **Crop window** — the box padded by `max(96px, 40%)`, clamped to the image, floored to
   256×256 minimum so the model always has context. If the window still covers ≥55% of the
   image, cropping is abandoned and the full image is used — below that threshold the crop
   is a win, above it there's nothing to gain.

   *Why:* this is the single biggest quality lever. Asking a model to regenerate a 12MP
   photo to change a coin-sized patch spends the output resolution everywhere except where
   it matters. Cropping puts the model's full resolution on the edit.

3. **Mask dilation** — `CIMorphologyMaximum`, radius `max(3, maxDimension / 200)`. Gives
   the model blend room at the boundary rather than a hard edge to align to exactly.

4. **Supersampled request** — the crop is sent asking for one size tier *above* its own
   resolution (`supersampledSizeFor`), then scaled back down. More rendered detail than
   1:1, and the downscale sharpens the fill.

5. **Mask as a second image** — the mask travels as its own white-on-black PNG, not as a
   tint burned into the source. The model must see the unobscured pixels it is editing;
   an overlay hides exactly the information it needs.

6. **Tone harmonisation** — `Imaging.harmonized` fits a per-channel linear transform
   (gain + bias, from mean and standard deviation) between the response and the original,
   sampled **only over unmasked pixels** — the ring the composite is about to keep. Gain
   is clamped to 0.6–1.6 and the fit is skipped below 400 sample pixels, so it can never
   run away on a tiny or degenerate sample. Applied via `CIColorPolynomial`.

   *Why:* models return subtly different exposure/white balance. Without this, the patch
   is individually plausible but visibly a patch.

7. **Feathered composite** — `CIBlendWithMask` with the mask gaussian-blurred by
   `max(2, maxDimension / 350)`. Response pixels inside, original pixels outside.

8. **Paste-back** — `Imaging.pasted` draws the merged crop into the untouched
   full-resolution original at the window rect.

**The containment guarantee:** because step 7 blends against the original and step 8
pastes into the original, pixels outside the mask are mathematically incapable of
changing, regardless of what the model returns. This is verified, not assumed — see below.

## Error handling

`GeminiClient.extractImage` never assumes the happy-path JSON shape. Blocked and refused
responses omit `candidates`/`content`/`parts` entirely, so it checks, in order:
`promptFeedback.blockReason` → per-candidate `finishReason` → any `text` part the model
returned instead of an image. The resulting `GeminiError` carries a human-readable reason
("blocked: IMAGE_SAFETY", "model said: …") into the status line.

Decoding goes through `CGImageSourceCreateWithData`, which is format-agnostic — the API
frequently returns JPEG despite a PNG request.

## Self-test

`PromptBrush --selftest` runs the whole pipeline headlessly against synthetic data,
before `NSApplication` starts. It builds a gradient checkerboard, brushes a blob, fakes a
model response that is *deliberately wrong two ways* (a global brightness tint plus a
magenta edit inside the mask), then runs crop → dilate → harmonise → composite →
paste-back and asserts:

- outside-mask maximum per-channel delta ≤ 2 (currently **0**)
- strongly-changed masked pixels > 300 (currently **2,468**)

The tint is the point: it proves the containment holds even when the model returns
something globally different, which a naive whole-image replace would smear across the
entire picture.

```sh
swift build && .build/debug/PromptBrush --selftest
```

## Persistence

- **API key** — macOS Keychain, generic password, service `PromptBrush.GeminiKey`.
  Written on every edit via `didSet`; never touches disk in plaintext.
- **Results** — every image entering `setCurrent` autosaves as PNG to
  `~/Library/Application Support/PromptBrush/<yyyyMMdd-HHmmss>-<label>.png`.
- **History** — in-memory only, capped at 40 entries; click a thumbnail to roll back.
- **Mask strokes** — in-memory only, cleared on new image/generate/remix.

No sandbox, no entitlements, no app group. `scripts/make-app.sh` produces an unsigned
`.app` for Dock use.
