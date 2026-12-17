# Test results

## Workspace verification

- Flutter 3.50.1 / Dart 3.14.0 was available.
- `flutter pub get` completed.
- `dart analyze` reports no errors or warnings; the only info diagnostic is a future framework deprecation for `package:flutter/material.dart`.
- A debug APK was produced at `android/app/build/outputs/flutter-apk/app-debug.apk`.
- Nine focused tests pass for benchmark RTF, empty audio, language labels, WAV metadata, and excluding TTS model assets from the bundle.
- Official model archives were downloaded and checksum-verified:
  - Whisper Tiny: `C46116994E539AA165266D96B325252728429C12535EB9D8B6A2B10F129E66B1`
- The Whisper assets are staged under `assets/models/` and included in the debug APK build.
- The previously built native debug APK was approximately 329 MB before TTS removal; the new APK size is pending rebuild.
- TTS code, UI, playback, and model asset declarations have been removed. Rebuild to verify the updated APK contents and size.
- IndicConformer now has a first-launch HTTPS downloader for the pinned model and vocabulary, with progress, model size/SHA-256 checks, temporary-file staging, and the required Android internet permission. Device download and initialization are not yet verified.
- APK verification confirmed the packaged Whisper encoder/decoder/tokens.
- Speech recognition has been exercised on the user's V2427 device, but successful inference for Nepali, English, and Romanized Nepali remains unverified.

No physical Android device, model files, or completed inference run was available in the initial workspace. Therefore this file intentionally contains no fabricated timings, WER, or language-support claims.

Run the sample set from the implementation brief after model setup, record actual STT/audio timings, and document Nepali tokenization before calculating WER. Romanized Nepali must be reported as Devanagari, Latin, mixed, or incorrect.

## Flutter APK discovery follow-up

The reported `flutter run` output showed Gradle completing `assembleDebug` before Flutter failed to locate the APK. Existing APKs were under `android/app/build/outputs/`, while Flutter expects the Android app build output under the workspace-level `build/app/outputs/`. Android Gradle build directories have been redirected to the workspace `build/` folder.

The Android toolchain configuration has also been updated to Flutter 3.50's warning-clearing defaults: Gradle 9.5.0, AGP 9.3.1, and AGP built-in Kotlin on Java 17. The `record` dependency is set to 7.2.0, whose Android plugin release line migrated to AGP 9 and requires Android API 24; the app's minimum SDK has been set accordingly. The current lockfile lists `record` 7.2.0 and `record_android` 2.3.0.

These changes have **not** been built or run in this session. The sandbox refused to start local shell commands because access to its local proxy was disabled. Verify the current lockfile and dependency resolution with:

```powershell
flutter clean
flutter pub get
flutter run -d V2427
```

### Kotlin cache failure from the latest device run

The pasted run output confirms Gradle now builds plugin projects under `D:\sherpatest\build`, then fails while closing Kotlin incremental caches. The exception names source files in the Pub cache on `C:` and a cache base on `D:`, which Kotlin's path converter cannot relativize. `kotlin.incremental=false` has been re-enabled in `android/gradle.properties` to avoid those cross-volume incremental caches. This workaround is not yet verified here; run `flutter clean` before retrying `flutter run -d V2427` so the failed cache files are discarded.

### Reported Nepali STT failures

Whisper defaults to an unforced language for multilingual detection and displays the detected language; Nepali remains selectable as a forced-language experiment. Tiny is a small general multilingual model, so automatic language detection does not guarantee accurate Nepali transcription. These fixes still require a device rebuild and inference check.

## Nepali STT accuracy evaluation

`tool/evaluate_nepali_stt.dart` now runs a single Sherpa-ONNX Whisper model against a speaker-tagged TSV of pre-converted 16 kHz WAV files. It reports normalized WER/CER, Nepali language-ID accuracy for auto mode, empty outputs, and aggregate RTF as JSON. Focused tests cover Nepali digit/punctuation normalization and edit-distance scoring.

No public corpus has been downloaded or scored in this workspace, no Base/Small candidate model is staged, and no new WER or phone latency is claimed. Use the evaluation procedure in `MODEL_SETUP.md` with the public corpus's held-out speaker split; keep dataset audio outside the repository. The shell sandbox could not start Dart/Flutter commands, so the new evaluator tests and actual model comparisons remain unrun.

## IndicConformer migration status

The Android app now has a native ONNX Runtime bridge, WAV/feature preprocessing, CTC decoding, an IndicConformer/Whisper selector, and an on-device evaluation action for 30–50 consented, anonymized clips from multiple speakers. Evaluation reports normalized WER/CER and per-clip outputs only in memory; it does not save the utterances or report to benchmark history. Setup, model pinning, checksum, staging, and consent guidance are documented in `MODEL_SETUP.md`.

The CTC expected transcript was corrected, and Kotlin unit tests were added for evaluation normalization and edit-distance scoring. A user-supplied V2427 log shows the app built and launched, and the staged model passed its size/hash and vocabulary checks before ONNX Runtime initialization. Initialization then crashed because the packaged native library did not export `OrtGetApiBase`. The Gradle packaging correction below has not yet been rebuilt or device-tested; no successful inference or accuracy result is available.

### Duplicate Android ONNX Runtime library

The device log found competing `libonnxruntime.so` files from Sherpa-ONNX and the direct ONNX Runtime Java dependency. The app's latest TTS screen showed `libsherpa-onnx-c-api.so` failing to resolve `OrtGetApiBase` when the Microsoft runtime was selected. TTS has now been removed, but this does not establish that Sherpa-backed Whisper works with the selected runtime. Rebuild and verify the remaining STT engines on device.

### Kotlin and Dart source compile errors

The next device build reported PowerShell staging commands at the top of `IndicConformerEngine.kt`, before its Kotlin package declaration, plus missing `dart:async` symbols in `main.dart`. The stray commands were removed and the Dart async import restored. These source corrections still need a fresh `flutter run -d V2427` to verify.

## Nepali + English engine for bizAble

A **Nepali + English (bizAble)** engine is now the default. It loads IndicConformer and Whisper Tiny (forced English) together and routes each recording: Nepali to IndicConformer, English to Whisper, and Auto through Whisper spoken-language ID, where anything not identified as English goes to IndicConformer. Language ID is created only when Auto is used.

Other changes:

- Switching engines reuses an IndicConformer model that is already loaded instead of reloading it.
- The 137 MB model SHA-256 is computed once per downloaded file and remembered in `model.int8.onnx.verified`; a changed size or modification time triggers a full re-check.
- Evaluation also runs when the bilingual engine is loaded.

Verified in this workspace: `dart analyze` (no new issues), `flutter test`, and a debug APK build (`flutter build apk --debug`, which compiles the Kotlin changes). Not verified: loading both engines together on a phone, language-ID accuracy on Nepali and English clips, memory use with both models loaded, and recognition latency. These need a device run.

## bizAble bridge and Nepali numbers

The pinned IndicConformer vocabulary was checked: it contains the Devanagari digits ०–९ (and word-initial १ and २) but no ASCII digits, Latin letters, commas or full stops. Amounts therefore arrive as "१५००" or as Nepali number words.

`lib/bizable_speech_bridge.dart` converts transcripts into the Latin, ASCII-digit form bizAble's `AssistantBrain` reads. `test/bizable_speech_bridge_test.dart` covers Nepali digits, number words 1–99 with spelling variants, सय/हजार/लाख/करोड, fractions, counters, the ambiguous "छ", English number words, and whole shop sentences.

Ten sentences were also run through bizAble's real `ProductAwareInterpreter` with a five-product inventory, using a temporary test in `bizAble/mobile` that was removed afterwards. Raw transcripts: 9 gave no draft and the English one was wrong (1 kg, Rs 145). Through the bridge: all 10 drafts had the right type, amount, quantity, product and payment method.

`flutter test`: 74 tests pass. Not verified: real IndicConformer and Whisper output for these sentences spoken aloud. The bridge was tested on the text the models are expected to produce, not on recordings.
