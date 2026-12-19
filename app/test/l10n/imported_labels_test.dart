import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Imported labels used by reader, storage and voice screens are localized',
    () async {
      final es = await AppStrings.load(const Locale('es'));
      final fa = await AppStrings.load(const Locale('fa'));
      final ar = await AppStrings.load(const Locale('ar'));
      expect(es.addedToLibrary, 'Se añadió a tu biblioteca');
      expect(es.pageMode, 'Modo de página');
      expect(fa.backupRetention, 'نگهداری نسخه‌های پشتیبان');
      expect(ar.currentParagraphHighlight, 'تظليل الفقرة الحالية');
      expect(ar.securityDescription, 'إدارة إعدادات الأمان والخصوصية');
      expect(es.library, 'Biblioteca');
    },
  );
}
