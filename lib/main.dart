import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'bizable_speech_bridge.dart';

const _indigo = Color(0xff3730a3);
const _background = Color(0xfff8fafc);

enum LabLanguage { auto, nepali, english, romanizedNepali }

enum SttEngine { bilingual, indicConformer, whisper }

extension SttEngineLabel on SttEngine {
  String get label => switch (this) {
        SttEngine.bilingual => 'Nepali + English (bizAble)',
        SttEngine.indicConformer => 'IndicConformer Nepali',
        SttEngine.whisper => 'Whisper Tiny',
      };

  /// The language choices that make sense for this engine.
  List<LabLanguage> get languages => switch (this) {
        SttEngine.bilingual => const [
            LabLanguage.auto,
            LabLanguage.nepali,
            LabLanguage.english,
          ],
        SttEngine.indicConformer => const [LabLanguage.nepali],
        SttEngine.whisper => LabLanguage.values,
      };
}

/// Picks the engine that transcribes one bilingual (bizAble) recording.
///
/// Nepali goes to IndicConformer and English to Whisper. In auto mode,
/// [detectedLanguage] is Whisper's spoken-language ID. bizAble only supports
/// Nepali and English, and Whisper Tiny often hears Nepali as Hindi, Marathi
/// or another language, so everything except English goes to IndicConformer.
SttEngine bilingualRoute(LabLanguage language, {String? detectedLanguage}) =>
    switch (language) {
      LabLanguage.english => SttEngine.whisper,
      LabLanguage.auto =>
        detectedLanguage?.trim().toLowerCase() == 'en'
            ? SttEngine.whisper
            : SttEngine.indicConformer,
      LabLanguage.nepali ||
      LabLanguage.romanizedNepali =>
        SttEngine.indicConformer,
    };

extension LabLanguageLabel on LabLanguage {
  String get label => switch (this) {
        LabLanguage.auto => 'Auto-detect (recommended)',
        LabLanguage.nepali => 'Nepali (forced, experimental)',
        LabLanguage.english => 'English (forced)',
        LabLanguage.romanizedNepali => 'Romanized Nepali (experimental)',
      };

  /// The label shown in the language menu of [engine].
  String labelFor(SttEngine engine) => engine == SttEngine.bilingual
      ? switch (this) {
          LabLanguage.auto => 'Auto: Nepali or English',
          LabLanguage.nepali => 'Nepali (IndicConformer)',
          LabLanguage.english => 'English (Whisper)',
          LabLanguage.romanizedNepali => 'Nepali (IndicConformer)',
        }
      : label;
  String get whisperCode => switch (this) {
        // An empty Whisper language leaves multilingual language detection on.
        LabLanguage.auto => '',
        LabLanguage.nepali => 'ne',
        LabLanguage.english => 'en',
        LabLanguage.romanizedNepali => 'ne',
      };
}

class ModelStatus {
  const ModelStatus(this.name, this.state, [this.detail]);
  final String name;
  final String state;
  final String? detail;
}

class ModelManager {
  static const _indicConformerRevision =
      '5b29dcf7cf27dfc6dbd2e5d2f72583cb9001ddb6';
  static const _indicConformerModelBytes = 137677313;
  static const _indicConformerModelSha256 =
      'd0ebb2298f49af137296169a9b2e7511e0aae62a780649a941ec7e10d2071513';
  static const _indicConformerVocabularyBytes = 2811;

  Future<Directory> _root() => getApplicationSupportDirectory();

  Future<void> downloadIndicConformer({
    required String modelPath,
    required String vocabularyPath,
    void Function(String fileName, int received, int total)? onProgress,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30)
      ..idleTimeout = const Duration(seconds: 90);
    final baseUri = Uri.parse(
      'https://huggingface.co/OpenVoiceOS-Model-Exports/'
      'ai4bharat-indicconformer-ne-onnx/resolve/$_indicConformerRevision/',
    );
    try {
      await _downloadPinnedFile(
        client,
        baseUri.resolve('model.int8.onnx?download=true'),
        File(modelPath),
        expectedBytes: _indicConformerModelBytes,
        expectedSha256: _indicConformerModelSha256,
        onProgress: onProgress,
      );
      await _downloadPinnedFile(
        client,
        baseUri.resolve('vocab.txt?download=true'),
        File(vocabularyPath),
        expectedBytes: _indicConformerVocabularyBytes,
        onProgress: onProgress,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _downloadPinnedFile(
    HttpClient client,
    Uri uri,
    File destination, {
    required int expectedBytes,
    String? expectedSha256,
    void Function(String fileName, int received, int total)? onProgress,
  }) async {
    await destination.parent.create(recursive: true);
    if (await destination.exists() &&
        await destination.length() == expectedBytes) {
      if (expectedSha256 == null ||
          (await sha256.bind(destination.openRead()).first)
                  .toString()
                  .toLowerCase() ==
              expectedSha256) {
        return;
      }
    }

    final partial = File('${destination.path}.download');
    if (await partial.exists()) await partial.delete();
    try {
      final request = await client.getUrl(uri);
      request.followRedirects = true;
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException(
          'Download returned HTTP ${response.statusCode}.',
          uri: uri,
        );
      }

      final fileName = destination.uri.pathSegments.last;
      final sink = partial.openWrite();
      var received = 0;
      var lastReportedPercent = -1;
      onProgress?.call(fileName, received, expectedBytes);
      try {
        await for (final chunk in response) {
          received += chunk.length;
          if (received > expectedBytes) {
            throw StateError('$fileName download exceeded its expected size.');
          }
          sink.add(chunk);
          final percent = received * 100 ~/ expectedBytes;
          if (percent != lastReportedPercent) {
            lastReportedPercent = percent;
            onProgress?.call(fileName, received, expectedBytes);
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (received != expectedBytes) {
        throw StateError(
          '$fileName download was incomplete: received $received of '
          '$expectedBytes bytes.',
        );
      }
      if (expectedSha256 != null) {
        final digest = await sha256.bind(partial.openRead()).first;
        if (digest.toString().toLowerCase() != expectedSha256) {
          throw StateError('$fileName SHA-256 did not match the pinned model.');
        }
      }

      if (await destination.exists()) await destination.delete();
      await partial.rename(destination.path);
      onProgress?.call(fileName, expectedBytes, expectedBytes);
    } catch (_) {
      if (await partial.exists()) await partial.delete();
      rethrow;
    }
  }

  Future<String> requireFile(String relative) async {
    final root = await _root();
    final file = File('${root.path}/$relative');
    if (await file.exists() && await file.length() > 0) {
      return file.path;
    }

    try {
      final data = await rootBundle.load('assets/models/$relative');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
      if (await file.length() == 0) {
        throw StateError('Bundled model file is empty: $relative');
      }
      return file.path;
    } catch (_) {
      throw StateError('Missing model file: $relative. See MODEL_SETUP.md.');
    }
  }
}

class SpeechResult {
  const SpeechResult(this.text, this.elapsed, this.audioDuration, this.language,
      {this.detectedLanguage = '',
      this.engineUsed,
      this.languageIdCode,
      this.nepaliText,
      this.englishText});
  final String text;
  final Duration elapsed;
  final double audioDuration;
  final LabLanguage language;
  final String detectedLanguage;

  /// The engine that produced [text]; differs from the selected engine in
  /// bilingual mode.
  final SttEngine? engineUsed;

  /// Whisper's raw spoken-language ID in bilingual auto mode.
  final String? languageIdCode;

  /// What IndicConformer (or Whisper in Devanagari) heard, when it ran.
  final String? nepaliText;

  /// What Whisper heard in Latin script, when it ran. In bilingual auto mode
  /// Whisper is forced to English, so for Nepali speech this is its rough
  /// English rendering.
  final String? englishText;

  SpeechResult routed({
    required Duration extraElapsed,
    required LabLanguage requested,
    String? languageIdCode,
  }) =>
      SpeechResult(
        text,
        elapsed + extraElapsed,
        audioDuration,
        requested,
        detectedLanguage: detectedLanguage,
        engineUsed: engineUsed,
        languageIdCode: languageIdCode,
        nepaliText: nepaliText,
        englishText: englishText,
      );
  String get detectedLanguageLabel => switch (detectedLanguage.toLowerCase()) {
        'ne' => 'Nepali',
        'en' => 'English',
        '' => 'Not reported',
        _ => detectedLanguage,
      };
  double get realTimeFactor =>
      audioDuration == 0 ? 0 : elapsed.inMicroseconds / 1000000 / audioDuration;
}

class SttService {
  static const _nativeChannel =
      MethodChannel('bizablespeechlab/indicconformer');
  sherpa.OfflineRecognizer? _recognizer;
  sherpa.SpokenLanguageIdentification? _languageId;
  final manager = ModelManager();
  Duration loadElapsed = Duration.zero;
  SttEngine? loadedEngine;
  LabLanguage? loadedLanguage;
  String? evaluationDirectory;

  /// Whether the native IndicConformer model is loaded, so evaluation can run.
  bool get indicConformerLoaded =>
      loadedEngine == SttEngine.indicConformer ||
      loadedEngine == SttEngine.bilingual;

  Future<void> init(
    SttEngine engine,
    LabLanguage language, {
    void Function(String fileName, int received, int total)? onDownloadProgress,
  }) async {
    _freeSherpa();
    loadedEngine = null;
    loadedLanguage = null;

    switch (engine) {
      case SttEngine.indicConformer:
        loadElapsed = await _initIndicConformer(onDownloadProgress);
        loadedLanguage = LabLanguage.nepali;
      case SttEngine.whisper:
        await _nativeChannel.invokeMethod<Object?>('dispose');
        loadElapsed = await _initWhisper(language.whisperCode);
        loadedLanguage = language;
      case SttEngine.bilingual:
        // Both engines stay loaded so each recording can go to either one
        // without reloading a model.
        final indicElapsed = await _initIndicConformer(onDownloadProgress);
        final whisperElapsed =
            await _initWhisper(LabLanguage.english.whisperCode);
        if (language == LabLanguage.auto) _ensureLanguageId();
        loadElapsed = indicElapsed + whisperElapsed;
        loadedLanguage = language;
    }
    loadedEngine = engine;
  }

  /// Downloads (first launch only) and loads IndicConformer; returns the
  /// native load time, which excludes the download.
  Future<Duration> _initIndicConformer(
    void Function(String fileName, int received, int total)? onDownloadProgress,
  ) async {
    final status =
        await _nativeChannel.invokeMapMethod<String, Object?>('modelStatus');
    if (status == null) {
      throw StateError('IndicConformer model status was not returned.');
    }
    evaluationDirectory = status['evaluationDirectory'] as String?;
    if (status['available'] != true) {
      final modelPath = status['modelPath'];
      final vocabularyPath = status['vocabularyPath'];
      if (modelPath is! String || vocabularyPath is! String) {
        throw StateError('IndicConformer download paths were not returned.');
      }
      try {
        await manager.downloadIndicConformer(
          modelPath: modelPath,
          vocabularyPath: vocabularyPath,
          onProgress: onDownloadProgress,
        );
      } on SocketException catch (error) {
        throw StateError(
          'Could not reach the model host. Connect to the internet and retry. '
          '$error',
        );
      } on HttpException catch (error) {
        throw StateError('IndicConformer download failed: $error');
      } on TimeoutException catch (error) {
        throw StateError(
          'IndicConformer download timed out. Connect to a faster network '
          'and retry. $error',
        );
      }
      final downloadedStatus =
          await _nativeChannel.invokeMapMethod<String, Object?>('modelStatus');
      if (downloadedStatus?['available'] != true) {
        throw StateError(
          'IndicConformer download did not produce usable files. '
          '${downloadedStatus?['detail'] ?? ''}',
        );
      }
    }
    final response = await _nativeChannel.invokeMapMethod<String, Object?>(
      'initialize',
    );
    if (response == null || response['initialized'] != true) {
      throw StateError('IndicConformer did not initialize successfully.');
    }
    final loadMs = response['loadElapsedMs'];
    if (loadMs is! num) {
      throw StateError('IndicConformer did not report its load duration.');
    }
    return Duration(milliseconds: loadMs.toInt());
  }

  Future<({String encoder, String decoder, String tokens})>
      _whisperFiles() async => (
            encoder: await manager.requireFile('whisper/encoder.int8.onnx'),
            decoder: await manager.requireFile('whisper/decoder.int8.onnx'),
            tokens: await manager.requireFile('whisper/tokens.txt'),
          );

  Future<Duration> _initWhisper(String languageCode) async {
    final watch = Stopwatch()..start();
    sherpa.initBindings();
    final files = await _whisperFiles();
    final model = sherpa.OfflineModelConfig(
      whisper: sherpa.OfflineWhisperModelConfig(
        encoder: files.encoder,
        decoder: files.decoder,
        language: languageCode,
        task: 'transcribe',
        tailPaddings: 1000,
      ),
      tokens: files.tokens,
      numThreads: 2,
      debug: false,
      provider: 'cpu',
      modelType: 'whisper',
    );
    _recognizer = await sherpa.OfflineRecognizer.createAsync(
        sherpa.OfflineRecognizerConfig(model: model));
    watch.stop();
    return watch.elapsed;
  }

  /// Whisper spoken-language ID, created on first use in auto mode only, so
  /// forced-language use does not hold a second copy of the Whisper model.
  sherpa.SpokenLanguageIdentification _ensureLanguageId() {
    final existing = _languageId;
    if (existing != null) return existing;
    final recognizerModel = _recognizer?.config.model.whisper ??
        (throw StateError('Whisper must be loaded before language ID.'));
    return _languageId = sherpa.SpokenLanguageIdentification(
      sherpa.SpokenLanguageIdentificationConfig(
        whisper: sherpa.SpokenLanguageIdentificationWhisperConfig(
          encoder: recognizerModel.encoder,
          decoder: recognizerModel.decoder,
        ),
        numThreads: 2,
        provider: 'cpu',
      ),
    );
  }

  Future<SpeechResult> recognize(
    String wavPath,
    SttEngine engine,
    LabLanguage language,
  ) async {
    switch (engine) {
      case SttEngine.indicConformer:
        return _recognizeIndicConformer(wavPath, LabLanguage.nepali);
      case SttEngine.whisper:
        return _recognizeWhisper(_readWave(wavPath), language);
      case SttEngine.bilingual:
        if (language != LabLanguage.auto) {
          return bilingualRoute(language) == SttEngine.whisper
              ? _recognizeWhisper(_readWave(wavPath), language)
              : _recognizeIndicConformer(wavPath, language);
        }
        // Mixed Nepali + English speech is shown both ways, so auto mode runs
        // both models: IndicConformer on its native thread while language ID
        // and Whisper (forced to English) run here. Language ID only picks
        // which transcript goes to bizAble.
        final wave = _readWave(wavPath);
        final watch = Stopwatch()..start();
        final nepaliFuture =
            _recognizeIndicConformer(wavPath, LabLanguage.nepali);
        final String heard;
        final SpeechResult english;
        try {
          final identifier = _ensureLanguageId();
          final stream = identifier.createStream();
          try {
            stream.acceptWaveform(
                samples: wave.samples, sampleRate: wave.sampleRate);
            heard = identifier.compute(stream).lang;
          } finally {
            stream.free();
          }
          english = _recognizeWhisper(wave, LabLanguage.english);
        } catch (_) {
          unawaited(nepaliFuture.then((_) {}, onError: (_) {}));
          rethrow;
        }
        final nepali = await nepaliFuture;
        watch.stop();
        final chosen =
            bilingualRoute(language, detectedLanguage: heard) ==
                    SttEngine.whisper
                ? english
                : nepali;
        return SpeechResult(
          chosen.text,
          watch.elapsed,
          chosen.audioDuration,
          language,
          detectedLanguage: chosen.detectedLanguage,
          engineUsed: chosen.engineUsed,
          languageIdCode: heard,
          nepaliText: nepali.text,
          englishText: english.text,
        );
    }
  }

  Future<SpeechResult> _recognizeIndicConformer(
    String wavPath,
    LabLanguage requested,
  ) async {
    final response = await _nativeChannel.invokeMapMethod<String, Object?>(
      'recognize',
      {'wavPath': wavPath},
    );
    if (response == null || response['text'] is! String) {
      throw StateError('IndicConformer returned an invalid transcript.');
    }
    final elapsedMs = response['elapsedMs'];
    final audioDuration = response['audioDurationSeconds'];
    if (elapsedMs is! num || audioDuration is! num) {
      throw StateError('IndicConformer returned invalid timing metadata.');
    }
    if (response['detectedLanguage'] != 'ne') {
      throw StateError('IndicConformer returned an unexpected language code.');
    }
    return SpeechResult(
      response['text']! as String,
      Duration(milliseconds: elapsedMs.toInt()),
      audioDuration.toDouble(),
      requested,
      detectedLanguage: 'ne',
      engineUsed: SttEngine.indicConformer,
      nepaliText: response['text']! as String,
    );
  }

  sherpa.WaveData _readWave(String wavPath) {
    final wave = sherpa.readWave(wavPath);
    if (wave.samples.isEmpty || wave.sampleRate <= 0) {
      throw StateError(
          'The recording is empty or is not a readable PCM WAV file.');
    }
    return wave;
  }

  SpeechResult _recognizeWhisper(sherpa.WaveData wave, LabLanguage language) {
    final recognizer =
        _recognizer ?? (throw StateError('STT model is not ready.'));
    final watch = Stopwatch()..start();
    final stream = recognizer.createStream();
    try {
      stream.acceptWaveform(samples: wave.samples, sampleRate: wave.sampleRate);
      recognizer.decode(stream);
      watch.stop();
      final result = recognizer.getResult(stream);
      final devanagari = containsDevanagari(result.text);
      return SpeechResult(
        result.text,
        watch.elapsed,
        wave.samples.length / wave.sampleRate,
        language,
        detectedLanguage: result.lang.isNotEmpty
            ? result.lang
            : language == LabLanguage.english
                ? 'en'
                : '',
        engineUsed: SttEngine.whisper,
        nepaliText: devanagari ? result.text : null,
        englishText: devanagari ? null : result.text,
      );
    } finally {
      stream.free();
    }
  }

  Future<Map<String, Object?>> evaluateManifest(String manifestPath) async {
    if (!indicConformerLoaded) {
      throw StateError('Initialize IndicConformer before running evaluation.');
    }
    final response = await _nativeChannel.invokeMapMethod<String, Object?>(
      'evaluate',
      {'manifestPath': manifestPath},
    );
    if (response == null) {
      throw StateError('IndicConformer evaluation returned no results.');
    }
    return response;
  }

  void _freeSherpa() {
    _recognizer?.free();
    _recognizer = null;
    _languageId?.free();
    _languageId = null;
  }

  void dispose() => _freeSherpa();
}

class RecordingService {
  final recorder = AudioRecorder();
  String? path;
  DateTime? started;

  Future<void> start() async {
    final permission = await Permission.microphone.request();
    if (!permission.isGranted) {
      throw StateError(
          'Microphone permission was denied. Enable it in Android settings.');
    }
    final dir = await getTemporaryDirectory();
    path =
        '${dir.path}/bizable_recording_${DateTime.now().millisecondsSinceEpoch}.wav';
    started = DateTime.now();
    await recorder.start(
        const RecordConfig(
            encoder: AudioEncoder.wav, sampleRate: 16000, numChannels: 1),
        path: path!);
  }

  Future<String?> stop() async => recorder.stop();
  Future<void> dispose() => recorder.dispose();
}

class WavMetadata {
  const WavMetadata({
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.dataBytes,
  });

  final int sampleRate;
  final int channels;
  final int bitsPerSample;
  final int dataBytes;

  double get duration => sampleRate == 0 || channels == 0 || bitsPerSample == 0
      ? 0
      : dataBytes / (sampleRate * channels * (bitsPerSample / 8));
}

Future<WavMetadata> readWavMetadata(String path) async {
  final bytes = await File(path).readAsBytes();
  if (bytes.length < 44) {
    throw StateError('Recording is too short or is not a readable WAV file.');
  }

  String ascii(int offset, int length) =>
      String.fromCharCodes(bytes.sublist(offset, offset + length));
  if (ascii(0, 4) != 'RIFF' || ascii(8, 4) != 'WAVE') {
    throw StateError('Recording is not a RIFF/WAVE PCM file.');
  }

  final view = ByteData.sublistView(bytes);
  var offset = 12;
  int? sampleRate;
  int? channels;
  int? bitsPerSample;
  int dataBytes = 0;
  while (offset + 8 <= bytes.length) {
    final chunk = ascii(offset, 4);
    final size = view.getUint32(offset + 4, Endian.little);
    if (chunk == 'fmt ' && offset + 16 <= bytes.length) {
      channels = view.getUint16(offset + 10, Endian.little);
      sampleRate = view.getUint32(offset + 12, Endian.little);
      bitsPerSample = view.getUint16(offset + 22, Endian.little);
    } else if (chunk == 'data') {
      dataBytes = size;
      break;
    }
    offset += 8 + size;
  }

  if (sampleRate == null ||
      channels == null ||
      bitsPerSample == null ||
      dataBytes <= 0) {
    throw StateError('Recording has missing or empty WAV audio data.');
  }
  return WavMetadata(
    sampleRate: sampleRate,
    channels: channels,
    bitsPerSample: bitsPerSample,
    dataBytes: dataBytes,
  );
}

class Benchmark {
  Benchmark(
      {required this.kind, required this.elapsed, required this.duration});
  final String kind;
  final Duration elapsed;
  final double duration;
  double get realTimeFactor =>
      duration == 0 ? 0 : elapsed.inMicroseconds / 1000000 / duration;
  Map<String, Object> toJson() => {
        'kind': kind,
        'elapsedMs': elapsed.inMilliseconds,
        'duration': duration,
        'rtf': realTimeFactor
      };
}

class BenchmarkStore {
  Future<File> get _file async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}/bizable_benchmarks.json');
  }

  Future<List<Map<String, Object?>>> load() async {
    final file = await _file;
    if (!await file.exists()) return [];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((item) {
            return item.map((key, value) => MapEntry(key.toString(), value));
          })
          .where((record) => record['kind'] == 'stt')
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> save(List<Map<String, Object?>> records) async {
    final file = await _file;
    await file.parent.create(recursive: true);
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(records),
    );
  }

  Future<void> clear() async {
    final file = await _file;
    if (await file.exists()) await file.delete();
  }
}

void main() => runApp(const BizAbleSpeechLab());

class BizAbleSpeechLab extends StatefulWidget {
  const BizAbleSpeechLab({super.key});
  @override
  State<BizAbleSpeechLab> createState() => _BizAbleSpeechLabState();
}

class _BizAbleSpeechLabState extends State<BizAbleSpeechLab>
    with WidgetsBindingObserver {
  final stt = SttService();
  final recording = RecordingService();
  final benchmarkStore = BenchmarkStore();
  Timer? recordingTimer;
  List<Map<String, Object?>> benchmarkHistory = [];
  int tab = 0;
  SttEngine engine = SttEngine.bilingual;
  bool sttLoading = false, recordingNow = false, sttReady = false;
  String? sttError;
  String? modelDownloadMessage;
  double? modelDownloadProgress;
  final transcript = TextEditingController();
  final evaluationManifest = TextEditingController();
  LabLanguage language = LabLanguage.auto;
  String? sttDetectedLanguage;
  String? sttDetectedLanguageLabel;
  String? sttRouteDescription;
  String? sttNepaliText;
  String? sttEnglishText;
  DateTime? recordingStarted;
  Duration? sttElapsed;
  double sttAudioDuration = 0;
  Map<String, Object?>? indicEvaluationResult;
  bool evaluating = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      initStt();
      _loadBenchmarks();
    });
  }

  Future<void> _loadBenchmarks() async {
    final records = await benchmarkStore.load();
    if (!mounted) return;
    setState(() => benchmarkHistory = records);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    recordingTimer?.cancel();
    stt.dispose();
    recording.dispose();
    transcript.dispose();
    evaluationManifest.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      if (recordingNow) {
        stopRecording();
      }
    }
  }

  Future<void> initStt() async {
    if (sttLoading) return;
    setState(() {
      sttLoading = true;
      sttError = null;
      sttReady = false;
      modelDownloadMessage = null;
      modelDownloadProgress = null;
    });
    try {
      await stt.init(
        engine,
        language,
        onDownloadProgress: (fileName, received, total) {
          if (!mounted) return;
          setState(() {
            modelDownloadMessage = 'Downloading $fileName — '
                '${(received / (1024 * 1024)).toStringAsFixed(1)} / '
                '${(total / (1024 * 1024)).toStringAsFixed(1)} MB';
            modelDownloadProgress =
                total > 0 ? (received / total).clamp(0, 1).toDouble() : null;
          });
        },
      );
      sttReady = true;
    } catch (e) {
      sttError = _errorMessage(e);
    }
    if (mounted) {
      setState(() {
        sttLoading = false;
        modelDownloadMessage = null;
        modelDownloadProgress = null;
      });
    }
  }

  Future<void> _recordBenchmark(Map<String, Object?> record) async {
    benchmarkHistory = [
      record..['timestamp'] = DateTime.now().toIso8601String(),
      ...benchmarkHistory,
    ];
    await benchmarkStore.save(benchmarkHistory);
    if (mounted) setState(() {});
  }

  Future<void> startRecording() async {
    try {
      await recording.start();
      recordingStarted = DateTime.now();
      recordingTimer?.cancel();
      recordingTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (mounted) setState(() {});
      });
      setState(() => recordingNow = true);
    } catch (e) {
      final status = await Permission.microphone.status;
      if (status.isPermanentlyDenied) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text(
              'Microphone access is blocked. Open Android settings to enable it.'),
          action: SnackBarAction(
            label: 'Settings',
            onPressed: openAppSettings,
          ),
        ));
      } else {
        _show('$e');
      }
    }
  }

  Future<void> stopRecording() async {
    await recording.stop();
    recordingTimer?.cancel();
    recordingTimer = null;
    recordingStarted = null;
    if (mounted) setState(() => recordingNow = false);
    final path = recording.path;
    if (path == null) return;
    try {
      final metadata = await readWavMetadata(path);
      if (metadata.channels != 1 ||
          metadata.sampleRate != 16000 ||
          metadata.bitsPerSample != 16) {
        _show(
            'Unexpected WAV: ${metadata.channels} channel(s), ${metadata.sampleRate} Hz, ${metadata.bitsPerSample}-bit. Expected mono 16 kHz PCM 16-bit.');
        return;
      }
      if (metadata.duration < 0.25) {
        _show('Recording is too short (${_duration(metadata.duration)}).');
        return;
      }
      _show(
          'Recording valid: ${_duration(metadata.duration)}, mono 16 kHz PCM.');
    } catch (e) {
      _show('$e');
    }
  }

  Future<void> recognize() async {
    final file = recording.path;
    if (file == null || !await File(file).exists()) {
      _show('Record a non-empty WAV file first.');
      return;
    }
    try {
      final metadata = await readWavMetadata(file);
      if (metadata.channels != 1 ||
          metadata.sampleRate != 16000 ||
          metadata.bitsPerSample != 16 ||
          metadata.duration < 0.25) {
        _show(
            'Recording must be at least 0.25 seconds of mono 16 kHz 16-bit PCM.');
        return;
      }
    } catch (e) {
      _show('$e');
      return;
    }
    setState(() {
      sttLoading = true;
      sttError = null;
      sttDetectedLanguage = null;
      sttDetectedLanguageLabel = null;
      sttRouteDescription = null;
      sttNepaliText = null;
      sttEnglishText = null;
    });
    try {
      final selectedLanguage =
          engine == SttEngine.indicConformer ? LabLanguage.nepali : language;
      if (!sttReady ||
          stt.loadedEngine != engine ||
          (engine == SttEngine.whisper &&
              stt.loadedLanguage != selectedLanguage)) {
        await stt.init(engine, selectedLanguage);
        sttReady = true;
      }
      final result = await stt.recognize(file, engine, selectedLanguage);
      if (result.text.trim().isEmpty) {
        sttError = result.engineUsed == SttEngine.indicConformer
            ? 'IndicConformer returned no text. Check that the recording is clear Nepali speech.'
            : engine == SttEngine.bilingual
                ? 'Whisper returned no text. Speak a little longer, or choose Nepali if you spoke Nepali.'
                : 'No speech was transcribed. For Nepali, use IndicConformer or the Nepali + English engine.';
      }
      // Spoken numbers as digits: "दस हजार", "10 hajar", "ten thousand" → 10000.
      transcript.text = normalizeSpokenNumbers(result.text);
      sttNepaliText = result.nepaliText;
      sttEnglishText = result.englishText;
      sttDetectedLanguage = result.detectedLanguage;
      sttDetectedLanguageLabel = result.detectedLanguageLabel;
      sttRouteDescription = engine == SttEngine.bilingual
          ? [
              if (result.languageIdCode != null)
                'language ID heard "${result.languageIdCode}"',
              '${result.nepaliText != null && result.englishText != null ? 'bizAble gets' : 'transcribed by'} '
                  '${result.engineUsed?.label ?? 'unknown engine'}',
            ].join(', ')
          : null;
      sttElapsed = result.elapsed;
      sttAudioDuration = result.audioDuration;
      await _recordBenchmark({
        'kind': 'stt',
        'engine': engine.label,
        'language': selectedLanguage.label,
        'detectedLanguage': result.detectedLanguage,
        if (result.engineUsed != null) 'engineUsed': result.engineUsed!.label,
        if (result.languageIdCode != null)
          'languageId': result.languageIdCode,
        'elapsedMs': result.elapsed.inMilliseconds,
        'duration': result.audioDuration,
        'rtf': result.realTimeFactor,
      });
    } catch (e) {
      sttError = _errorMessage(e);
    }
    if (mounted) setState(() => sttLoading = false);
  }

  Future<void> evaluateIndicConformer() async {
    final manifestPath = evaluationManifest.text.trim();
    if (!sttReady || !stt.indicConformerLoaded) {
      _show('Initialize IndicConformer or Nepali + English before evaluation.');
      return;
    }
    if (manifestPath.isEmpty) {
      _show('Enter the evaluation manifest path shown by the model setup.');
      return;
    }
    setState(() {
      evaluating = true;
      indicEvaluationResult = null;
      sttError = null;
    });
    try {
      indicEvaluationResult = await stt.evaluateManifest(manifestPath);
    } catch (e) {
      sttError = '$e';
    }
    if (mounted) setState(() => evaluating = false);
  }

  void _show(String message) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));
  String _errorMessage(Object error) {
    final message = error.toString();
    const badStatePrefix = 'Bad state: ';
    return message.startsWith(badStatePrefix)
        ? message.substring(badStatePrefix.length)
        : message;
  }

  String _duration(double value) => '${value.toStringAsFixed(2)} s';

  Future<void> _deleteTemporaryFiles() async {
    final path = recording.path;
    if (path != null) {
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
    setState(() {
      recording.path = null;
    });
    _show('Temporary recording cleared.');
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
        theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(seedColor: _indigo),
            scaffoldBackgroundColor: _background),
        home: Builder(builder: (context) {
          return Scaffold(
            appBar: AppBar(title: const Text('BizAble Speech Lab'), actions: [
              IconButton(
                  onPressed: sttLoading ? null : initStt,
                  tooltip: 'Retry speech recognition model loading',
                  icon: const Icon(Icons.refresh))
            ]),
            body: IndexedStack(index: tab, children: [_stt(), _benchmarks()]),
            bottomNavigationBar: NavigationBar(
                selectedIndex: tab,
                onDestinationSelected: (i) => setState(() => tab = i),
                destinations: const [
                  NavigationDestination(
                      icon: Icon(Icons.mic), label: 'Speech to Text'),
                  NavigationDestination(
                      icon: Icon(Icons.speed), label: 'Benchmarks')
                ]),
          );
        }));
  }

  Widget _shell(String title, Widget child) => SafeArea(
          child: ListView(padding: const EdgeInsets.all(16), children: [
        Text(title,
            style: Theme.of(context)
                .textTheme
                .headlineSmall
                ?.copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 16),
        child
      ]));
  Widget _status(String label, String value, {bool error = false}) => Card(
      child: ListTile(
          leading: Icon(error ? Icons.error_outline : Icons.offline_bolt,
              color: error ? Colors.red : _indigo),
          title: Text(label),
          subtitle: Text(value),
          trailing: const Icon(Icons.chevron_right)));

  Widget _stt() => _shell(
      'Speech to Text',
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text(
            'Nepali + English (bizAble) keeps both models loaded. Auto runs both on each recording and shows the speech in Nepali, in Latin script and in English, with spoken numbers as digits; Whisper language ID picks which one bizAble gets. IndicConformer downloads its model on first launch; all recognition runs locally.'),
        const SizedBox(height: 12),
        DropdownButtonFormField<SttEngine>(
            initialValue: engine,
            decoration: const InputDecoration(
                labelText: 'Speech recognition engine',
                border: OutlineInputBorder()),
            items: SttEngine.values
                .map((value) =>
                    DropdownMenuItem(value: value, child: Text(value.label)))
                .toList(),
            onChanged: sttLoading
                ? null
                : (value) {
                    if (value == null) return;
                    setState(() {
                      engine = value;
                      if (!value.languages.contains(language)) {
                        language = value.languages.first;
                      }
                      sttReady = false;
                      sttError = null;
                    });
                    unawaited(initStt());
                  }),
        const SizedBox(height: 12),
        if (engine != SttEngine.indicConformer)
          DropdownButtonFormField<LabLanguage>(
              key: ValueKey(engine),
              initialValue: language,
              decoration: const InputDecoration(
                  labelText: 'Language / experiment',
                  border: OutlineInputBorder()),
              items: engine.languages
                  .map((l) => DropdownMenuItem(
                      value: l, child: Text(l.labelFor(engine))))
                  .toList(),
              onChanged: sttLoading
                  ? null
                  : (value) {
                      if (value != null) setState(() => language = value);
                    })
        else
          const Align(
              alignment: Alignment.centerLeft,
              child: Text('IndicConformer recognizes Nepali only.')),
        const SizedBox(height: 16),
        if (modelDownloadMessage != null) ...[
          Text(modelDownloadMessage!),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: modelDownloadProgress),
          const SizedBox(height: 8),
        ],
        OutlinedButton.icon(
            onPressed: sttLoading ? null : initStt,
            icon: const Icon(Icons.download_done),
            label: Text(sttLoading
                ? modelDownloadMessage == null
                    ? 'Loading STT model…'
                    : 'Downloading model…'
                : 'Initialize ${engine.label}')),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
              child: FilledButton.icon(
                  onPressed: recordingNow || sttLoading ? null : startRecording,
                  icon: const Icon(Icons.mic),
                  label: const Text('Start recording'))),
          const SizedBox(width: 8),
          Expanded(
              child: OutlinedButton.icon(
                  onPressed: recordingNow ? stopRecording : null,
                  icon: const Icon(Icons.stop),
                  label: const Text('Stop')))
        ]),
        const SizedBox(height: 8),
        Text(recordingNow
            ? 'Recording… ${recordingStarted == null ? '' : '${DateTime.now().difference(recordingStarted!).inSeconds}s'}'
            : 'Ready. WAV: mono PCM at 16 kHz.'),
        const SizedBox(height: 12),
        FilledButton.icon(
            onPressed: recordingNow || sttLoading ? null : recognize,
            icon: const Icon(Icons.transcribe),
            label: Text(sttLoading ? 'Recognizing…' : 'Recognize locally')),
        TextButton.icon(
          onPressed: _deleteTemporaryFiles,
          icon: const Icon(Icons.delete_outline),
          label: const Text('Delete temporary audio'),
        ),
        if (sttError != null)
          Padding(
              padding: const EdgeInsets.only(top: 8),
              child:
                  Text(sttError!, style: const TextStyle(color: Colors.red))),
        const SizedBox(height: 16),
        TextField(
            controller: transcript,
            maxLines: 6,
            decoration: const InputDecoration(
                labelText: 'Editable transcript',
                border: OutlineInputBorder())),
        const SizedBox(height: 8),
        Row(children: [
          TextButton(
              onPressed: () => transcript.clear(), child: const Text('Clear')),
          TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: transcript.text));
                _show('Transcript copied.');
              },
              child: const Text('Copy transcript')),
          if (sttElapsed != null) Text('STT: ${sttElapsed!.inMilliseconds} ms')
        ]),
        if (sttDetectedLanguage != null)
          Text(
              'Detected language: ${sttDetectedLanguageLabel ?? sttDetectedLanguage}'),
        if (sttRouteDescription != null) Text('Routing: $sttRouteDescription'),
        const SizedBox(height: 12),
        _bothLanguages(),
        _bizAblePreview(),
      ]));

  /// The last recording in Nepali (Devanagari), the same words in Latin
  /// script, and Whisper's English, each with numbers as digits.
  Widget _bothLanguages() {
    final nepali = sttNepaliText?.trim() ?? '';
    final english = sttEnglishText?.trim() ?? '';
    if (nepali.isEmpty && english.isEmpty) return const SizedBox.shrink();
    final rows = <(String, String)>[
      if (nepali.isNotEmpty) ('नेपाली', normalizeSpokenNumbers(nepali)),
      if (nepali.isNotEmpty) ('Roman', toRomanTranscript(nepali)),
      if (english.isNotEmpty) ('English', normalizeSpokenNumbers(english)),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Nepali and English',
                style: Theme.of(context).textTheme.titleSmall),
            for (final (label, text) in rows)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                        width: 64,
                        child: Text(label,
                            style:
                                const TextStyle(fontWeight: FontWeight.w600))),
                    Expanded(child: SelectableText(text)),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Use as transcript',
                      icon: const Icon(Icons.input, size: 18),
                      onPressed: () => transcript.text = text,
                    ),
                  ],
                ),
              ),
            if (english.isNotEmpty && nepali.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'English is Whisper Tiny forced to English; for Nepali speech it is a rough translation.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// What bizAble's assistant would receive and draft from the transcript.
  /// Follows edits, so Nepali or English can also be typed to test it.
  Widget _bizAblePreview() => ValueListenableBuilder<TextEditingValue>(
        valueListenable: transcript,
        builder: (context, value, _) {
          if (value.text.trim().isEmpty) return const SizedBox.shrink();
          final command = toBizAbleCommand(value.text);
          final draft = BizAbleDraftPreview.parse(command);
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('bizAble entry',
                      style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 4),
                  SelectableText('Sent to the assistant: $command'),
                  const SizedBox(height: 4),
                  Text(draft.describe()),
                ],
              ),
            ),
          );
        },
      );

  Widget _benchmarks() => _shell(
      'Benchmarks / Model Info',
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Only measured values are shown here.'),
        const SizedBox(height: 12),
        _status(
          'STT model',
          sttError ?? (sttReady ? 'Ready — ${engine.label}' : 'Not loaded'),
          error: sttError != null,
        ),
        const SizedBox(height: 12),
        Text(jsonEncode({
          'selectedLanguage': language.labelFor(engine),
          'sttElapsedMs': sttElapsed?.inMilliseconds,
          'sttAudioDuration': sttAudioDuration,
          'sttRtf': sttElapsed == null || sttAudioDuration == 0
              ? null
              : sttElapsed!.inMicroseconds / 1000000 / sttAudioDuration,
          'sttLoadMs': stt.loadElapsed.inMilliseconds,
          'offlineNote':
              'No speech data is uploaded; IndicConformer needs network for its initial model download.'
        })),
        const SizedBox(height: 12),
        const Text(
            'All engines run inference locally. IndicConformer needs internet access for its initial model download; speech data is not uploaded.'),
        const SizedBox(height: 12),
        const Text(
          'IndicConformer evaluation uses 30–50 consented, anonymized Nepali clips from at least two speakers. Audio and transcripts are processed locally; individual results are not saved to benchmark history.',
        ),
        const SizedBox(height: 8),
        TextField(
          controller: evaluationManifest,
          keyboardType: TextInputType.text,
          decoration: InputDecoration(
            labelText: 'Local evaluation TSV path',
            hintText: stt.evaluationDirectory == null
                ? 'Initialize IndicConformer to show the evaluation folder'
                : '${stt.evaluationDirectory}/manifest.tsv',
            border: const OutlineInputBorder(),
          ),
        ),
        if (stt.evaluationDirectory != null)
          SelectableText('Evaluation folder: ${stt.evaluationDirectory}'),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: evaluating ||
                  sttLoading ||
                  !sttReady ||
                  !stt.indicConformerLoaded
              ? null
              : evaluateIndicConformer,
          icon: const Icon(Icons.fact_check_outlined),
          label:
              Text(evaluating ? 'Evaluating locally…' : 'Run ASR evaluation'),
        ),
        if (indicEvaluationResult != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SelectableText(
              jsonEncode(indicEvaluationResult),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 12),
        Row(children: [
          const Expanded(
            child: Text('Saved benchmark history',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          TextButton(
            onPressed: benchmarkHistory.isEmpty
                ? null
                : () async {
                    await benchmarkStore.clear();
                    if (mounted) setState(() => benchmarkHistory = []);
                  },
            child: const Text('Clear'),
          ),
        ]),
        if (benchmarkHistory.isEmpty)
          const Text('No completed measurements yet.')
        else
          for (final record in benchmarkHistory)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  jsonEncode(record),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
      ]));
}
