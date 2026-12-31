import 'dart:io';

import 'package:dlx_ui/l10n/l10n.dart';
import 'package:dlx_ui/models/file_kind.dart';
import 'package:dlx_ui/ui/widgets/fields.dart';
import 'package:flutter_test/flutter_test.dart';

/// Texts written in the code, including those that reach `tr` on a detour.
Set<String> textsInCode() {
  const literal = r"""(?:'(?:[^'\\\n]|\\.)*'|"(?:[^"\\\n]|\\.)*")""";
  final calls = [
    RegExp('\\btr\\(\\s*((?:$literal\\s*)+)'),
    RegExp('RequestError\\(\\s*((?:$literal\\s*)+)'),
    // Phases, filters and the menu of the tray.
    RegExp('^  \\w+\\(($literal)(?:, Icons[^;]*?)?\\)[,;]', multiLine: true),
    RegExp('^    entry\\(($literal), on', multiLine: true),
  ];
  return {
    for (final file in Directory('lib').listSync(recursive: true))
      if (file is File && file.path.endsWith('.dart'))
        for (final call in calls)
          for (final m in call.allMatches(file.readAsStringSync()))
            [
              for (final part in RegExp(literal).allMatches(m[1]!))
                part[0]!
                    .substring(1, part[0]!.length - 1)
                    .replaceAllMapped(RegExp(r'\\(.)'), (e) => e[1]!),
            ].join(),
    for (final field in allFields) ...[field.label, field.help],
    for (final kind in FileKind.values) kind.folder,
    // Only among the fields on a phone.
    'Where finished files go. Android allows folders inside Download '
        'and Documents',
    // From AppHost.kt.
    for (final m in RegExp(r'"([A-Z][^"$/]+ [^"$]+)"').allMatches(
      File('android/app/src/main/kotlin/dev/myniqx/dlx_ui/AppHost.kt')
          .readAsStringSync(),
    ))
      m[1]!,
  }..removeWhere((text) => text.isEmpty || text.contains(r'$'));
}

void main() {
  tearDown(() => useLanguage('en'));

  final code = textsInCode();
  Set<String> names(String text) => {
    for (final m in RegExp(r'\{\w+\}').allMatches(text)) m[0]!,
  };

  for (final MapEntry(key: code_, value: (:name, :texts))
      in languages.entries) {
    if (code_ == 'en') continue;
    test('$name has every text', () {
      expect(code.difference(texts.keys.toSet()), isEmpty, reason: 'missing');
      expect(texts.keys.toSet().difference(code), isEmpty, reason: 'unused');
      for (final e in texts.entries) {
        expect(names(e.value), names(e.key), reason: e.key);
      }
    });
  }

  test('fills in values and falls back to English', () {
    useLanguage('tr');
    expect(tr('Pause'), 'Duraklat');
    expect(tr('{n} selected', {'n': 3}), '3 seçili');
    expect(tr('From nowhere {x}', {'x': 'here'}), 'From nowhere here');
    useLanguage('xx');
    expect(language, 'en');
    expect(tr('Pause'), 'Pause');
  });
}
