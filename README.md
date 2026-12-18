# BizAble Speech Lab

BizAble Speech Lab is an Android-focused Flutter application for local speech-to-text experiments. It records mono 16 kHz PCM audio, runs either Nepali IndicConformer or multilingual Whisper Tiny, and reports measured recognition timings. There is no text-to-speech (TTS) feature.

## Fit for bizAble (Nepali + English)

bizAble needs one spoken sentence in Nepali or English to become a sale, expense or invoice draft that the owner checks before saving. This lab can do that offline, with these limits:

| Need | Status here | Verdict |
| --- | --- | --- |
| Nepali speech | IndicConformer (AI4Bharat, trained on Nepali), Devanagari output | Right model for the job. Accuracy on real shop phrases is not yet measured. |
| English speech | Whisper Tiny multilingual, forced to English | Works for clear speech; the smallest Whisper, so accented or noisy English will have more errors. A stronger English model is the first upgrade to try. |
| Both in one session | **Nepali + English (bizAble)** engine keeps both models loaded and routes each recording | Added for bizAble. Use bizAble's chosen app language to force Nepali or English; Auto is a fallback. |
| Auto language choice | Whisper Tiny language ID; anything not heard as English goes to IndicConformer | Reliable for clearly English or clearly Nepali clips; short or mixed clips can go the wrong way. |
| Code-mixed speech ("दुई kg चामल") | IndicConformer writes English words in Devanagari (for example "केजी") | Handled by the bizAble bridge below. |
| Amounts | IndicConformer's vocabulary has the digits ०–९ but no commas, full stops or Latin letters, so it writes "१५००" or words ("पन्ध्र सय", "डेढ हजार"). Whisper writes "1,500" or words ("two kilos") | bizAble's assistant reads only ASCII digits, so the bridge converts both. |
| Offline | Recognition is fully local; IndicConformer (138 MB) downloads once on first launch | OK if bizAble can ask for that download on Wi-Fi during setup. |
| Size and memory | 138 MB IndicConformer + 103 MB Whisper Tiny bundled in the APK; both in memory in bilingual mode | Heavy for low-end phones. Move Whisper to a first-launch download too before shipping. |
| Android only | IndicConformer runs through a Kotlin MethodChannel | No iOS path yet. |
| Device status | Two ONNX runtimes (Sherpa-ONNX and Microsoft's) share one `libonnxruntime.so` | **Not yet verified on a phone.** Must pass on a device before bizAble depends on it. |

### The bizAble bridge

bizAble's assistant (`AssistantBrain` in `bizAble/mobile/lib/features/assistant/demo_entry_interpreter.dart`) reads English and Romanized Nepali in Latin script with ASCII digits. Fed raw IndicConformer output, it drafts nothing: tested with 9 Devanagari shop sentences against bizAble's own parser, all 9 gave no draft, and "Sold two kilos of rice for three hundred rupees" was drafted as 1 kg for Rs 145.

[`lib/bizable_speech_bridge.dart`](lib/bizable_speech_bridge.dart) fixes this. It has no Flutter or plugin imports, so bizAble can copy it unchanged and call `toBizAbleCommand(transcript)` before `AssistantBrain.respond`:

| Spoken (IndicConformer output) | Sent to bizAble | bizAble draft |
| --- | --- | --- |
| दुई केजी चामल तीन सय रुपैयाँमा बेचें | 2 kg chamal 300 rs ma sold | Sale, 2 kg Rice, Rs 300 |
| २ केजी चामल ३०० रुपैयाँमा बेचें | 2 kg chamal 300 rs ma sold | Sale, 2 kg Rice, Rs 300 |
| मैले पाँचवटा वाइवाइ बेचें | 5 pcs waiwai sold | Sale, 5 Wai Wai, Rs 125 |
| डेढ केजी दाल इसेवाबाट बेचें | 1.5 kg dal esewa sold | Sale, 1.5 kg Lentil, Rs 240, eSewa |
| रु ५०० को दरले तीन झोला बेचें | rs 500 ko dar 3 jhola sold | Sale, 3 Cotton bag, Rs 1,500 |
| दश केजी चिनी बाह्र सयमा किनें | 10 kg chini 1200 ma bought | Stock purchase, 10 kg Sugar, Rs 1,200 |
| भाडा पन्ध्र हजार तिरें | bhada 15000 paid | Expense, Rent, Rs 15,000 |

All 10 test sentences (Nepali words, Nepali digits, English and code-mixed) gave the right draft through bizAble's real parser.

What it converts:

- **Devanagari digits** ०–९ → 0–9, including decimals ("२.५") and digits joined to a postposition ("३००मा" → "300 ma").
- **Nepali number words**: every word from 1 to 99 (Nepali has a distinct word for each), with common spelling variants (दुई/दुइ, पाँच/पांच, बीस/बिस, दश/दस); scales सय, हजार, लाख, करोड in the Indian system ("दुई हजार पाँच सय" → 2500, "एक लाख पचास हजार" → 150000); fractions आधा, डेढ, अढाई, साढे, सवा, पौने ("साढे तीन सय" → 350); counters वटा/ओटा/टा and एउटा. "छ" becomes 6 only before a unit, counter or scale, since it also means "is".
- **English number words** from Whisper: "twenty-five", "fifteen hundred", "one hundred and five", "two and a half", "a dozen", lakh and crore.
- **Shop words**: sell, buy and pay verbs, units (केजी, किलो, ग्राम, लिटर, प्याकेट, दर्जन), रुपैयाँ/रु, इसेवा, नगद, आज/हिजो and common expense words → the words bizAble already matches. Other Devanagari words are romanized ("वाइवाइ" → "waiwai", "चामल" → "chamal") for bizAble's product matching.

Limits: Romanized Nepali number words ("dui saya") are not converted, because bizAble's Latin input would then misread English words such as "tin". Product names bizAble has no Romanized alias for depend on the plain romanization being close enough for its one-typo matching.

The Speech to Text screen shows the converted command and a draft preview under the transcript; it follows edits, so sentences can also be typed to test it.

**Recommendation:** use IndicConformer for Nepali and Whisper for English, routed by bizAble's language setting. Pass every transcript through `toBizAbleCommand` before bizAble's assistant. Integrate after a device run confirms both engines load together, and after the 30–50 clip Nepali evaluation below uses real bizAble phrases, including amounts.

## Features

- **Nepali + English (bizAble):** default engine. Loads IndicConformer and Whisper Tiny together. Nepali recordings go to IndicConformer and English recordings to Whisper (forced English). Auto mode runs Whisper spoken-language ID first and sends everything except English to IndicConformer, because Whisper Tiny often labels Nepali as Hindi or Marathi. The transcript shows which engine handled it.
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

Nepali + English (bizAble) is selected by default and initializes both engines when the app opens. Its download progress appears on the Speech to Text screen. IndicConformer alone and Whisper Tiny alone remain in the engine menu for comparison. Whisper requires its three model files at the paths below; see [`MODEL_SETUP.md`](MODEL_SETUP.md) for model sources and setup:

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
- `IndicConformerEngine.kt` checks the pinned model size and SHA-256 (hashed once per downloaded file, then remembered in a `.verified` stamp), validates the vocabulary and ONNX tensor contract, reads mono PCM16 WAV data, invokes ONNX Runtime, and returns recognized text and timing metadata. Audio is limited to 0.25–60 seconds at 16 kHz.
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
├── lib/bizable_speech_bridge.dart                     # Transcript → bizAble command (numbers, shop words)
├── test/                                              # Flutter tests
├── tool/evaluate_nepali_stt.dart                     # Standalone Whisper evaluator
├── MODEL_SETUP.md                                     # Model sources and evaluation notes
└── TEST_RESULTS.md                                    # Recorded verification status
```

Model licenses and redistribution terms are separate from the application code. Review the original model and dataset licenses before redistributing models, datasets, or derived results.
