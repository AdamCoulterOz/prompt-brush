# History

Why this app looks the way it does. Every design decision below was a response to a
specific observed failure, in the order they were hit.

## Origin — a generic local editor

The brief: a **lightweight local macOS app** for AI image generation *and* revision with
highlighted-section edits, where you can both **select and paint with a resizable brush**
to specify the area to edit. Deliberately generic — not tied to any particular art
pipeline or subject matter.

SwiftUI + Swift Package Manager, no third-party dependencies, talking straight to the
Gemini image API with the user's own key.

## v1 — whole-image regeneration

The first build had the complete UI: brush / rectangle / erase tools with a resizable
brush and live cursor, red mask overlay, stroke-level undo, history strip, zoom, PNG
export, Keychain key storage, autosave, drag-drop and paste.

Three design decisions were made up front, and all three survived into the current
version:

1. **The mask travels as a second image** (white-on-black) rather than being tinted onto
   the source. A model asked to edit a region needs to *see* that region — burning an
   overlay into the image hides exactly the pixels it must reason about.
2. **Hard composite-back.** Whatever the model returns is blended through the feathered
   mask against the original, so out-of-mask pixels cannot drift. Trusting the model to
   "leave the rest unchanged" does not work.
3. **Defensive response parsing.** Blocked and refused generations omit
   `candidates`/`content`/`parts` entirely; parsing them optimistically produces a
   cryptic key-not-found crash instead of the actual reason.

What v1 got wrong: it sent the **whole image** for every masked edit and replaced the
whole image with the response. Correct in the sense of "the edit appears in the right
place", but the quality was poor.

## The Clean Up comparison

The verdict on v1 was blunt: *nowhere near as good as the Apple Photos Clean Up tool,
which is essentially the same thing.*

Two assumptions in that comparison were worth checking, and checking them changed the
design:

- **"They use Google image models too."** They don't, for this feature — Clean Up is
  Apple's own generative inpainting model. The Google arrangement covers other parts of
  the OS, not Photos retouching.
- **Is there a proper mask-inpainting endpoint we should be using instead?** Google's
  mask-based editing API (Imagen `edit_image` with inpaint/outpaint modes) was
  **deprecated and shut down in June 2026**, with the migration path pointing at the
  Gemini image models — the ones already in use here. So there is no better endpoint to
  switch to.

Conclusion: **the model was never the problem — the pipeline was.** Clean Up feels
seamless because it inpaints a *crop around the hole at native resolution*. v1 was asking
a model to regenerate a 12-megapixel photo in order to change a coin-sized patch, so the
patch came back at a fraction of its true resolution, tone-shifted, with a visible seam.

## v2 — a real inpainting pipeline

Rebuilt around the crop, with each stage addressing one of the three observed defects
(soft patch, tone step, visible seam):

- **Crop-zoom.** A padded window around the mask is what goes to the model, so its full
  output resolution lands on the edit. Falls back to the full image when the mask covers
  most of the picture.
- **Mask dilation** before sending, for blend room at the boundary.
- **Tone harmonisation.** The returned patch is statistically matched to the original
  using only the unmasked ring — the pixels the composite is about to keep — killing the
  exposure/white-balance step at the seam.
- **Adaptive feathering** scaled to the window size, then paste-back into the untouched
  full-resolution original.
- **Remove Object** as a one-click action with a canned background-reconstruction
  instruction, since that is the operation Clean Up is actually known for.

This is also when `--selftest` was added: a headless run of the whole pipeline against a
synthetic image and a deliberately-wrong fake response, asserting that out-of-mask pixels
move by **0** while masked pixels genuinely change. The containment property is the thing
most likely to break silently during future refactors, so it is now checked mechanically
rather than by eye.

## v2.1 — cloud-tier expectations

A correction to the benchmark: Apple ships **two** Clean Up tiers — a local one (poor) and
a **cloud** one that is the actual quality bar. That reframed the target as cloud model vs
cloud model, with no hardware excuse available to either side, and prompted two additions
that first-party removal pipelines are known for:

- **Shadow and reflection removal.** The removal instruction now explicitly includes the
  object's cast shadow, reflection and glow. A leftover shadow under a removed object is
  the single most recognisable "bad AI removal" tell.
- **Supersampled patches.** The crop is requested one size tier above its own resolution
  and downscaled into place — more rendered detail than 1:1, and the downscale sharpens
  the fill.

## Deliberately not done yet

Two known levers were identified and left for after real-world testing, because both add
meaningful complexity and neither should be built on speculation:

- **Multi-candidate generation** — generate 2–3 samples per edit and pick the winner.
  Inpainting is stochastic; a large part of why first-party tools feel dependable is that
  you rarely see their worst sample.
- **Tap-to-select masking** via Vision subject segmentation, so the mask snaps to an
  object's real silhouette instead of a freehand blob. Mask quality drives fill quality
  more than any other single input.
