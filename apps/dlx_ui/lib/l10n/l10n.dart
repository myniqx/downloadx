import 'dart:ui' show PlatformDispatcher;

import 'turkish.dart';

/// The languages of the app: code, own name and texts by their English
/// original. To add one, write a file like `turkish.dart` and list it here;
/// the tests tell which texts are missing.
const languages = <String, ({String name, Map<String, String> texts})>{
  'en': (name: 'English', texts: {}),
  'tr': (name: 'Türkçe', texts: turkish),
};

String _language = 'en';
String get language => _language;

/// Switches to [code], or to the language of the system when it is empty.
/// Widgets show it the next time they are built.
void useLanguage(String code) {
  final wanted = code.isEmpty
      ? PlatformDispatcher.instance.locale.languageCode
      : code;
  _language = languages.containsKey(wanted) ? wanted : 'en';
}

/// [text] in the current language, with `{name}` replaced by [values].
String tr(String text, [Map<String, Object?> values = const {}]) {
  final translated = languages[_language]!.texts[text] ?? text;
  if (values.isEmpty) return translated;
  return translated.replaceAllMapped(
    RegExp(r'\{(\w+)\}'),
    (m) => values.containsKey(m[1]) ? '${values[m[1]]}' : m[0]!,
  );
}
