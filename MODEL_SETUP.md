# BizAble Speech Lab model setup

Model binaries are deliberately not committed. Download from the exact pinned sources below and verify each model's licence before redistribution.

## Text-to-speech

Text-to-speech has been removed from the app. No TTS model setup is required.

## STT

The verified official archive is `sherpa-onnx-whisper-tiny.tar.bz2` from the [asr-models release](https://github.com/k2-fsa/sherpa-onnx/releases/tag/asr-models).

Downloaded archive SHA-256:

```text
C46116994E539AA165266D96B325252728429C12535EB9D8B6A2B10F129E66B1
```

The quantized files are staged under:

```text
assets/models/whisper/encoder.int8.onnx
assets/models/whisper/decoder.int8.onnx
assets/models/whisper/tokens.txt
```

Whisper Tiny is configured for multilingual inference. Auto-detect is the default; forcing `ne` remains an experimental option, and neither model initialization nor language detection establishes Nepali transcription accuracy.

The current app downloads Whisper Tiny from bundled assets. Do not add model binaries to Git.

## Nepali ASR evaluation

The IndicConformer evaluation runner is built into the Android app. It runs locally on-device and accepts a TSV manifest containing 30–50 consented, anonymized Nepali clips from at least two speakers. Do not collect or use a speaker's recording without their informed consent. Keep clips, manifests, references, and any identifying key outside the repository; the app does not upload them or save per-clip evaluation results to benchmark history.

The app automatically downloads the pinned MIT-licensed ONNX export on first launch when IndicConformer is selected. It downloads from `OpenVoiceOS-Model-Exports/ai4bharat-indicconformer-ne-onnx`, revision `5b29dcf7cf27dfc6dbd2e5d2f72583cb9001ddb6`. The INT8 model is 137,677,313 bytes with SHA-256 `d0ebb2298f49af137296169a9b2e7511e0aae62a780649a941ec7e10d2071513`. The model stays out of the APK; an internet connection is required for the initial download. Download progress appears in the Speech to Text screen, and the model is size- and SHA-256-verified before it is saved.

The model and vocabulary are saved under the Android app's external-files directory at `models/indicconformer-ne/`. No terminal download or ADB staging is needed. Subsequent `flutter run` launches reuse the saved files unless app data is cleared or the app is reinstalled. Tap **Initialize IndicConformer Nepali** to retry if a download was interrupted.

The app's model status shows the exact staging directory and expected checksum. The current model contract is checked at load time: float32 `audio_signal` shaped `[1, 80, time]`, optional int64 `length`, and float32 `logprobs` shaped `[1, time, 257]`. Input audio must be mono 16 kHz PCM16 WAV and no longer than 60 seconds. Inference is CPU-only. Keep the consented evaluation set separate from any tuning data and do not tune on the final evaluation speakers.

Prepare 30–50 mono 16 kHz PCM16 WAV clips, then place the files and manifest in the app's displayed evaluation directory. Each manifest line must be tab-separated `speaker-id`, WAV path (relative to the manifest or absolute), and reference transcript. Use non-identifying speaker IDs; comments begin with `#`. Example:

```text
speaker-01<TAB>clip-001.wav<TAB>आज पसलमा बिक्री राम्रो भयो।
speaker-02<TAB>clip-002.wav<TAB>दुई वटा सामान चाहिन्छ।
```

Use the **Run ASR evaluation** action on the Benchmarks screen with IndicConformer initialized. The report includes aggregate WER/CER, reference counts, empty outputs, audio and processing time (WAV read, feature extraction, and inference), real-time factor, speaker/sample counts, and per-clip hypotheses. The report is shown in memory only; do not copy it to a shared service if it contains private speech. Normalization lowercases text, removes the listed punctuation, collapses whitespace, and maps Nepali digits to ASCII; it does not transliterate scripts or normalize spelling variants.

For comparison, use public data only and keep downloaded audio outside the repository:

- [OpenSLR SLR54 Nepali ASR](https://us.openslr.org/54/) contains about 157K transcribed utterances and is licensed CC BY-SA 4.0. Preserve attribution and review share-alike terms before redistributing any derived model.
- [Mozilla Common Voice Nepali 28](https://mozilladatacollective.com/datasets/cmxntzxrv005s06mnkb8ycz8q) is CC0-1.0, but its current Nepali subset is only about 2.18 hours of scripted read speech. Do not treat it as a conversational benchmark or re-host its audio.

Keep the final test speakers separate from any tuning data. For SLR54, use its speaker IDs to create fixed speaker-disjoint splits. Convert test audio to mono 16 kHz PCM WAV without denoising for the baseline, for example:

```powershell
ffmpeg -i input.mp3 -ar 16000 -ac 1 -c:a pcm_s16le output.wav
```

Create a tab-separated test manifest with one row per clip:

```text
speaker-id<TAB>relative-or-absolute-wav-path<TAB>reference-transcript
```

Paths relative to the manifest are supported. Run the existing Tiny model once in auto mode and once with forced Nepali:

```powershell
dart run tool/evaluate_nepali_stt.dart `
  --encoder assets/models/whisper/encoder.int8.onnx `
  --decoder assets/models/whisper/decoder.int8.onnx `
  --tokens assets/models/whisper/tokens.txt `
  --manifest path\to\nepali-test.tsv `
  --language auto
```

Repeat with `--language ne`, and repeat both runs for each candidate using its own encoder, decoder, and tokens paths. The evaluator emits JSON with model filenames/combined byte size, WER edit counts and score, CER edit counts and score, Nepali language-ID accuracy in auto mode, empty transcripts, real-time factor, and per-clip outputs. Language-ID accuracy is `null` in forced mode because a forced `ne` result cannot measure detection. Normalization lowercases text, removes listed punctuation, collapses whitespace, and maps Nepali digits to ASCII; it does not transliterate scripts or normalize spelling variants. Report the normalization rules with every score.

Record a SHA-256 for each candidate model file and retain its source/license:

```powershell
Get-FileHash assets\models\whisper\encoder.int8.onnx, assets\models\whisper\decoder.int8.onnx, assets\models\whisper\tokens.txt -Algorithm SHA256
```

Sherpa-ONNX publishes multilingual Whisper Tiny, Base, and Small ONNX exports from its [official model index](https://k2-fsa.github.io/sherpa/onnx/pretrained_models/whisper/export-onnx.html). Compare Tiny against Base int8 first; test Small only if measured phone latency, memory, and package growth remain acceptable. Evaluate any Nepali-finetuned checkpoint separately for license, exact tokenizer/model compatibility, and ability to run fully offline with Sherpa-ONNX.
