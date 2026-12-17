/// Strict decimal input from Latin, Arabic and Persian keyboards.
int? positiveInteger(String input, {bool allowZero = false}) {
  final text = input.trim();
  if (text.isEmpty || text.length > 15) return null;
  var value = 0;
  for (final code in text.codeUnits) {
    final digit = switch (code) {
      >= 48 && <= 57 => code - 48,
      >= 0x0660 && <= 0x0669 => code - 0x0660,
      >= 0x06F0 && <= 0x06F9 => code - 0x06F0,
      _ => -1,
    };
    if (digit < 0) return null;
    value = value * 10 + digit;
  }
  return value == 0 && !allowZero ? null : value;
}
