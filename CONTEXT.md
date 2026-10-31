# Context

Working state of PromptBrush, for picking the project up cold. See
[ARCHITECTURE.md](ARCHITECTURE.md) for how it is built and [HISTORY.md](HISTORY.md) for
why.

Kept current as work lands: if a change makes something on this page wrong, the change
isn't finished until the page says so.

## Status

Feature-complete v2.1, **builds clean, self-test passing, not yet exercised against the
live API in its current form.** Build and self-test last confirmed 2026-08-08.

- Repo: `~/Code/GitHub/AdamCoulterOz/prompt-brush`, on `main`, working tree clean and in
  sync with `origin` (`github.com/AdamCoulterOz/prompt-brush`). One commit so far:
  `ca9b63d` — *Initial commit — PromptBrush v2.1*.
- 1,313 lines of Swift across 9 files, no third-party dependencies.
- Swift 6.4 toolchain, `swift-tools-version: 5.9`, targets macOS 14+.

```sh
swift run                                      # development
swift build && .build/debug/PromptBrush --selftest   # verify the pipeline
scripts/make-app.sh                            # → build/PromptBrush.app (unsigned)
```

## What is verified vs assumed

**Verified mechanically.** The masked-revision pipeline, end to end, via `--selftest`:
against a fake response carrying both a global brightness tint and an in-mask edit,
out-of-mask pixels move by a maximum of **0** per channel and 2,468 masked pixels change.
Containment is proven, not hoped for.

**Verified by use.** The v1 app — generate, and masked revise through the live API — was
run against real images and produced real (if disappointing) results, so the request
shape, key handling, decode path and UI interaction all work against the actual endpoint.

**Not yet verified.** The v2/v2.1 pipeline (crop-zoom, dilation, harmonisation,
supersampling, paste-back, Remove Object) has not been through a live API round-trip. The
synthetic test proves the *image maths*; it cannot prove that a real model, handed a
cropped window plus a mask image, returns something good. **That is the next thing to
do**, and everything in "Next levers" should wait for its result.

## Configuration and paths

| Thing | Where |
|---|---|
| API key | macOS Keychain, generic password, service `PromptBrush.GeminiKey` |
| Result autosave | `~/Library/Application Support/PromptBrush/<stamp>-<label>.png` |
| History | In memory, 40 entries max, cleared on quit |
| Mask strokes | In memory, cleared on new image / generate / remix |

Defaults: model `gemini-3.1-flash-image`, size `2K`, aspect `1:1`, brush 60px.

## Model notes

The picker is seeded with four models and can be refreshed live from the key (↻ button)
to pull whatever the account can actually see:

| Model id | Name |
|---|---|
| `gemini-3.1-flash-image` | Nano Banana 2 — default |
| `gemini-3.1-flash-lite-image` | Nano Banana 2 Lite |
| `gemini-3-pro-image` | Nano Banana Pro |
| `gemini-2.5-flash-image` | Nano Banana (v1) |

Two things worth knowing when choosing:

- **Flash 2 supports native 4K**, confirmed against real returned images — not an upscale
  of a smaller render. It is also cheaper and faster than Pro, which is why it is the
  default here.
- **Flash 2's safety filter is looser than Pro's.** Content that Pro refuses outright
  (`IMAGE_SAFETY` finish reasons) can succeed on flash. The status line surfaces the exact
  reason on refusal, so a block is diagnosable rather than mysterious.
- The API frequently returns **JPEG despite a PNG request**; decoding is deliberately
  format-agnostic. Don't "fix" this by asserting PNG.

## Known limits

- **One mask per revision.** No labelled multi-region blocks with separate prompts per
  region — mark an area, describe one change, run it.
- **Strokes are not persisted.** Results survive via autosave and the history strip;
  in-progress mask work does not survive a restart.
- **No undo for image results**, only history rollback (click a thumbnail). Rolling back
  and re-editing creates a new history entry rather than branching.
- **No sandbox or signing.** `make-app.sh` produces an unsigned bundle; fine locally,
  would need signing/notarisation to distribute.
- **Single-shot generation.** One request per action, no sampling.

## Next levers, in order

1. **Live test the v2 pipeline** on a real photo — a small object removal in a large
   image is the case v1 was worst at and v2 is designed for. Everything else is
   speculation until this is done.
2. **Multi-candidate generation.** 2–3 samples per edit shown side by side, click the
   winner. Cheap on flash, and the biggest single step toward "feels dependable".
3. **Tap-to-select masking** via Vision (`VNGenerateForegroundInstanceMaskRequest`,
   on-device, macOS 14+): click an object, get its true silhouette as the mask, optionally
   grown to include its shadow. Mask quality dominates fill quality.
4. **Feather/dilation tuning exposed in the UI** if the fixed heuristics
   (`window/200` dilate, `window/350` feather) turn out wrong for some image scales.

## Conventions to preserve

These are load-bearing; breaking them reintroduces bugs that have already been fixed.

- **Stroke geometry stays in image-pixel, top-left-origin coordinates.** Never store view
  coordinates. Convert at the input boundary only.
- **The mask always travels as a separate image.** Never tint or overlay it onto the
  source before sending.
- **Always composite the response back through the mask.** Never let a model response
  become the new image wholesale on a masked edit — the containment guarantee depends
  entirely on this, and `--selftest` will catch its removal.
- **Never assume the response JSON shape.** Blocked/refused responses have no
  `parts`; parse defensively and surface the reason.
- **One shared `CIContext`.** It lives in `Imaging`; do not create them per call.
- **Run `--selftest` after touching anything in `Imaging` or `runRevision`.** It is fast
  and it is the only automated check in the project.
