# PromptBrush

A lightweight native macOS (SwiftUI) app for AI image generation and masked revision
against the Gemini image API (Nano Banana family).

## Features

- **Generate** — prompt → image, with model picker (live-refreshed from your key),
  output size (512/1K/2K/4K) and aspect ratio.
- **Remix** — send the whole current image plus prompt for a full-image iteration.
- **Revise Masked** — paint with a resizable brush, drag rectangles, or erase to mark
  exactly what may change, then apply the prompt inside that region only.
- **Remove Object** — one click, no prompt: erases the painted area and reconstructs the
  background behind it (Photos-Clean-Up-style).

Masked edits run an inpainting pipeline, not whole-image regeneration: a padded crop
around the mask goes to the model (full resolution and attention on the edit), the mask
travels as a second white-on-black image (dilated for blend room) so the model sees the
unobscured pixels, the returned patch is tone-matched to its surroundings (per-channel
statistical fit over the unmasked ring), hard-composited through the feathered mask, and
pasted back into the untouched full-resolution image. Pixels outside the mask physically
cannot change (`--selftest` proves max delta 0).
- Start from anything: generate fresh, ⌘O open, drag-drop a file, or paste (⌘V).
- History strip of every result (click to roll back), zoom/fit, PNG export (⌘S),
  automatic PNG autosave of every result to `~/Library/Application Support/PromptBrush/`.
- API key stored in the macOS Keychain.

## Run

```sh
swift run                 # development
scripts/make-app.sh       # builds build/PromptBrush.app (release)
```

## Documentation

- [ARCHITECTURE.md](ARCHITECTURE.md) — structure, the inpainting pipeline, invariants
- [HISTORY.md](HISTORY.md) — why each design decision exists
- [CONTEXT.md](CONTEXT.md) — current state, what's verified, what's next

## Notes

- Gemini sometimes returns JPEG regardless of the requested format; decoding is
  format-agnostic.
- Blocked/refused generations surface the block reason / finish reason / the model's
  text reply in the status line instead of failing cryptically.
