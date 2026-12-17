# BizAble Speech Lab

BizAble Speech Lab is an Android-focused Flutter application for local speech-to-text experiments. It records mono 16 kHz PCM audio, runs either Nepali IndicConformer or multilingual Whisper Tiny, and reports measured recognition timings. There is no text-to-speech (TTS) feature.

## Features

- **IndicConformer Nepali:** Android-native ONNX Runtime inference. On first launch, the app downloads the pinned model and vocabulary over HTTPS, verifies the model size and SHA-256, and stores both outside the APK.
- **Whisper Tiny:** multilingual Sherpa-ONNX inference using the encoder, decoder, and token files bundled as Flutter assets. Language can be auto-detected or explicitly selected; forced Nepali and Romanized Nepali are experimental.
- **Local recording:** microphone audio is recorded as mono, 16 kHz, 16-bit PCM WAV. The app validates recordings before recognition and provides an action to delete the temporary WAV.
- **Benchmarks:** records recognition duration, audio duration, real-time factor, engine, and language in local app storage.
- **IndicConformer evaluation:** evaluates a local TSV manifest and consented audio set, reporting aggregate WER/CER and per-clip hypotheses in memory.

Both engines perform inference locally. The initial IndicConformer model download requires an internet connection; it is reused on later launches unless app data is cleared or the app is reinstalled. No speech recording or transcript is uploaded.

## Quick start

### Requirements

- Flutter SDK and Dart SDK compatible with the constraints in [`pubspec.yaml`](pubspec.yaml).
- Android SDK/toolchain, JDK 17, and an Android device or emulator with API 24 or newer.
- Internet access on the device for the first IndicConformer model download.

### Run

From the project root:

```powershell
flutter pub get
flutter run -d <device-id>
```

IndicConformer Nepali is selected by default and initializes when the app opens. Its download progress appears on the Speech to Text screen. To compare with Whisper Tiny, select it in the engine menu. Whisper requires its three model files at the paths below; see [`MODEL_SETUP.md`](MODEL_SETUP.md) for model sources and setup:

```text
assets/models/whisper/encoder.int8.onnx
assets/models/whisper/decoder.int8.onnx
assets/models/whisper/tokens.txt
```

## Architecture

```text
Flutter UI (lib/main.dart)
  ├─ RecordingService ── record plugin ── temporary mono 16 kHz PCM WAV
  ├─ SttService
  │    ├─ Whisper ── sherpa_onnx Dart API ── Whisper ONNX assets
  │    └─ IndicConformer ── MethodChannel ── Android MainActivity
  │                                        └─ IndicConformerEngine
  │                                             ├─ ONNX Runtime Java API
  │                                             ├─ Nemo80Preprocessor
  │                                             └─ IndicConformerDecoder
  ├─ ModelManager ── asset staging and pinned IndicConformer downloader
  └─ BenchmarkStore ── JSON history in app support storage

On-device IndicConformer evaluation
  Flutter UI ── MethodChannel ── IndicConformerEvaluator
                                  └─ IndicConformerEngine.transcribe()
```

### Flutter application layer

The current UI and Dart services are in `lib/main.dart`:

- `BizAbleSpeechLab` and `_BizAbleSpeechLabState` provide the Speech to Text and Benchmarks screens, engine/language selection, model initialization, download progress, recording controls, transcripts, and evaluation controls.
- `RecordingService` requests microphone permission and uses the `record` plugin to create temporary WAV files.
- `SttService` selects the engine, manages recognizer lifecycle, validates recognition results, and measures inference time.
- `ModelManager` copies Whisper assets into app support storage when needed. For IndicConformer, it downloads the pinned model and vocabulary into the paths supplied by the Android bridge. It writes temporary `.download` files, checks expected byte counts, validates the model SHA-256, then renames completed files into place.
- `BenchmarkStore` reads and writes STT benchmark history as `bizable_benchmarks.json` in the app support directory.

### Android IndicConformer layer

The native implementation is in `android/app/src/main/kotlin/com/bizable/bizablespeechlab/`:

- `MainActivity.kt` exposes the `bizablespeechlab/indicconformer` Flutter `MethodChannel`. It handles model status, initialization, recognition, evaluation, and disposal. ONNX work is dispatched to a single-thread executor.
- `IndicConformerEngine.kt` checks the pinned model size and SHA-256, validates the vocabulary and ONNX tensor contract, reads mono PCM16 WAV data, invokes ONNX Runtime, and returns recognized text and timing metadata. Audio is limited to 0.25–60 seconds at 16 kHz.
- `Nemo80Preprocessor.kt` converts audio samples into the normalized 80-bin log-mel features expected by this model export.
- `IndicConformerDecoder.kt` performs greedy CTC decoding and converts vocabulary pieces into text.
- `IndicConformerEvaluator.kt` reads a local TSV manifest, invokes the same engine for each clip, and calculates WER/CER and timing aggregates.

The IndicConformer model is the MIT-licensed OpenVoiceOS export `ai4bharat-indicconformer-ne-onnx`, pinned to revision `5b29dcf7cf27dfc6dbd2e5d2f72583cb9001ddb6`. Its 137,677,313-byte INT8 ONNX file is stored in the Android app's external-files directory under `models/indicconformer-ne/`; it is not embedded in the APK. The vocabulary is stored beside it. Android's `INTERNET` permission is used only for this initial model fetch; inference is local.

### Whisper Tiny layer

The Whisper path uses `sherpa_onnx` from Dart and does not use the IndicConformer MethodChannel. `SttService` initializes a CPU `OfflineRecognizer`, passing the encoder, decoder, tokens, selected language, and transcription task. Auto mode passes an empty language code; forced-language modes pass the selected code. Bundled assets are copied into app support storage before recognizer initialization.

The Android app also includes Microsoft's ONNX Runtime Java dependency for IndicConformer. Native library packaging is configured in `android/app/build.gradle`; changing Sherpa-ONNX or ONNX Runtime versions should be followed by Android build and device validation.

## Data flow and storage

1. On app startup, the selected engine initializes. For IndicConformer, the app checks native model status and downloads missing files before native initialization. For Whisper, it stages the bundled model assets before creating the recognizer.
2. The user records audio. `RecordingService` requests microphone permission and writes a temporary WAV in the operating system's temporary directory.
3. Before recognition, the app verifies WAV metadata and rejects empty, too-short, or incompatible recordings. IndicConformer additionally validates the WAV format and its 60-second limit on Android.
4. The selected engine processes audio locally. The transcript and measured timing are shown in the UI.
5. Completed recognition timing records are saved locally. Evaluation results and per-clip transcripts are displayed in memory and are not added to benchmark history.

Deleting temporary audio removes the current WAV file. Benchmark history is separate and can be cleared from the Benchmarks screen. Android app data and app-support files are private to the application; uninstalling or clearing app data removes downloaded model files and local history.

## Nepali evaluation

The in-app IndicConformer evaluator requires **30–50 consented, anonymized clips from at least two speakers**. Prepare mono 16 kHz PCM16 WAV files and a tab-separated manifest with one row per clip:

```text
speaker-id<TAB>wav-path<TAB>reference transcript
```

Paths may be absolute or relative to the manifest. Use non-identifying speaker IDs; lines beginning with `#` are comments. Place the manifest and audio in the app's displayed evaluation directory, enter the manifest path on the Benchmarks screen, and choose **Run ASR evaluation** after initializing IndicConformer.

Normalization lowercases text, removes the documented punctuation, collapses whitespace, and maps Nepali digits to ASCII. It does not transliterate scripts or normalize spelling variants. Keep evaluation speakers separate from any tuning data. Do not use or collect recordings without informed consent, and keep private audio, transcripts, and identifying keys outside the repository. See [`MODEL_SETUP.md`](MODEL_SETUP.md) for evaluation details and public dataset references.

## Development checks

```powershell
flutter test
dart analyze
```

The standalone Whisper evaluation utility is `tool/evaluate_nepali_stt.dart`. It accepts model paths, a TSV manifest, and `--language auto` or `--language ne`; run it with:

```powershell
dart run tool/evaluate_nepali_stt.dart `
  --encoder assets/models/whisper/encoder.int8.onnx `
  --decoder assets/models/whisper/decoder.int8.onnx `
  --tokens assets/models/whisper/tokens.txt `
  --manifest path\to\nepali-test.tsv `
  --language auto
```

The Android module uses Java 17 and a minimum Android API level of 24. Native IndicConformer unit tests are under `android/app/src/test/`.

## Project layout

```text
.
├── android/
│   └── app/src/
│       ├── main/kotlin/com/bizable/bizablespeechlab/  # Android bridge and ASR engine
│       └── test/kotlin/com/bizable/bizablespeechlab/  # Native unit tests
├── assets/models/whisper/                             # Bundled Whisper model assets
├── lib/main.dart                                      # Flutter UI and Dart services
├── test/                                              # Flutter tests
├── tool/evaluate_nepali_stt.dart                     # Standalone Whisper evaluator
├── MODEL_SETUP.md                                     # Model sources and evaluation notes
└── TEST_RESULTS.md                                    # Recorded verification status
```

Model licenses and redistribution terms are separate from the application code. Review the original model and dataset licenses before redistributing models, datasets, or derived results.
