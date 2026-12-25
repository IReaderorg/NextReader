import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/platform/domain/platform_settings.dart';

void main() {
  test(
    'saved hour-only choices retain their end hour after the minute upgrade',
    () {
      final old = PlatformAutomationSettings.fromJson({
        'quietHoursEnabled': true,
        'quietStartHour': 22,
        'quietEndHour': 7,
      });
      expect(old.isQuietAt(23, 59), isTrue);
      expect(old.isQuietAt(0), isTrue);
      expect(old.isQuietAt(6, 59), isTrue);
      expect(old.isQuietAt(7), isFalse);
      expect(const PlatformAutomationSettings().isQuietAt(23), isFalse);
    },
  );

  test('daytime settings round-trip minutes and exclude the end', () {
    const partial = PlatformAutomationSettings(
      quietHoursEnabled: true,
      quietStartHour: 9,
      quietStartMinute: 20,
      quietEndHour: 9,
      quietEndMinute: 40,
    );
    final saved = PlatformAutomationSettings.fromJson(partial.toJson());
    expect(saved.isQuietAt(9, 19), isFalse);
    expect(saved.isQuietAt(9, 20), isTrue);
    expect(saved.isQuietAt(9, 40), isFalse);
    expect(saved.copyWith(quietEndMinute: 20).isQuietAt(0), isTrue);
  });
}
