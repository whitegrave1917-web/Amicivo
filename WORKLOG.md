# Work log

## 2026-12-13 · Cuplivo 6.0 integration

- Based work/cuplivo6 on cuplivo/cuplivo da61772e4 (6.0.0+15). No separate Kelivo patches.
- Preserved the original development directory and captured its source at backup/pre-cuplivo6-20261213 (bc737519c). Git bundle and source ZIP are beside the original checkout.
- Applied the delta from 5ebfef2c6. Kept shared request preparation, Gemini memory blocks, recall and diagnostics. Used the 6.0 chat picker and removed obsolete image routing options. Regenerated localizations. Omitted an iOS example Generated.xcconfig containing local paths.
- Aligned the retrieval fixture with SQLite search initialization, isolated queued test logs and separated direct matches from related hits in the tool test.
- Verified locked dependencies, targeted analysis (rechecked eight integration files after fixes), diff checks and 350 passing Flutter tests including migration, memory, settings and request consistency.
- Windows desktop build, real providers and live data not exercised. Use isolated data for first launch given schema 5 to 8 and sync re-pairing.

## 2026-12-13 — Editable Memory Router
- Reused the memory template editor and sync preferences for separate Chinese and English routing policies. Chat appends the fixed JSON contract at request time.
- Registered both settings and aligned the sync test with the existing Router model policy. Increased test viewport for the injection row.
- 31 focused tests passed. Targeted analysis passed for seven files. Windows executable and live model not retested.

## 2026-12-14 — Android Borzoi preview
- Android chat tools launch a draggable pixel dog via overlay permission and MediaProjection consent. Attach the capture surface only on tap. Preview in memory for five seconds. Hold to stop or use the notification.
- Chat ID passed for later integration. No image persistence, provider request or sound yet.
- 10 sheet tests passed, two Flutter files analyzed cleanly, manifest and resource XML parsed. Android SDK and Java unavailable here. Kotlin compilation, projection lifecycle, gesture behavior and real phone layout remain unverified.

## 2026-12-14 — Borzoi screenshot chat handoff
- Replaced the centered preview with an adjacent, two-second cancel thumbnail. Confirm a vision chat at launch, encode off the UI thread and recheck the session and destination before submitting a new image turn through the view model.
- 15 targeted tests passed, scoped Dart analysis clean. Android ARM64 debug build 16 compiled in isolated packaging copy, same Borzoi package and signing certificate as 15. Source includes three braces-only lint fixes after packaging started.
- Still needs phone validation for background delivery, cancellation and history after restart. Sound and reply bubble deferred.

## 2026-12-14 — Borzoi reactions
- Match the latest screenshot path to its generated assistant ID, including queued turns. Parse the first line only. Display a dismissible short verdict and play a synthesized local bark 0–5 times with optional sound. No extra model request.
- 18 focused tests passed, scoped analysis clean. ARM64 debug APK 17 verified with matching signature and bark asset. Post-build source differences limited to braces and comment placement. Same Flutter SDK diagnostic as 16. Device audio, overlay and provider formatting still need live validation.

## 2026-12-14 — Borzoi 18
- Keep overlay visible during capture, move pixel copying off the main thread, shorten cancel window to 1 s. Test secure-overlay masking on a real phone.
- Local rating rules in launch dialog, fixed output format, separate mute and animation controls, 8 cached pixel poses. Added preview and retained silent/vibrate protection.
- Replaced synthesized sound with a low-pitched mono edit of Broadbeer's public-domain George vuf 1996 (Labrador), https://commons.wikimedia.org/wiki/File:George_vuf_1996.ogg .
- 21 focused tests, targeted analysis, sprite rendering and ARM64 APK 18 signature, audio bytes and editor presence verified. Real device UX and model response pending.

## 2026-12-14 — Borzoi recall and new chat
- Skip automatic recall for capture inputs, including queued copies. Keep fixed context, history and manual sends unchanged.
- Retire the new-chat marker on non-composer sends without consuming typed drafts. Ignore stale entries with model replies on startup while retaining presets.
- Reproduced stale pointer before fix. 14 targeted tests passed including restart and draft retention. Targeted Dart analysis clean. Device latency and UI pending.

## 2026-12-14 — Pixel verdict bubble
- Android overlay only. Cream stepped border, directional tail, five heart meter and numeric rating. Unmodified GNU Unifont 15.0.06 from https://unifoundry.com/pub/unifont/unifont-15.0.06/font-builds/ under SIL OFL 1.1. System fallback if unavailable.
- Kotlin compilation with local motion files passed. JVM preview verified both orientations, bounds and sample Chinese glyphs. Android phone layout pending.

## 2026-12-14 — Borzoi 22
- Android settings share the existing device-local rating override. Recorded, original synthetic (9be41fb59) and custom barks with independent preview. Private file validated before replacement, up to 6 s / 5 MiB. Custom plays once for positive scores.
- Restrict FLAG_SECURE to the pet during frame acquisition. Ordinary system screenshots can include the overlay. Other app restrictions unchanged.
- 39 focused tests plus two preview checks including real test DB after waiting for async writes. Narrow UI reviewed, targeted analysis clean. ARM64 debug 22 signed like 21, audio and 13 assets verified. APK predates formatting-only braces on audio size guard. Device picker, playback and OEM screenshot behavior pending.

## 2026-12-14 — Expandable Borzoi replies
- Carry the matched full reply to the overlay. Tap to read/scroll, tap again to restart the caption timer, long press to dismiss. Keep bark playback independent of toggles.
- Device-local size at launch and caption duration on each reply. Retain default size and 6.2 s.
- 39 focused tests passed, 360px settings preview reviewed, targeted analysis and Kotlin overlay compilation passed. No APK or on-device gesture check. Dot motion changes remain outside this commit.

## 2026-12-14 — Borzoi daily animations
- Integrated Dot's existing motion player and 10 atlases with 11 new daily atlases (70 frames). Random idle every 16–32 s, sleep after 120 s, wake-only tap, double-tap petting and lift/loop/land drag.
- Single capture waits for Android double-tap timeout. Updated launch notice. Local Kotlin overlay compile, timing comparison and simulated gesture transitions passed. No APK or device verification.

## 2026-12-14 — Borzoi action menu
- Hold for evaluation, ask, explanation, translation, sleep or stop. Question captures before keyboard and requires explicit submission. Reuse cancellable preview and existing image pipeline.
- Four device-local prompt overrides. Non-rating turns ignore score-like replies and play a quiet double nod using existing frames.
- 40 targeted tests, Dart analysis, settings layout preview, Android resource linking and overlay Kotlin compile passed. No APK. Check keyboard resizing, outside taps and screenshot timing on device. Android warns about legacy soft-input resize mode.

## 2026-12-19 — Amicivo fork
- Include Android startup art and branding. Three startup widget tests passed. Both READMEs distinguish upstream downloads from this fork.
- Publish a source snapshot based on da61772e4, preserving local development history separately.
