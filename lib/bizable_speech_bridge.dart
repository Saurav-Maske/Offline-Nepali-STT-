/// Turns a speech transcript into a sentence that bizAble's assistant can read.
///
/// bizAble's `AssistantBrain` understands English and Romanized Nepali in
/// Latin script with ASCII digits ("sold 2 kg chamal for 300"). The speech
/// engines produce something else:
///
/// * IndicConformer writes Devanagari only. Its vocabulary has the digits
///   ०–९ but no Latin letters, commas or full stops, so amounts arrive as
///   "१५००" or as words ("पन्ध्र सय", "डेढ हजार").
/// * Whisper (English) often writes small numbers as words ("two kilos").
///
/// [toBizAbleCommand] converts both into bizAble's form:
/// "दुई केजी चामल तीन सय रुपैयाँमा बेचें" → "2 kg chamal 300 rs ma sold".
///
/// This file has no Flutter or plugin imports so it can be copied into
/// bizAble unchanged.
library;

/// The transcript rewritten for bizAble's assistant: numbers as ASCII digits,
/// Devanagari shop words as the English or Romanized Nepali words bizAble
/// already matches, and any other Devanagari word romanized.
String toBizAbleCommand(String transcript) {
  final tokens = _splitSuffixes(_tokenize(transcript));
  final merged = _mergeNumbers(tokens);
  final out = <String>[];
  for (var i = 0; i < merged.length; i++) {
    final token = merged[i];
    if (token is num) {
      out.add(_formatNumber(token));
      continue;
    }
    final word = token as String;
    if (word == _postpositionMa || word == _postpositionKo) {
      // "३०० मा" / "३०० को" mark money in bizAble ("300 ma"); elsewhere the
      // postposition is noise ("transport ma").
      final previous = out.isEmpty ? '' : out.last;
      if (_isAsciiNumber(previous) || previous == 'rs') {
        out.add(word == _postpositionMa ? 'ma' : 'ko');
      }
      continue;
    }
    if (!_hasDevanagari(word)) {
      out.add(word);
      continue;
    }
    final mapped = _keyword(word) ?? _loanword(word);
    if (mapped == null) {
      out.add(romanizeDevanagari(word));
    } else if (mapped.isNotEmpty) {
      out.add(mapped);
    }
  }
  return out.where((w) => w.isNotEmpty).join(' ');
}

/// Only the numbers rewritten: Devanagari digits and Nepali or English number
/// words become ASCII digits; every other word is kept as it was said.
/// "पन्ध्र सय रुपैयाँ" → "1500 रुपैयाँ", "two and a half kilos" → "2.5 kilos",
/// "10 hajar" → "10000".
String normalizeSpokenNumbers(String transcript) {
  final tokens = _splitSuffixes(_tokenize(transcript, keepCase: true));
  final merged = _mergeNumbers(
    tokens.map((t) => t.toLowerCase()).toList(),
    display: tokens,
  );
  final out = <String>[];
  for (final token in merged) {
    if (token is num) {
      out.add(_formatNumber(token));
    } else if (token == _postpositionMa) {
      out.add('मा');
    } else if (token == _postpositionKo) {
      out.add('को');
    } else {
      out.add(token as String);
    }
  }
  return out.join(' ');
}

/// The transcript in Latin script, word for word: numbers as ASCII digits,
/// English words the speaker used put back in English, and Nepali words
/// romanized. "मैले दस हजारको राइस सोल्ड गरें" → "maile 10000 ko rice sold
/// garen". Unlike [toBizAbleCommand] nothing is dropped or reworded.
String toRomanTranscript(String transcript) {
  final merged = _mergeNumbers(_splitSuffixes(_tokenize(transcript)));
  return merged
      .map((token) {
        if (token is num) return _formatNumber(token);
        if (token == _postpositionMa) return 'ma';
        if (token == _postpositionKo) return 'ko';
        final word = token as String;
        if (!_hasDevanagari(word)) return word;
        return _loanword(word) ?? romanizeDevanagari(word);
      })
      .where((w) => w.isNotEmpty)
      .join(' ');
}

/// Whether [text] has any Devanagari letter or digit.
bool containsDevanagari(String text) => _hasDevanagari(text);

/// What bizAble would draft from a command, by the same rules as its
/// assistant, without the shop's inventory: a quick check in the lab that a
/// transcript carries a kind, an amount and a price.
class BizAbleDraftPreview {
  const BizAbleDraftPreview({
    required this.kind,
    this.quantity,
    this.unit,
    this.money,
    this.moneyIsEach = false,
    this.item = '',
    this.paymentMethod = 'Cash',
  });

  /// sale, purchase or expense; null when no verb says which.
  final String? kind;
  final num? quantity;
  final String? unit;
  final num? money;
  final bool moneyIsEach;
  final String item;
  final String paymentMethod;

  factory BizAbleDraftPreview.parse(String command) {
    final text = command.toLowerCase();
    bool has(List<String> words) => words.any(
        (w) => RegExp('(^|[^a-z])${RegExp.escape(w)}(\$|[^a-z])').hasMatch(text));
    final kind = has(_sellWords)
        ? 'sale'
        : has(_buyWords)
            ? 'purchase'
            : has(_payWords)
                ? 'expense'
                : null;

    num? quantity;
    String? unit;
    num? money;
    var each = false;
    for (final m in RegExp(r'(?<![\w.])(\d+(?:\.\d+)?)\s*([a-z]+\.?)?')
        .allMatches(text)) {
      final value = num.parse(m.group(1)!);
      final before = text.substring(0, m.start);
      final after = text.substring(m.start + m.group(1)!.length);
      if (_isMoney(before, after)) {
        if (money == null) {
          money = value;
          each = RegExp(r'^\s*(rs|rupees?|rupaiy?a+)?\s*(each|per|ko dar)')
                  .hasMatch(after) ||
              RegExp(r'(at|@|rate)\s*(rs\.?)?\s*$').hasMatch(before);
        }
      } else if (quantity == null) {
        quantity = value;
        unit = _unitWords[m.group(2) ?? ''];
      }
    }
    // An expense with one bare number: that number is what was paid.
    if (kind == 'expense' && money == null && unit == null) {
      money = quantity;
      quantity = null;
    }

    final skip = {
      ..._sellWords, ..._buyWords, ..._payWords, ..._unitWords.keys,
      'a', 'the', 'of', 'to', 'for', 'at', 'on', 'by', 'with', 'and', 'in',
      'each', 'per', 'rs', 'rupees', 'rupaiya', 'cash', 'esewa', 'today',
      'yesterday', 'ko', 'dar', 'le', 'ma', 'i',
    };
    final item = text
        .split(RegExp(r'[^a-z\-]+'))
        .where((w) => w.isNotEmpty && !skip.contains(w))
        .map((w) => _goods[w] ?? w)
        .join(' ');
    return BizAbleDraftPreview(
      kind: kind,
      quantity: quantity,
      unit: unit,
      money: money,
      moneyIsEach: each,
      item: item,
      paymentMethod: has(['esewa', 'e-sewa']) ? 'eSewa' : 'Cash',
    );
  }

  /// "Sale: 2 kg rice, Rs 300 total, Cash".
  String describe() {
    if (kind == null) {
      return 'No sale, purchase or expense word found; bizAble would answer '
          'it as a question.';
    }
    final parts = <String>[
      if (quantity != null)
        '${_formatNumber(quantity!)}${unit == null ? '' : ' $unit'}'
            '${item.isEmpty ? '' : ' $item'}'
      else if (item.isNotEmpty)
        item,
      if (money != null)
        'Rs ${_formatNumber(money!)}${moneyIsEach ? ' each' : ' total'}'
      else
        'no price said',
      paymentMethod,
    ];
    final label = '${kind![0].toUpperCase()}${kind!.substring(1)}';
    return '$label: ${parts.join(', ')}';
  }

  static bool _isMoney(String before, String after) =>
      RegExp(r'(for|at|@|rs\.?|npr|price|rate|of rs|on)\s*$').hasMatch(before) ||
      RegExp(r'^\s*(rs|rupees?|rupaiy?a+|each|per|ko dar|ma\b|ko\b)')
          .hasMatch(after);

  static const _sellWords = [
    'sold', 'sell', 'sale of', 'beche', 'bechyo', 'bechye', 'bikri',
  ];
  static const _buyWords = [
    'bought', 'buy', 'purchased', 'purchase', 'kineko', 'kine', 'kinyo',
    'restocked', 'got',
  ];
  static const _payWords = [
    'spent', 'paid', 'pay', 'kharcha', 'tireko', 'tiryo',
  ];
  /// The unit words bizAble's assistant reads, and the unit each one means.
  static const _unitWords = {
    'kg': 'kg', 'kgs': 'kg', 'kilo': 'kg', 'kilos': 'kg', 'kilogram': 'kg',
    'kilograms': 'kg', 'kg.': 'kg', 'g': 'g', 'gm': 'g', 'gms': 'g',
    'gram': 'g', 'grams': 'g', 'l': 'l', 'ltr': 'l', 'ltrs': 'l',
    'litre': 'l', 'litres': 'l', 'liter': 'l', 'liters': 'l', 'ml': 'ml',
    'm': 'm', 'metre': 'm', 'metres': 'm', 'meter': 'm', 'meters': 'm',
    'pcs': 'pcs', 'pc': 'pcs', 'piece': 'pcs', 'pieces': 'pcs', 'ota': 'pcs',
    'wota': 'pcs', 'wata': 'pcs', 'packet': 'packet', 'packets': 'packet',
    'pkt': 'packet', 'dozen': 'dozen', 'dozens': 'dozen', 'hour': 'hour',
    'hours': 'hour', 'hr': 'hour', 'hrs': 'hour', 'ghanta': 'hour',
  };

  static const _goods = {
    'chamal': 'rice', 'tel': 'oil', 'chini': 'sugar', 'nun': 'salt',
    'pitho': 'flour', 'aata': 'flour', 'dal': 'lentil', 'chiya': 'tea',
    'dudh': 'milk', 'anda': 'egg', 'jhola': 'bag', 'sabun': 'soap',
  };
}

// ---- Tokens ----

/// Postpositions split off numbers; turned into "ma"/"ko" only after a number.
const _postpositionMa = '\u0000ma';
const _postpositionKo = '\u0000ko';

const _devanagariDigits = '०१२३४५६७८९';

bool _hasDevanagari(String s) => RegExp(r'[ऀ-ॿ]').hasMatch(s);
bool _isAsciiNumber(String s) => RegExp(r'^\d+(\.\d+)?$').hasMatch(s);

String _formatNumber(num value) {
  if (value == value.roundToDouble()) return value.round().toString();
  return value
      .toStringAsFixed(3)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

/// Words, numbers and Devanagari digits as ASCII digits. Lower case unless
/// [keepCase], for text shown back to the user.
List<String> _tokenize(String text, {bool keepCase = false}) {
  final buffer = StringBuffer();
  for (final rune in text.runes) {
    final ch = String.fromCharCode(rune);
    final digit = _devanagariDigits.indexOf(ch);
    buffer.write(digit >= 0 ? '$digit' : ch);
  }
  final raw = buffer.toString();
  final s = (keepCase ? raw : raw.toLowerCase())
      // "1,500", "1,24,600"
      .replaceAll(RegExp(r'(?<=\d),(?=\d)'), '')
      // "twenty-five"
      .replaceAll(RegExp(r'(?<=[a-zA-Z])-(?=[a-zA-Z])'), ' ')
      .replaceAll(RegExp(r'[।॥,;:?!"“”‘’()\[\]]'), ' ')
      .replaceAll(RegExp(r"'"), '')
      // A full stop that is not a decimal point ("रु.", "Rs.", end of sentence).
      .replaceAll(RegExp(r'(?<!\d)\.|\.(?!\d)'), ' ')
      .replaceAll('₹', ' rs ')
      // "३००मा" → "300 मा", "2kg" → "2 kg", "रु३००" → "रु 300".
      .replaceAll(RegExp(r'(?<=\d)(?=[^\d\s.])'), ' ')
      .replaceAll(RegExp(r'(?<=[^\d\s.])(?=\d)'), ' ');
  return s.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
}

/// Splits postpositions and counters off words bizAble needs to see on their
/// own: "रुपैयाँमा" → रुपैयाँ + मा, "दुईवटा" → दुई + वटा, "यातायातमा" →
/// यातायात + मा. Unknown words keep their suffixes.
List<String> _splitSuffixes(List<String> tokens) {
  const postpositions = ['लाई', 'बाट', 'मा', 'को', 'का', 'की', 'ले'];
  const counters = ['वटा', 'ओटा', 'गोटा', 'टा'];
  final out = <String>[];
  for (final token in tokens) {
    final postposition = _postpositionToken(token);
    if (postposition != null) {
      if (postposition.isNotEmpty) out.add(postposition);
      continue;
    }
    if (!_hasDevanagari(token) || _isKnown(token)) {
      out.add(token);
      continue;
    }
    var stem = token;
    String? suffix;
    for (final p in postpositions) {
      if (stem.length > p.length && stem.endsWith(p)) {
        final candidate = stem.substring(0, stem.length - p.length);
        if (_isKnown(candidate) || _endsWithCounter(candidate, counters)) {
          stem = candidate;
          suffix = p;
          break;
        }
      }
    }
    String? counter;
    for (final c in counters) {
      if (stem.length > c.length && stem.endsWith(c)) {
        final candidate = stem.substring(0, stem.length - c.length);
        if (_nepaliValue(candidate) != null) {
          stem = candidate;
          counter = c;
          break;
        }
      }
    }
    if (stem == 'एउटा') {
      // "एउटा" is "one (thing)".
      out..add('1')..add('pcs');
    } else {
      out.add(stem);
      if (counter != null) out.add('pcs');
    }
    if (suffix != null) out.add(_postpositionToken(suffix) ?? '');
  }
  return out.where((t) => t.isNotEmpty).toList();
}

bool _endsWithCounter(String s, List<String> counters) => counters.any((c) =>
    s.length > c.length &&
    s.endsWith(c) &&
    _nepaliValue(s.substring(0, s.length - c.length)) != null);

String? _postpositionToken(String s) => switch (s) {
      'मा' => _postpositionMa,
      'को' => _postpositionKo,
      'ले' || 'लाई' || 'बाट' || 'का' || 'की' => '',
      _ => null,
    };

bool _isKnown(String token) =>
    _loanword(token) != null ||
    _isAsciiNumber(token) ||
    _nepaliValue(token) != null ||
    _scaleValue(token) != null ||
    _fractionPrefix(token) != null ||
    _keyword(token) != null;

// ---- Numbers ----

/// Merges runs of number words and digits into numbers, Indian style:
/// "दुई हजार पाँच सय" → 2500, "डेढ लाख" → 150000, "one hundred and five"
/// → 105. Two numbers said one after another stay apart ("2 300").
/// Words that are not numbers come from [display] when given (the same
/// tokens before lower-casing).
List<Object> _mergeNumbers(List<String> tokens, {List<String>? display}) {
  final out = <Object>[];
  var i = 0;
  while (i < tokens.length) {
    final parsed = _parseNumber(tokens, i);
    if (parsed == null) {
      out.add((display ?? tokens)[i]);
      i++;
    } else {
      out.add(parsed.$1);
      i = parsed.$2;
    }
  }
  return out;
}

(num, int)? _parseNumber(List<String> t, int start) {
  num total = 0;
  num? current;
  num smallestBigScale = double.infinity;
  var lastWasCoefficient = false;
  var lastWasEnglishTens = false;
  var any = false;
  // Where the last coefficient started, so a scale that cannot follow it
  // ("दुई हजार तीन हजार") hands that coefficient to the next number.
  var coefficientStart = start;
  num? currentBeforeCoefficient;
  var j = start;
  while (j < t.length) {
    final token = t[j];
    final next = j + 1 < t.length ? t[j + 1] : null;

    final fraction = _fractionPrefix(token);
    if (fraction != null && !lastWasCoefficient && next != null) {
      final base = _coefficient(next);
      if (base != null) {
        coefficientStart = j;
        currentBeforeCoefficient = current;
        current = (current ?? 0) + base + fraction;
        lastWasCoefficient = true;
        lastWasEnglishTens = false;
        any = true;
        j += 2;
        continue;
      }
    }

    // "a hundred", "a thousand", "a dozen"
    if (token == 'a' &&
        !any &&
        next != null &&
        (_scaleValue(next) != null || next == 'dozen')) {
      current = 1;
      lastWasCoefficient = true;
      any = true;
      j++;
      continue;
    }

    final coefficient = _coefficient(token);
    if (coefficient != null) {
      // "छ" is also "is": only a number before a unit, counter or scale.
      if ((_ambiguousNepali.contains(_fold(token)) ||
              _ambiguousRoman.contains(token)) &&
          (next == null || !_quantifies(next))) {
        break;
      }
      if (lastWasCoefficient) {
        // "twenty five"
        final english = _englishValue(token);
        if (lastWasEnglishTens && english != null && english < 10) {
          current = current! + english;
          lastWasEnglishTens = false;
          j++;
          continue;
        }
        break;
      }
      coefficientStart = j;
      currentBeforeCoefficient = current;
      current = (current ?? 0) + coefficient;
      lastWasCoefficient = true;
      final english = _englishValue(token);
      lastWasEnglishTens = english != null && english >= 20 && english % 10 == 0;
      any = true;
      j++;
      // "two and a half"
      if (j + 2 < t.length &&
          t[j] == 'and' &&
          t[j + 1] == 'a' &&
          t[j + 2] == 'half') {
        current = current + 0.5;
        j += 3;
      }
      continue;
    }

    final scale = _scaleValue(token);
    if (scale != null) {
      final repeated = scale == 100
          ? current != null && current >= 100
          : scale >= smallestBigScale;
      if (repeated) {
        if (lastWasCoefficient && coefficientStart > start) {
          return (total + (currentBeforeCoefficient ?? 0), coefficientStart);
        }
        break;
      }
      if (scale == 100) {
        current = (current ?? 1) * 100;
      } else {
        total += (current ?? 1) * scale;
        current = null;
        smallestBigScale = scale;
      }
      lastWasCoefficient = false;
      lastWasEnglishTens = false;
      any = true;
      j++;
      continue;
    }

    // "one hundred and five"
    if (token == 'and' &&
        any &&
        !lastWasCoefficient &&
        next != null &&
        _englishValue(next) != null) {
      j++;
      continue;
    }
    break;
  }
  if (!any) return null;
  return (total + (current ?? 0), j);
}

num? _coefficient(String token) {
  if (_isAsciiNumber(token)) return num.parse(token);
  return _nepaliValue(token) ?? _englishValue(token) ?? _romanNumbers[token];
}

/// A unit, counter, scale or money word: what makes "छ" the number six.
bool _quantifies(String token) {
  if (_scaleValue(token) != null) return true;
  final mapped =
      _hasDevanagari(token) ? _keyword(token) ?? _loanword(token) : token;
  return mapped != null &&
      (BizAbleDraftPreview._unitWords.containsKey(mapped) ||
          const {'rs', 'rupee', 'rupees', 'rupaiya', 'rupiya', 'rupaiyan'}
              .contains(mapped));
}

/// Nepali spelling varies (ी/ि, ँ/ं, श/स, व/ब…), and so does the model's
/// output, so number words are compared in a folded form.
String _fold(String s) => s
    .replaceAll('ी', 'ि')
    .replaceAll('ू', 'ु')
    .replaceAll('ई', 'इ')
    .replaceAll('ऊ', 'उ')
    .replaceAll('ँ', '')
    .replaceAll('ं', '')
    .replaceAll('ः', '')
    .replaceAll('़', '')
    .replaceAll('श', 'स')
    .replaceAll('ष', 'स')
    .replaceAll('व', 'ब')
    .replaceAll('ण', 'न')
    .replaceAll('ट्ठ', 'ठ्ठ')
    .replaceAll('ड्ड', 'ड');

const _ambiguousNepali = {'छ'};

/// Romanized Nepali number words that are also ordinary words ("tin" can,
/// "char", "cha" is): numbers only before a unit, scale or money word.
const _ambiguousRoman = {'tin', 'sat', 'char', 'cha', 'chha', 'ath'};

num? _nepaliValue(String token) => _nepaliNumbers[_fold(token)];

/// English number words, also when written in Devanagari ("टेन" → 10).
num? _englishValue(String token) =>
    _englishNumbers[token] ?? _englishNumbers[_loanword(token) ?? ''];

num? _scaleValue(String token) =>
    _englishScales[token] ??
    _romanScales[token] ??
    _nepaliScales[_fold(token)] ??
    _englishScales[_loanword(token) ?? ''];

num? _fractionPrefix(String token) => switch (_fold(token)) {
      'साढे' || 'साढ' || 'साडे' => 0.5,
      'सबा' => 0.25,
      'पौने' => -0.25,
      'sadhe' || 'sade' || 'saadhe' || 'sardhe' => 0.5,
      'sawa' || 'sava' => 0.25,
      'paune' => -0.25,
      _ => null,
    };

/// Nepali scales in Latin script, as Whisper or a typist writes them
/// ("10 hajar"). Not "say": that is English.
const Map<String, num> _romanScales = {
  'saya': 100, 'sae': 100, 'sai': 100, 'sau': 100,
  'hajar': 1000, 'hajaar': 1000, 'hazar': 1000, 'hazaar': 1000,
  'hajjar': 1000,
  'karod': 10000000, 'karor': 10000000,
};

/// Common Nepali number words in Latin script.
const Map<String, num> _romanNumbers = {
  'ek': 1, 'dui': 2, 'tin': 3, 'teen': 3, 'char': 4, 'chaar': 4,
  'panch': 5, 'paanch': 5, 'cha': 6, 'chha': 6, 'saat': 7, 'sat': 7,
  'aath': 8, 'ath': 8, 'nau': 9, 'das': 10, 'dus': 10, 'dash': 10,
  'egara': 11, 'eghara': 11, 'barha': 12, 'bahra': 12, 'terha': 13,
  'chaudha': 14, 'pandhra': 15, 'sorha': 16, 'satra': 17, 'athara': 18,
  'unnais': 19, 'bis': 20, 'pachchis': 25, 'pachis': 25, 'tis': 30,
  // Not "sathi"/"saathi" (60): that is also "friend".
  'chalis': 40, 'pachas': 50, 'sattari': 70,
  'asi': 80, 'nabbe': 90,
  'aadha': 0.5, 'adha': 0.5, 'dedh': 1.5, 'derh': 1.5, 'adhai': 2.5,
  'arhai': 2.5,
};

final Map<String, num> _nepaliScales = {
  for (final e in const {
    'सय': 100, 'सए': 100, 'सै': 100,
    'हजार': 1000, 'हज्जार': 1000,
    'लाख': 100000,
    'करोड': 10000000, 'करोर': 10000000,
  }.entries)
    _fold(e.key): e.value,
};

const Map<String, num> _englishScales = {
  'hundred': 100, 'hundreds': 100,
  'thousand': 1000, 'thousands': 1000,
  'lakh': 100000, 'lakhs': 100000, 'lac': 100000, 'lacs': 100000,
  'million': 1000000, 'millions': 1000000,
  'crore': 10000000, 'crores': 10000000,
};

const Map<String, num> _englishNumbers = {
  'zero': 0, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6,
  'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'eleven': 11, 'twelve': 12,
  'thirteen': 13, 'fourteen': 14, 'fifteen': 15, 'sixteen': 16,
  'seventeen': 17, 'eighteen': 18, 'nineteen': 19, 'twenty': 20,
  'thirty': 30, 'forty': 40, 'fourty': 40, 'fifty': 50, 'sixty': 60,
  'seventy': 70, 'eighty': 80, 'ninety': 90, 'half': 0.5,
};

/// Nepali has its own word for every number from 1 to 99. Common spelling
/// variants are listed; the rest are caught by [_fold].
final Map<String, num> _nepaliNumbers = {
  for (final e in const <String, num>{
    'शून्य': 0, 'सुन्ना': 0,
    'एक': 1, 'दुई': 2, 'दुइ': 2, 'तीन': 3, 'चार': 4, 'पाँच': 5, 'छ': 6,
    'सात': 7, 'आठ': 8, 'नौ': 9, 'दश': 10, 'दस': 10,
    'एघार': 11, 'बाह्र': 12, 'बार': 12, 'तेह्र': 13, 'तेर': 13, 'चौध': 14,
    'पन्ध्र': 15, 'पन्द्र': 15, 'सोह्र': 16, 'सोर': 16, 'सत्र': 17,
    'अठार': 18, 'अठाह्र': 18, 'उन्नाइस': 19, 'बीस': 20,
    'एक्काइस': 21, 'बाइस': 22, 'तेइस': 23, 'चौबीस': 24, 'पच्चीस': 25,
    'छब्बीस': 26, 'सत्ताइस': 27, 'अठ्ठाइस': 28, 'अठाइस': 28,
    'उनन्तीस': 29, 'तीस': 30,
    'एकतीस': 31, 'एकत्तीस': 31, 'बत्तीस': 32, 'तेत्तीस': 33, 'चौँतीस': 34,
    'पैँतीस': 35, 'छत्तीस': 36, 'सैँतीस': 37, 'अठतीस': 38, 'अड्तीस': 38,
    'उनन्चालीस': 39, 'चालीस': 40,
    'एकचालीस': 41, 'बयालीस': 42, 'त्रिचालीस': 43, 'त्रियालीस': 43,
    'चवालीस': 44, 'पैँतालीस': 45, 'छयालीस': 46, 'सतचालीस': 47,
    'अठचालीस': 48, 'उनन्पचास': 49, 'पचास': 50,
    'एकाउन्न': 51, 'बाउन्न': 52, 'त्रिपन्न': 53, 'चउन्न': 54, 'चवन्न': 54,
    'पचपन्न': 55, 'छपन्न': 56, 'सन्ताउन्न': 57, 'अन्ठाउन्न': 58,
    'उनन्साठी': 59, 'उनसाठी': 59, 'साठी': 60, 'साठ': 60,
    'एकसट्ठी': 61, 'बयसट्ठी': 62, 'त्रिसट्ठी': 63, 'चौसट्ठी': 64,
    'पैँसट्ठी': 65, 'छयसट्ठी': 66, 'सतसट्ठी': 67, 'अठसट्ठी': 68,
    'उनन्सत्तरी': 69, 'सत्तरी': 70,
    'एकहत्तर': 71, 'बहत्तर': 72, 'त्रिहत्तर': 73, 'चौहत्तर': 74,
    'पचहत्तर': 75, 'छयहत्तर': 76, 'सतहत्तर': 77, 'अठहत्तर': 78,
    'उनासी': 79, 'असी': 80,
    'एकासी': 81, 'बयासी': 82, 'त्रियासी': 83, 'चौरासी': 84, 'पचासी': 85,
    'छयासी': 86, 'सतासी': 87, 'अठासी': 88, 'उनान्नब्बे': 89, 'नब्बे': 90,
    'एकानब्बे': 91, 'बयानब्बे': 92, 'त्रियानब्बे': 93, 'चौरानब्बे': 94,
    'पन्चानब्बे': 95, 'छयानब्बे': 96, 'सन्तानब्बे': 97, 'अन्ठानब्बे': 98,
    'उनान्सय': 99,
    // Fractions said as one word.
    'आधा': 0.5, 'डेढ': 1.5, 'अढाई': 2.5,
  }.entries)
    _fold(e.key): e.value,
};

// ---- Words ----

/// Devanagari shop words → what bizAble's assistant matches. An empty string
/// drops the word.
String? _keyword(String token) => _keywords[_fold(token)];

final Map<String, String> _keywords = {
  for (final e in const {
    // Selling
    'बेचें': 'sold', 'बेचेँ': 'sold', 'बेचे': 'sold', 'बेच्यो': 'sold',
    'बेचेको': 'sold', 'बेच्यौं': 'sold', 'बेचियो': 'sold', 'बेचेका': 'sold',
    'बिक्री': 'sold', 'बिक्यो': 'sold', 'बेच': 'sold',
    // Buying stock
    'किनें': 'bought', 'किनेँ': 'bought', 'किने': 'bought',
    'किन्यो': 'bought', 'किनेको': 'bought', 'किनियो': 'bought',
    'किनेका': 'bought', 'किन्यौं': 'bought', 'ल्याएँ': 'bought',
    'ल्याएको': 'bought', 'खरिद': 'bought',
    // Paying
    'खर्च': 'spent', 'खर्चा': 'spent', 'तिरें': 'paid', 'तिरेँ': 'paid',
    'तिरे': 'paid', 'तिर्यो': 'paid', 'तिरेको': 'paid', 'भुक्तानी': 'paid',
    // Units and counters
    'केजी': 'kg', 'किलो': 'kg', 'किलोग्राम': 'kg',
    'ग्राम': 'g', 'लिटर': 'l', 'मिलिलिटर': 'ml',
    'एमएल': 'ml', 'मिटर': 'm', 'वटा': 'pcs', 'ओटा': 'pcs', 'गोटा': 'pcs',
    'थान': 'pcs', 'पिस': 'pcs', 'प्याकेट': 'packet', 'पोका': 'packet',
    'दर्जन': 'dozen', 'घण्टा': 'hour', 'घन्टा': 'hour',
    // Money and payment
    'रुपैयाँ': 'rs', 'रुपैया': 'rs', 'रुपियाँ': 'rs', 'रुपिया': 'rs',
    'रु': 'rs', 'रू': 'rs', 'इसेवा': 'esewa', 'ईसेवा': 'esewa',
    'नगद': 'cash', 'क्यास': 'cash', 'प्रति': 'per', 'दर': 'dar',
    'दरले': 'dar',
    // Time
    'आज': 'today', 'हिजो': 'yesterday',
    // Goods with a Romanized form bizAble already maps
    'आटा': 'aata', 'अण्डा': 'anda', 'अन्डा': 'anda', 'फुल': 'anda',
    // Expense words bizAble sorts into categories
    'यातायात': 'transport', 'ढुवानी': 'delivery', 'भाडा': 'bhada',
    'बिजुली': 'bijuli', 'पानी': 'water', 'इन्टरनेट': 'internet',
    'फोन': 'phone', 'बिल': 'bill', 'तलब': 'talab', 'ज्याला': 'wage',
    'पेट्रोल': 'petrol', 'ट्याक्सी': 'taxi', 'बस': 'bus',
    // Filler that only adds noise
    'मैले': '', 'म': '', 'हामीले': '', 'गरें': '', 'गरेँ': '', 'गरे': '',
    'गर्यो': '', 'गरेको': '', 'गरियो': '', 'भयो': '', 'छ': '', 'हो': '',
    'थियो': '', 'र': 'and', 'अनि': 'and',
  }.entries)
    _fold(e.key): e.value,
};

/// English words as IndicConformer spells them in Devanagari when a Nepali
/// speaker mixes in English ("राइस" → "rice"). Folded like [_fold].
String? _loanword(String token) => _loanwords[_fold(token)];

final Map<String, String> _loanwords = {
  for (final e in const {
    // Numbers. Not "टु"/"फोर": they are as often "to"/"for".
    'वान': 'one', 'थ्री': 'three', 'फाइभ': 'five', 'सिक्स': 'six',
    'सेभेन': 'seven', 'सेभेन्': 'seven', 'एट': 'eight', 'नाइन': 'nine',
    'टेन': 'ten', 'इलेभेन': 'eleven', 'ट्वेल्भ': 'twelve',
    'फिफ्टिन': 'fifteen', 'ट्वेन्टी': 'twenty', 'थर्टी': 'thirty',
    'फोर्टी': 'forty', 'फिफ्टी': 'fifty', 'सिक्स्टी': 'sixty',
    'सेभेन्टी': 'seventy', 'एटी': 'eighty', 'नाइन्टी': 'ninety',
    'हन्ड्रेड': 'hundred', 'हण्ड्रेड': 'hundred', 'हन्डर्ड': 'hundred',
    'थाउजेन्ड': 'thousand', 'थाउजेण्ड': 'thousand', 'थाउजन्ड': 'thousand',
    'थाउजेंड': 'thousand', 'मिलियन': 'million',
    // Shop words
    'सोल्ड': 'sold', 'सेल': 'sale', 'सेल्स': 'sales', 'बाइ': 'buy',
    'बोट': 'bought', 'पर्चेज': 'purchase',
    'पेड': 'paid', 'पे': 'pay', 'पेमेन्ट': 'payment', 'पेमेण्ट': 'payment',
    'क्यास': 'cash', 'क्रेडिट': 'credit', 'टोटल': 'total',
    'प्राइस': 'price', 'रेट': 'rate', 'डिस्काउन्ट': 'discount',
    'प्रोफिट': 'profit', 'लस': 'loss', 'स्टक': 'stock',
    'कस्टमर': 'customer', 'सप': 'shop', 'प्रोडक्ट': 'product',
    'आइटम': 'item', 'अर्डर': 'order', 'डेलिभरी': 'delivery',
    'बिल': 'bill', 'मनी': 'money', 'रुपिज': 'rupees', 'रुपीज': 'rupees',
    'बिजनेस': 'business', 'एक्सपेन्स': 'expense', 'फर': 'for',
    'इच': 'each', 'टुडे': 'today', 'यस्टर्डे': 'yesterday',
    // Units
    'केजी': 'kg', 'किलोग्राम': 'kilogram', 'ग्राम': 'gram',
    'लिटर': 'liter', 'पिस': 'piece', 'पिसेस': 'pieces',
    'प्याकेट': 'packet', 'डजन': 'dozen', 'बक्स': 'box',
    // Goods
    'राइस': 'rice', 'सुगर': 'sugar', 'अयल': 'oil', 'अइल': 'oil',
    'सल्ट': 'salt', 'मिल्क': 'milk', 'एग': 'egg', 'एग्स': 'eggs',
    'टी': 'tea', 'कफी': 'coffee', 'ब्रेड': 'bread', 'बिस्कुट': 'biscuit',
    'नुडल्स': 'noodles', 'सोप': 'soap', 'स्याम्पु': 'shampoo',
    'मोबाइल': 'mobile', 'रिचार्ज': 'recharge', 'फोन': 'phone',
    'सर्ट': 'shirt', 'प्यान्ट': 'pant',
  }.entries)
    _fold(e.key): e.value,
};

/// A plain Latin spelling of a Devanagari word: "वाइवाइ" → "waiwai",
/// "चामल" → "chamal". Good enough for bizAble's product matching, which
/// accepts a small typo.
String romanizeDevanagari(String word) {
  const consonants = {
    'क': 'k', 'ख': 'kh', 'ग': 'g', 'घ': 'gh', 'ङ': 'ng', 'च': 'ch',
    'छ': 'chh', 'ज': 'j', 'झ': 'jh', 'ञ': 'n', 'ट': 't', 'ठ': 'th',
    'ड': 'd', 'ढ': 'dh', 'ण': 'n', 'त': 't', 'थ': 'th', 'द': 'd',
    'ध': 'dh', 'न': 'n', 'प': 'p', 'फ': 'ph', 'ब': 'b', 'भ': 'bh',
    'म': 'm', 'य': 'y', 'र': 'r', 'ल': 'l', 'व': 'w', 'श': 'sh',
    'ष': 'sh', 'स': 's', 'ह': 'h', 'ळ': 'l',
  };
  const vowels = {
    'अ': 'a', 'आ': 'a', 'इ': 'i', 'ई': 'i', 'उ': 'u', 'ऊ': 'u', 'ए': 'e',
    'ऐ': 'ai', 'ओ': 'o', 'औ': 'au', 'ऋ': 'ri', 'ऑ': 'o',
  };
  const matras = {
    'ा': 'a', 'ि': 'i', 'ी': 'i', 'ु': 'u', 'ू': 'u', 'े': 'e', 'ै': 'ai',
    'ो': 'o', 'ौ': 'au', 'ृ': 'ri', 'ॉ': 'o',
  };
  const signs = {'ं': 'n', 'ँ': 'n', 'ः': 'h'};
  final chars = word.split('');
  final out = StringBuffer();
  for (var i = 0; i < chars.length; i++) {
    final c = chars[i];
    final consonant = consonants[c];
    if (consonant != null) {
      out.write(consonant);
      final next = i + 1 < chars.length ? chars[i + 1] : null;
      final isLast = next == null;
      // Inherent "a", dropped before a vowel sign, a virama and at the end.
      if (!isLast && next != '्' && next != '़' && !matras.containsKey(next)) {
        out.write('a');
      }
      continue;
    }
    if (c == '्' || c == '़') continue;
    out.write(
        vowels[c] ?? matras[c] ?? signs[c] ?? (_hasDevanagari(c) ? '' : c));
  }
  return out.toString();
}
