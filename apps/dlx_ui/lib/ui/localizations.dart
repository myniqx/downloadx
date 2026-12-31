import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';

final appLocales = [for (final code in languages.keys) Locale(code)];

const appLocalizations = <LocalizationsDelegate<Object?>>[
  _Delegate(),
  DefaultWidgetsLocalizations.delegate,
];

/// The few texts of Material's own widgets that show up in this app.
class _Texts extends DefaultMaterialLocalizations {
  const _Texts();

  @override
  String get copyButtonLabel => tr('Copy');
  @override
  String get cutButtonLabel => tr('Cut');
  @override
  String get pasteButtonLabel => tr('Paste');
  @override
  String get selectAllButtonLabel => tr('Select all');
  @override
  String get showMenuTooltip => tr('Show menu');
  @override
  String get modalBarrierDismissLabel => tr('Close');
  @override
  String get dialogLabel => tr('Dialog');
  @override
  String get alertDialogLabel => tr('Dialog');
  @override
  String get popupMenuLabel => tr('Menu');
  @override
  String tabLabel({required int tabIndex, required int tabCount}) =>
      tr('Tab {i} of {n}', {'i': tabIndex, 'n': tabCount});
}

class _Delegate extends LocalizationsDelegate<MaterialLocalizations> {
  const _Delegate();

  @override
  bool isSupported(Locale locale) => true;
  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      SynchronousFuture(const _Texts());
  @override
  bool shouldReload(_Delegate old) => false;
}
