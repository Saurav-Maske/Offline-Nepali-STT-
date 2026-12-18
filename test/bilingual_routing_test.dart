import 'package:bizable_speech_lab/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Forced languages route to their own engine', () {
    expect(bilingualRoute(LabLanguage.nepali), SttEngine.indicConformer);
    expect(bilingualRoute(LabLanguage.english), SttEngine.whisper);
  });

  test('Auto mode sends only English to Whisper', () {
    expect(
      bilingualRoute(LabLanguage.auto, detectedLanguage: 'en'),
      SttEngine.whisper,
    );
    expect(
      bilingualRoute(LabLanguage.auto, detectedLanguage: ' EN '),
      SttEngine.whisper,
    );
    // Whisper Tiny often labels Nepali speech as Hindi or Marathi.
    for (final code in ['ne', 'hi', 'mr', 'sa', '', 'ja']) {
      expect(
        bilingualRoute(LabLanguage.auto, detectedLanguage: code),
        SttEngine.indicConformer,
        reason: code,
      );
    }
    expect(bilingualRoute(LabLanguage.auto), SttEngine.indicConformer);
  });

  test('Bilingual engine offers only Nepali and English choices', () {
    expect(SttEngine.bilingual.languages, [
      LabLanguage.auto,
      LabLanguage.nepali,
      LabLanguage.english,
    ]);
    expect(SttEngine.indicConformer.languages, [LabLanguage.nepali]);
    expect(SttEngine.whisper.languages, LabLanguage.values);
    expect(LabLanguage.nepali.labelFor(SttEngine.bilingual),
        'Nepali (IndicConformer)');
    expect(LabLanguage.nepali.labelFor(SttEngine.whisper),
        LabLanguage.nepali.label);
  });

  test('Routed result keeps engine and adds language-ID time', () {
    const result = SpeechResult(
      'दुई सय',
      Duration(milliseconds: 300),
      2,
      LabLanguage.nepali,
      detectedLanguage: 'ne',
      engineUsed: SttEngine.indicConformer,
      nepaliText: 'दुई सय',
    );
    final routed = result.routed(
      extraElapsed: const Duration(milliseconds: 100),
      requested: LabLanguage.auto,
      languageIdCode: 'hi',
    );

    expect(routed.elapsed, const Duration(milliseconds: 400));
    expect(routed.language, LabLanguage.auto);
    expect(routed.engineUsed, SttEngine.indicConformer);
    expect(routed.languageIdCode, 'hi');
    expect(routed.nepaliText, 'दुई सय');
    expect(routed.englishText, isNull);
    expect(routed.realTimeFactor, closeTo(0.2, 0.0001));
  });
}
