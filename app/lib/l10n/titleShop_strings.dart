part of 'app_strings.dart';

extension TitleShopStrings on AppStrings {
  String get titleEquip =>
      _text('titleShop.equip', 'Equip');
  String get titleUnequip =>
      _text('titleShop.unequip', 'Unequip');
  String get titleEquipped =>
      _text('titleShop.equipped', 'Equipped');
  String get titleHint =>
      _text('titleShop.hint', 'Equip a title to display it on your profile.');
  String get titleReadOnly =>
      _text('titleShop.readOnly', 'Purchases are unavailable. You can still browse title prices.');
  String get titleCheckBalance =>
      _text('titleShop.checkBalance', 'Purchase not confirmed. Check your titles and balance before trying again.');
}
