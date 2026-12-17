import 'package:flutter_test/flutter_test.dart';

import '../tool/evaluate_nepali_stt.dart' as evaluation;

void main() {
  test('Nepali text normalization removes punctuation and maps Nepali digits',
      () {
    expect(
      evaluation.normalizeNepaliText('आज, १२ राम्रो ।'),
      'आज 12 राम्रो',
    );
  });

  test('Edit distance counts word insertions, deletions, and substitutions',
      () {
    expect(
      evaluation.editDistance(
        ['आज', 'बिक्री', 'भयो'],
        ['आज', 'बिक्री'],
      ),
      1,
    );
    expect(
      evaluation.editDistance(
        ['आज', 'बिक्री'],
        ['आज', 'राम्रो', 'बिक्री'],
      ),
      1,
    );
    expect(
      evaluation.editDistance(
        ['आज', 'बिक्री'],
        ['आज', 'किनमेल'],
      ),
      1,
    );
  });
}
