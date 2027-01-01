import 'format.dart';

/// Search aliases are never written to the party card or used as login IDs.
class PartySearch {
  PartySearch(String query)
    : text = normalizedName(query),
      number = _compact(query);
  final String text;
  final String number;

  static final _alef = RegExp('[أإآٱ]');
  static final _spacing = RegExp(r'[\s().-]');
  static String normalizedName(String input) =>
      input.trim().toLowerCase().replaceAll(_alef, 'ا');
  static String _compact(String input) {
    final phone = digits(input).replaceAll(_spacing, '');
    return phone.startsWith('00') ? '+${phone.substring(2)}' : phone;
  }

  static String _national(String value) {
    for (final prefix in ['+970', '+972', '970', '972']) {
      if (value.startsWith(prefix)) {
        final rest = value.substring(prefix.length);
        return rest.startsWith('0') ? rest : '0$rest';
      }
    }
    return value.startsWith('5') ? '0$value' : value;
  }

  bool matchesPhone(String input) {
    if (number.isEmpty) return false;
    final stored = _compact(input);
    if (stored.contains(number)) return true;
    if (number.startsWith('05') && number.length >= 3) {
      return _national(stored).startsWith(number);
    }
    if ((number.startsWith('+970') || number.startsWith('+972')) &&
        !stored.startsWith('+') &&
        !stored.startsWith('97') &&
        _national(number).length >= 3) {
      return _national(stored).startsWith(_national(number));
    }
    return false;
  }

  bool matches(Map party) =>
      text.isEmpty ||
      normalizedName('${party['name'] ?? ''}').contains(text) ||
      normalizedName('${party['nickname'] ?? ''}').contains(text) ||
      matchesPhone('${party['phone'] ?? ''}') ||
      matchesPhone('${party['alternatePhone'] ?? ''}');
}
