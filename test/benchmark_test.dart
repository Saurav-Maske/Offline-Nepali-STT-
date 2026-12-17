import 'dart:io';
import 'dart:typed_data';

import 'package:bizable_speech_lab/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Benchmark calculates real-time factor', () {
    final benchmark = Benchmark(
      kind: 'stt',
      elapsed: const Duration(milliseconds: 250),
      duration: 2,
    );

    expect(benchmark.realTimeFactor, closeTo(0.125, 0.0001));
  });

  test('SpeechResult returns a zero RTF for empty audio', () {
    const result = SpeechResult('', Duration.zero, 0, LabLanguage.english);

    expect(result.realTimeFactor, 0);
  });

  test('Language labels remain explicit about Romanized Nepali', () {
    expect(
      LabLanguage.romanizedNepali.label,
      'Romanized Nepali (experimental)',
    );
    expect(LabLanguage.nepali.label, 'Nepali (forced, experimental)');
  });

  test('Whisper auto mode does not force a language token', () {
    expect(LabLanguage.auto.whisperCode, isEmpty);
    expect(LabLanguage.auto.label, 'Auto-detect (recommended)');
  });

  testWidgets('TTS model assets are not bundled', (tester) async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);

    expect(
      manifest.listAssets().where(
            (asset) => asset.startsWith('assets/models/nepali_tts/'),
          ),
      isEmpty,
    );
  });

  test('Speech result reports Nepali as the detected language', () {
    const result = SpeechResult(
      'नमस्ते',
      Duration.zero,
      1,
      LabLanguage.auto,
      detectedLanguage: 'ne',
    );

    expect(result.detectedLanguageLabel, 'Nepali');
  });

  test('WAV metadata validates mono 16 kHz PCM duration', () async {
    final file = File('${Directory.systemTemp.path}/bizable_test.wav');
    final bytes = Uint8List(44 + 3200);
    final view = ByteData.sublistView(bytes);
    for (var i = 0; i < 4; i++) {
      view.setUint8(i, 'RIFF'.codeUnitAt(i));
    }
    view.setUint32(4, bytes.length - 8, Endian.little);
    for (var i = 0; i < 4; i++) {
      view.setUint8(8 + i, 'WAVE'.codeUnitAt(i));
    }
    for (var i = 0; i < 4; i++) {
      view.setUint8(12 + i, 'fmt '.codeUnitAt(i));
    }
    view.setUint32(16, 16, Endian.little);
    view.setUint16(20, 1, Endian.little);
    view.setUint16(22, 1, Endian.little);
    view.setUint32(24, 16000, Endian.little);
    view.setUint32(28, 32000, Endian.little);
    view.setUint16(32, 2, Endian.little);
    view.setUint16(34, 16, Endian.little);
    for (var i = 0; i < 4; i++) {
      view.setUint8(36 + i, 'data'.codeUnitAt(i));
    }
    view.setUint32(40, 3200, Endian.little);
    await file.writeAsBytes(bytes);

    final metadata = await readWavMetadata(file.path);
    expect(metadata.channels, 1);
    expect(metadata.sampleRate, 16000);
    expect(metadata.bitsPerSample, 16);
    expect(metadata.duration, closeTo(0.1, 0.001));

    await file.delete();
  });
}
