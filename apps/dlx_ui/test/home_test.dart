import 'dart:async';
import 'dart:io';

import 'package:dlx_ui/l10n/l10n.dart';
import 'package:dlx_ui/models/download_info.dart';
import 'package:dlx_ui/models/settings.dart';
import 'package:dlx_ui/services/download_service.dart';
import 'package:dlx_ui/services/downloads_api.dart';
import 'package:dlx_ui/ui/home_screen.dart';
import 'package:dlx_ui/ui/theme.dart';
import 'package:dlx_ui/ui/widgets/download_row.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

void main() {
  late DownloadService service;
  late StreamController<AddRequest> requests;
  tearDown(() => useLanguage('en'));

  /// The app with paused downloads c, b and a, in this order.
  Future<List<String>> open(
    WidgetTester tester, {
    Map<String, Object?> settings = const {},
  }) async {
    tester.view.physicalSize = const Size(1200, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HttpOverrides.global = null;
    requests = StreamController();
    addTearDown(requests.close);
    final ids = await tester.runAsync(() async {
      service = (await openService()).service;
      await service.updateSettings({'welcomed': true, ...settings});
      return [
        for (final name in ['a', 'b', 'c'])
          (await service.add(
            AddRequest(url: 'http://127.0.0.1:1/$name.zip', autoStart: false),
          )).id,
      ];
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: lightTheme,
        home: HomeScreen(service: service, dialogRequests: requests.stream),
      ),
    );
    await tester.pump();
    return ids!;
  }

  /// Lets real files change until [test] holds.
  Future<void> untilReal(WidgetTester tester, bool Function() test) async {
    for (var i = 0; i < 200 && !test(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(test(), isTrue);
  }

  Set<String> selected(WidgetTester tester) => {
    for (final row in tester.widgetList<DownloadRow>(find.byType(DownloadRow)))
      if (row.selected) row.item.info.filename,
  };
  Finder row(String name) => find.descendant(
    of: find.byType(DownloadRow),
    matching: find.text('$name.zip'),
  );

  testWidgets('selects with the keyboard', (tester) async {
    await open(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(selected(tester), {'c.zip'});
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
    await tester.pump();
    expect(selected(tester), {'c.zip', 'b.zip'});
    expect(find.text('2 selected'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(selected(tester), isEmpty);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pump();
    expect(find.text('3 selected'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await untilReal(tester, () => service.items.isEmpty);
    await tester.pump();
    expect(find.text('No downloads yet'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('keys in the search field stay there', (tester) async {
    await open(tester);
    await tester.tap(row('c'));
    await tester.pump();
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(service.items, hasLength(3));
    expect(service.items.every((i) => i.info.phase == Phase.idle), isTrue);
  });

  testWidgets('a right click acts on the whole selection', (tester) async {
    await open(tester);
    await tester.tap(row('a'));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.tap(row('b'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pump();
    expect(selected(tester), {'a.zip', 'b.zip'});
    await tester.tap(row('b'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from list'));
    await tester.pump();
    await untilReal(tester, () => service.items.length == 1);
    expect(service.items.single.info.filename, 'c.zip');
    await tester.pumpAndSettle();
  });

  testWidgets('dropped links open the form', (tester) async {
    await open(tester);
    requests.add(const AddRequest(url: 'https://a.com/1\nhttps://a.com/2'));
    await tester.pumpAndSettle();
    expect(find.text('Download 2'), findsOneWidget);
  });

  testWidgets('introduces itself once, in every language', (tester) async {
    await open(tester, settings: {'welcomed': false});
    await tester.pumpAndSettle();
    expect(find.text('Welcome to dlx'), findsOneWidget);
    await tester.runAsync(() => service.updateSettings({'language': 'tr'}));
    await tester.pumpAndSettle();
    expect(find.text("dlx'e hoş geldiniz"), findsOneWidget);
    await tester.tap(find.text('Bitti'));
    await tester.pump();
    await untilReal(tester, () => service.settings.welcomed);
    await tester.pumpAndSettle();
    expect(find.text('Yeni indirme'), findsOneWidget);
  });

  testWidgets('settings fit a phone in every language', (tester) async {
    await open(
      tester,
      settings: {'scheduleOn': true, 'slowOn': true, 'sortByType': true},
    );
    for (final code in languages.keys) {
      await tester.runAsync(() => service.updateSettings({'language': code}));
      tester.view.physicalSize = const Size(1200, 700);
      await tester.pumpAndSettle();
      await tester.tap(find.text(tr('Settings')).first);
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(360, 6000);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: code);
      expect(find.text(tr('Reset to defaults')), findsOneWidget);
    }
  });

  test('sorts the list', () async {
    service = (await openService()).service;
    for (final (name) in ['b', 'c', 'a']) {
      await service.add(
        AddRequest(url: 'http://127.0.0.1:1/$name', autoStart: false),
      );
    }
    String order(ListSort sort, {bool reversed = false}) => [
      for (final item in sortDownloads(service.items, sort, reversed: reversed))
        item.info.filename,
    ].join();
    expect(order(ListSort.added), 'acb');
    expect(order(ListSort.name), 'abc');
    expect(order(ListSort.name, reversed: true), 'cba');
    expect(order(ListSort.state), 'acb');
    final waiting = [for (final item in service.items.reversed) item.id];
    expect(
      sortDownloads(
        service.items,
        ListSort.queue,
        waiting: waiting,
      ).map((i) => i.info.filename).join(),
      'bca',
    );
  });
}
