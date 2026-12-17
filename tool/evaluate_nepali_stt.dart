import 'dart:convert';
import 'dart:io';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

class _Sample {
  const _Sample(this.speaker, this.audioPath, this.reference);

  final String speaker;
  final String audioPath;
  final String reference;
}

Future<void> main(List<String> args) async {
  final options = _parseArguments(args);
  final manifestPath = _requiredOption(options, 'manifest');
  final encoderPath = _requiredOption(options, 'encoder');
  final decoderPath = _requiredOption(options, 'decoder');
  final tokensPath = _requiredOption(options, 'tokens');
  final language = options['language'] ?? 'auto';
  if (language != 'auto' && language != 'ne') {
    throw ArgumentError.value(language, '--language', 'Use auto or ne.');
  }
  for (final path in [encoderPath, decoderPath, tokensPath]) {
    if (!File(path).existsSync()) {
      throw FileSystemException('Whisper model file not found', path);
    }
  }
  final modelBytes = [encoderPath, decoderPath, tokensPath]
      .fold<int>(0, (total, path) => total + File(path).lengthSync());

  final manifest = File(manifestPath).absolute;
  if (!manifest.existsSync()) {
    throw FileSystemException('Evaluation manifest not found', manifest.path);
  }
  final samples = _readManifest(manifest);
  if (samples.isEmpty) {
    throw FormatException('Evaluation manifest contains no samples.');
  }

  sherpa.initBindings();
  final recognizer = await sherpa.OfflineRecognizer.createAsync(
    sherpa.OfflineRecognizerConfig(
      model: sherpa.OfflineModelConfig(
        whisper: sherpa.OfflineWhisperModelConfig(
          encoder: encoderPath,
          decoder: decoderPath,
          language: language == 'auto' ? '' : language,
          task: 'transcribe',
          tailPaddings: 1000,
        ),
        tokens: tokensPath,
        numThreads: 2,
        debug: false,
        provider: 'cpu',
        modelType: 'whisper',
      ),
    ),
  );

  var totalWordErrors = 0;
  var totalReferenceWords = 0;
  var totalCharacterErrors = 0;
  var totalReferenceCharacters = 0;
  var correctlyDetectedNepali = 0;
  var emptyTranscripts = 0;
  var totalAudioSeconds = 0.0;
  var totalInferenceSeconds = 0.0;
  final sampleResults = <Map<String, Object>>[];

  try {
    for (final sample in samples) {
      final wave = sherpa.readWave(sample.audioPath);
      if (wave.samples.isEmpty || wave.sampleRate != 16000) {
        throw StateError(
          'Expected non-empty 16 kHz WAV audio: ${sample.audioPath}',
        );
      }

      final stream = recognizer.createStream();
      try {
        stream.acceptWaveform(
          samples: wave.samples,
          sampleRate: wave.sampleRate,
        );
        final watch = Stopwatch()..start();
        recognizer.decode(stream);
        watch.stop();
        final result = recognizer.getResult(stream);
        final normalizedReference = normalizeNepaliText(sample.reference);
        final normalizedHypothesis = normalizeNepaliText(result.text);
        final referenceWords = _words(normalizedReference);
        final hypothesisWords = _words(normalizedHypothesis);
        final referenceCharacters = normalizedReference.runes.toList();
        final hypothesisCharacters = normalizedHypothesis.runes.toList();
        final audioSeconds = wave.samples.length / wave.sampleRate;
        final inferenceSeconds = watch.elapsedMicroseconds / 1000000;

        totalWordErrors += editDistance(referenceWords, hypothesisWords);
        totalReferenceWords += referenceWords.length;
        totalCharacterErrors +=
            editDistance(referenceCharacters, hypothesisCharacters);
        totalReferenceCharacters += referenceCharacters.length;
        if (result.lang.toLowerCase() == 'ne') {
          correctlyDetectedNepali++;
        }
        if (normalizedHypothesis.isEmpty) emptyTranscripts++;
        totalAudioSeconds += audioSeconds;
        totalInferenceSeconds += inferenceSeconds;
        sampleResults.add({
          'speaker': sample.speaker,
          'language': result.lang,
          'audioSeconds': audioSeconds,
          'inferenceMs': watch.elapsedMilliseconds,
          'reference': sample.reference,
          'hypothesis': result.text,
        });
      } finally {
        stream.free();
      }
    }
  } finally {
    recognizer.free();
  }

  stdout.writeln(
    jsonEncode({
      'encoder': Uri.file(encoderPath).pathSegments.last,
      'decoder': Uri.file(decoderPath).pathSegments.last,
      'tokens': Uri.file(tokensPath).pathSegments.last,
      'modelBytes': modelBytes,
      'languageMode': language,
      'sampleCount': samples.length,
      'speakerCount': samples.map((sample) => sample.speaker).toSet().length,
      'wordErrors': totalWordErrors,
      'referenceWordCount': totalReferenceWords,
      'wordErrorRate': _ratio(totalWordErrors, totalReferenceWords),
      'characterErrors': totalCharacterErrors,
      'referenceCharacterCount': totalReferenceCharacters,
      'characterErrorRate':
          _ratio(totalCharacterErrors, totalReferenceCharacters),
      'nepaliLanguageIdAccuracy': language == 'auto'
          ? _ratio(correctlyDetectedNepali, samples.length)
          : null,
      'emptyTranscripts': emptyTranscripts,
      'audioSeconds': totalAudioSeconds,
      'inferenceSeconds': totalInferenceSeconds,
      'realTimeFactor': _ratio(totalInferenceSeconds, totalAudioSeconds),
      'samples': sampleResults,
    }),
  );
}

Map<String, String> _parseArguments(List<String> args) {
  final result = <String, String>{};
  for (var index = 0; index < args.length; index += 2) {
    final option = args[index];
    if (!option.startsWith('--') || index + 1 >= args.length) {
      throw const FormatException(
        'Use --manifest, --encoder, --decoder, --tokens, and optional --language auto|ne.',
      );
    }
    result[option.substring(2)] = args[index + 1];
  }
  return result;
}

String _requiredOption(Map<String, String> options, String name) {
  final value = options[name];
  if (value == null || value.isEmpty) {
    throw ArgumentError('Missing required --$name option.');
  }
  return value;
}

List<_Sample> _readManifest(File manifest) {
  final samples = <_Sample>[];
  for (final line in manifest.readAsLinesSync()) {
    if (line.trim().isEmpty || line.startsWith('#')) continue;
    final fields = line.split('\t');
    if (fields.length != 3 ||
        fields[0].isEmpty ||
        fields[1].isEmpty ||
        fields[2].trim().isEmpty) {
      throw FormatException(
        'Expected speaker<TAB>wav-path<TAB>reference in ${manifest.path}: $line',
      );
    }
    final audioPath = _resolvePath(manifest.parent.path, fields[1]);
    if (!File(audioPath).existsSync()) {
      throw FileSystemException('Evaluation audio not found', audioPath);
    }
    samples.add(_Sample(fields[0], audioPath, fields[2]));
  }
  return samples;
}

String _resolvePath(String directory, String path) {
  final isWindowsAbsolute =
      Platform.isWindows && RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);
  if (path.startsWith(Platform.pathSeparator) || isWindowsAbsolute) {
    return path;
  }
  return '$directory${Platform.pathSeparator}$path';
}

String normalizeNepaliText(String text) {
  const punctuation = '.,!?;:।॥()[]{}"“”‘’\'-–—/\\';
  final normalized = StringBuffer();
  for (final rune in text.toLowerCase().runes) {
    if (rune >= 0x0966 && rune <= 0x096f) {
      normalized.write(rune - 0x0966);
    } else if (punctuation.contains(String.fromCharCode(rune))) {
      normalized.write(' ');
    } else {
      normalized.write(String.fromCharCode(rune));
    }
  }
  return normalized.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}

List<String> _words(String text) => text.isEmpty ? const [] : text.split(' ');

int editDistance<T>(List<T> reference, List<T> hypothesis) {
  var previous = List<int>.generate(hypothesis.length + 1, (index) => index);
  for (var row = 1; row <= reference.length; row++) {
    final current = List<int>.filled(hypothesis.length + 1, 0);
    current[0] = row;
    for (var column = 1; column <= hypothesis.length; column++) {
      final substitutionCost =
          reference[row - 1] == hypothesis[column - 1] ? 0 : 1;
      current[column] = [
        current[column - 1] + 1,
        previous[column] + 1,
        previous[column - 1] + substitutionCost,
      ].reduce((left, right) => left < right ? left : right);
    }
    previous = current;
  }
  return previous[hypothesis.length];
}

double _ratio(num numerator, num denominator) =>
    denominator == 0 ? 0 : numerator / denominator;
