class IsbnUtils {
  const IsbnUtils._();

  /// Strips hyphens and whitespace and uppercases 'x' check digit.
  static String normalize(String raw) {
    return raw.replaceAll(RegExp(r'[\s\-]'), '').toUpperCase();
  }

  static bool isValidIsbn10(String raw) {
    final clean = normalize(raw);
    if (!RegExp(r'^\d{9}[\dX]$').hasMatch(clean)) return false;

    var sum = 0;
    for (var i = 0; i < 9; i++) {
      sum += (clean.codeUnitAt(i) - 48) * (10 - i);
    }
    final check = clean[9] == 'X' ? 10 : (clean.codeUnitAt(9) - 48);
    sum += check;
    return sum % 11 == 0;
  }

  static bool isValidIsbn13(String raw) {
    final clean = normalize(raw);
    if (!RegExp(r'^(978|979)\d{10}$').hasMatch(clean)) return false;

    var sum = 0;
    for (var i = 0; i < 12; i++) {
      final digit = clean.codeUnitAt(i) - 48;
      sum += (i.isEven ? 1 : 3) * digit;
    }
    final expectedCheck = (10 - (sum % 10)) % 10;
    final actualCheck = clean.codeUnitAt(12) - 48;
    return expectedCheck == actualCheck;
  }

  static bool isValidIsbn(String raw) =>
      isValidIsbn13(raw) || isValidIsbn10(raw);

  static String? toIsbn13(String raw) {
    final clean = normalize(raw);
    if (isValidIsbn13(clean)) return clean;
    if (!isValidIsbn10(clean)) return null;

    final stem = '978${clean.substring(0, 9)}';
    var sum = 0;
    for (var i = 0; i < 12; i++) {
      final digit = stem.codeUnitAt(i) - 48;
      sum += (i.isEven ? 1 : 3) * digit;
    }
    final check = (10 - (sum % 10)) % 10;
    return '$stem$check';
  }
}
