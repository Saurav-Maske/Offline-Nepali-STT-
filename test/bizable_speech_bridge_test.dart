import 'package:bizable_speech_lab/bizable_speech_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Nepali numbers', () {
    final cases = <String, String>{
      // Devanagari digits, as IndicConformer writes them (no commas).
      '१५००': '1500',
      '२.५': '2.5',
      '१,५००': '1500',
      // Words 1-99, which are all distinct in Nepali.
      'एक': '1',
      'दुई': '2',
      'पन्ध्र': '15',
      'पच्चीस': '25',
      'उनन्चालीस': '39',
      'पचहत्तर': '75',
      'उनान्सय': '99',
      // Spelling variants the model may produce.
      'दुइ': '2',
      'पांच': '5',
      'बिस': '20',
      'दस': '10',
      // Scales, Indian style.
      'सय': '100',
      'तीन सय': '300',
      'पन्ध्र सय': '1500',
      'एक सय पाँच': '105',
      'दुई हजार पाँच सय': '2500',
      'एक लाख पचास हजार': '150000',
      'दुई करोड': '20000000',
      '१५ सय': '1500',
      // Fractions.
      'डेढ': '1.5',
      'अढाई': '2.5',
      'आधा': '0.5',
      'डेढ सय': '150',
      'डेढ हजार': '1500',
      'साढे दुई': '2.5',
      'साढे तीन सय': '350',
      'सवा एक': '1.25',
      'पौने दुई': '1.75',
    };
    cases.forEach((said, expected) {
      test('$said → $expected', () {
        expect(normalizeSpokenNumbers(said), expected);
      });
    });

    test('two numbers in a row stay apart', () {
      expect(normalizeSpokenNumbers('२ ३००'), '2 300');
      expect(normalizeSpokenNumbers('दुई हजार तीन हजार'), '2000 3000');
    });

    test('छ is six only before a unit, counter or scale', () {
      expect(normalizeSpokenNumbers('छ सय'), '600');
      expect(normalizeSpokenNumbers('छ केजी'), '6 केजी');
      expect(normalizeSpokenNumbers('छवटा'), '6 pcs');
      expect(normalizeSpokenNumbers('चामल छ'), 'चामल छ');
    });

    test('counters and postpositions split off numbers', () {
      expect(normalizeSpokenNumbers('दुईवटा'), '2 pcs');
      expect(normalizeSpokenNumbers('एउटा'), '1 pcs');
      expect(normalizeSpokenNumbers('३००मा'), '300 मा');
      expect(normalizeSpokenNumbers('तीन सयमा'), '300 मा');
    });
  });

  group('English numbers', () {
    final cases = <String, String>{
      'two': '2',
      'twenty five': '25',
      'twenty-five': '25',
      'three hundred': '300',
      'a hundred': '100',
      'one hundred and five': '105',
      'fifteen hundred': '1500',
      'two thousand five hundred': '2500',
      'one lakh': '100000',
      'two and a half': '2.5',
      'half': '0.5',
      'Rs. 1,500': 'rs 1500',
    };
    cases.forEach((said, expected) {
      test('$said → $expected', () {
        expect(normalizeSpokenNumbers(said), expected);
      });
    });
  });

  group('bizAble commands', () {
    final cases = <String, String>{
      'दुई केजी चामल तीन सय रुपैयाँमा बेचें':
          '2 kg chamal 300 rs ma sold',
      '२ केजी चामल ३०० रुपैयाँमा बेचें': '2 kg chamal 300 rs ma sold',
      'मैले पाँचवटा वाइवाइ बेचें': '5 pcs waiwai sold',
      'दश केजी चिनी बाह्र सयमा किनें': '10 kg chini 1200 ma bought',
      'यातायातमा पाँच सय खर्च गरें': 'transport 500 spent',
      'भाडा पन्ध्र हजार तिरें': 'bhada 15000 paid',
      'डेढ केजी दाल इसेवाबाट बेचें': '1.5 kg dal esewa sold',
      'रु. ५०० को दरले तीन झोला बेचें': 'rs 500 ko dar 3 jhola sold',
      'Sold two kilos of rice for three hundred rupees.':
          'sold 2 kilos of rice for 300 rupees',
      'दुई kg चामल 240 मा बेचें': '2 kg chamal 240 ma sold',
    };
    cases.forEach((said, expected) {
      test(said, () => expect(toBizAbleCommand(said), expected));
    });
  });

  group('Draft preview', () {
    test('Nepali sale', () {
      final draft = BizAbleDraftPreview.parse(
          toBizAbleCommand('दुई केजी चामल तीन सय रुपैयाँमा बेचें'));
      expect(draft.kind, 'sale');
      expect(draft.quantity, 2);
      expect(draft.unit, 'kg');
      expect(draft.money, 300);
      expect(draft.moneyIsEach, isFalse);
      expect(draft.item, 'rice');
      expect(draft.describe(), 'Sale: 2 kg rice, Rs 300 total, Cash');
    });

    test('price per unit and eSewa', () {
      final draft = BizAbleDraftPreview.parse(
          toBizAbleCommand('रु ५०० को दरले तीन झोला इसेवाबाट बेचें'));
      expect(draft.quantity, 3);
      expect(draft.money, 500);
      expect(draft.moneyIsEach, isTrue);
      expect(draft.paymentMethod, 'eSewa');
    });

    test('expense amount', () {
      final draft = BizAbleDraftPreview.parse(
          toBizAbleCommand('यातायातमा पाँच सय खर्च गरें'));
      expect(draft.kind, 'expense');
      expect(draft.money, 500);
      expect(draft.item, 'transport');
    });

    test('no verb is not a draft', () {
      expect(BizAbleDraftPreview.parse('chamal kati cha').kind, isNull);
    });
  });

  test('romanization', () {
    expect(romanizeDevanagari('वाइवाइ'), 'waiwai');
    expect(romanizeDevanagari('चामल'), 'chamal');
    expect(romanizeDevanagari('पिठो'), 'pitho');
    expect(romanizeDevanagari('दूध'), 'dudh');
    expect(romanizeDevanagari('चाउचाउ'), 'chauchau');
    expect(romanizeDevanagari('संसार'), 'sansar');
  });
}
