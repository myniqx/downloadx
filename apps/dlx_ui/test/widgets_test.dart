import 'package:dlx_ui/models/download_info.dart';
import 'package:dlx_ui/models/download_item.dart';
import 'package:dlx_ui/models/settings.dart';
import 'package:dlx_ui/services/downloads_api.dart';
import 'package:dlx_ui/ui/theme.dart';
import 'package:dlx_ui/ui/widgets/add_form.dart';
import 'package:dlx_ui/ui/widgets/download_row.dart';
import 'package:dlx_ui/ui/widgets/download_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Records what the widgets ask for.
class FakeApi implements DownloadsApi {
  final calls = <String>[];
  AddRequest? added;
  Map<String, Object?>? configured;

  @override
  Future<({String id, bool existed})> add(AddRequest request) async {
    added = request;
    return (id: 'new', existed: false);
  }

  @override
  Future<ProbeSummary> probe(String url, Map<String, String> headers) async =>
      ProbeSummary(
        continues: continues,
        filename: 'server.iso',
        totalBytes: 2048,
        acceptsRanges: false,
        contentType: null,
        isHls: false,
        finalUrl: '',
      );

  @override
  Future<void> configure(String id, Map<String, Object?> settings) async =>
      configured = settings;
  @override
  Future<void> start(String id, {bool now = false}) async =>
      calls.add('start $id${now ? ' now' : ''}');
  @override
  Future<void> changeAddress(
    String id,
    String url, {
    Map<String, String>? headers,
  }) async => calls.add('address $id $url');
  @override
  Future<int?> freeSpace(String folder) async => free;
  int? free;
  String? continues;
  @override
  Future<void> pause(String id) async => calls.add('pause $id');
  @override
  Future<void> restart(String id) async => calls.add('restart $id');
  @override
  Future<void> remove(String id, {bool deleteFile = false}) async =>
      calls.add('remove $id${deleteFile ? ' with file' : ''}');
  @override
  Future<List<LogLine>> logs(String id) async => const [];
  @override
  Future<String> report(String id) async => 'report';
  @override
  Future<void> openFile(String id) async =>
      throw const RequestError('No program for this file');
  @override
  Future<void> showInFolder(String id) async => calls.add('folder $id');
}

DownloadInfo info(
  Phase phase, {
  String filename = 'a.iso',
  String? error,
  Map<String, String> streams = const {},
  bool isHls = false,
  int? segmentsTotal,
}) => DownloadInfo(
  id: filename,
  url: 'https://example.com/$filename',
  filename: filename,
  phase: phase,
  totalBytes: 2048,
  downloadedBytes: phase == Phase.completed ? 2048 : 512,
  speed: 0,
  etaMs: null,
  elapsedMs: 0,
  addedAt: 0,
  completedAt: null,
  error: error,
  description: null,
  metadata: const {},
  isHls: isHls,
  segmentsDone: null,
  segmentsTotal: segmentsTotal,
  streams: streams,
  acceptsRanges: true,
  contentType: null,
  chunks: const [],
  chunkSpeeds: const {},
  config: const {
    'targetPath': '/downloads',
    'speedLimit': 0,
    'targetChunkCount': 4,
    'minChunkSize': 1048576,
    'chunkMode': 'auto',
    'maxRetries': 5,
    'retryDelay': 1000,
    'retryBackoff': 2,
    'journal': false,
    'headers': <String, String>{},
  },
  overrides: const {'maxRetries'},
);

void main() {
  late FakeApi api;
  setUp(() => api = FakeApi());

  test('a stream shows segments only while they are known', () {
    String text(Phase phase, int? segments) =>
        amountText(info(phase, isHls: true, segmentsTotal: segments));
    expect(text(Phase.downloading, 8), '0 of 8 segments · 512 B');
    expect(text(Phase.paused, null), '512 B');
    expect(text(Phase.completed, null), '2.0 KB');
  });

  Future<void> show(WidgetTester tester, Widget child, {Size? size}) async {
    tester.view.physicalSize = size ?? const Size(480, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: darkTheme,
        home: Scaffold(body: child),
      ),
    );
  }

  group('download view', () {
    testWidgets('follows the download', (tester) async {
      final item = DownloadItem(info(Phase.downloading));
      await show(tester, DownloadView(item: item, api: api));
      expect(find.text('25.0%'), findsOneWidget);
      await tester.tap(find.text('Pause'));
      expect(api.calls, ['pause a.iso']);

      item.update(info(Phase.failed, error: 'HTTP 403'));
      await tester.pump();
      expect(find.text('HTTP 403'), findsOneWidget);
      await tester.tap(find.text('Try again'));
      expect(api.calls.last, 'start a.iso');

      item.update(info(Phase.completed));
      await tester.pump();
      expect(find.text('100%'), findsOneWidget);
      await tester.tap(find.text('Show in folder'));
      expect(api.calls.last, 'folder a.iso');
    });

    testWidgets('shows what went wrong', (tester) async {
      final item = DownloadItem(info(Phase.completed));
      await show(tester, DownloadView(item: item, api: api));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('No program for this file'), findsOneWidget);
    });

    testWidgets('asks before data is lost', (tester) async {
      final item = DownloadItem(info(Phase.paused));
      await show(tester, DownloadView(item: item, api: api));
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from list'));
      await tester.pumpAndSettle();
      expect(api.calls, isEmpty);
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(api.calls, ['remove a.iso']);
    });

    testWidgets('changes and resets single settings', (tester) async {
      final item = DownloadItem(info(Phase.downloading));
      await show(
        tester,
        DownloadView(item: item, api: api),
        size: const Size(480, 1400),
      );
      await tester.tap(find.text('Options'));
      await tester.pumpAndSettle();
      await tester.enterText(find.text('No limit'), '2 MB');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(api.configured, {'speedLimit': 2 << 20});

      // Only the setting this download changed can be undone.
      final undo = find.byIcon(Icons.undo);
      expect(undo, findsOneWidget);
      await tester.tap(undo);
      await tester.pump();
      expect(api.configured, {'maxRetries': null});
    });

    testWidgets('lets people choose a quality', (tester) async {
      final item = DownloadItem(
        info(Phase.completed, streams: {'s1': 'V 1080p.ts', 's2': 'V 720p.ts'}),
      );
      String? opened;
      await show(
        tester,
        DownloadView(item: item, api: api, onOpenStream: (id) => opened = id),
      );
      expect(find.text('Open'), findsNothing);
      await tester.tap(find.text('Download').last);
      await tester.pump();
      expect(api.calls, ['start s2']);
      expect(opened, 's2');
    });
  });

  group('add form', () {
    const settings = Settings(targetPath: '/downloads', mcpToken: '');

    Future<void> showForm(
      WidgetTester tester, {
      AddRequest? prefill,
      void Function(String id)? onAdded,
    }) => show(
      tester,
      AddDownloadForm(
        api: api,
        settings: settings,
        prefill: prefill,
        onCancel: () {},
        onAddedMany: (_) {},
        onAdded: (id, {required existed}) => onAdded?.call(id),
      ),
    );

    testWidgets('sends only what was changed', (tester) async {
      String? id;
      await showForm(tester, onAdded: (v) => id = v);
      await tester.enterText(
        find.byType(EditableText).first,
        'https://example.com/x',
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('2.0 KB'), findsOneWidget);
      expect(find.text('server.iso'), findsOneWidget);
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      expect(api.added!.url, 'https://example.com/x');
      expect(api.added!.settings, isEmpty);
      expect(api.added!.autoStart, isTrue);
      expect(id, 'new');
    });

    testWidgets('keeps what the browser sent along', (tester) async {
      await showForm(
        tester,
        prefill: const AddRequest(
          url: 'https://example.com/x',
          settings: {
            'filename': 'named.zip',
            'headers': {'Cookie': 'a=b'},
            'metadata': {'source': 'browser'},
          },
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('Add paused'));
      await tester.pumpAndSettle();
      expect(api.added!.autoStart, isFalse);
      expect(api.added!.settings['filename'], 'named.zip');
      expect(api.added!.settings['headers'], {'Cookie': 'a=b'});
      expect(api.added!.settings['metadata'], {'source': 'browser'});
    });
  });

  group('add form, more', () {
    Future<void> showForm(
      WidgetTester tester, {
      ValueChanged<int>? onAddedMany,
      ValueChanged<String>? onAdded,
      Settings settings = const Settings(
        targetPath: '/downloads',
        mcpToken: '',
      ),
    }) => show(
      tester,
      AddDownloadForm(
        api: api,
        settings: settings,
        onCancel: () {},
        onAddedMany: onAddedMany ?? (_) {},
        onAdded: (id, {required existed}) => onAdded?.call(id),
      ),
    );
    Future<void> enter(WidgetTester tester, String text) async {
      await tester.enterText(find.byType(EditableText).first, text);
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('adds a pasted list', (tester) async {
      int? added;
      await showForm(tester, onAddedMany: (n) => added = n);
      await enter(tester, 'https://a.com/1\nhttps://a.com/2\nhttps://a.com/1');
      expect(find.text('File name'), findsNothing);
      await tester.tap(find.text('Download 2'));
      await tester.pumpAndSettle();
      expect(added, 2);
      expect(api.added!.url, 'https://a.com/2');
    });

    testWidgets('warns when the disk is too small', (tester) async {
      api.free = 1024;
      await showForm(tester);
      await enter(tester, 'https://a.com/1');
      expect(
        find.text('Not enough space: 2.0 KB needed, 1.0 KB free.'),
        findsOneWidget,
      );
    });

    testWidgets('continues an unfinished download', (tester) async {
      api.continues = 'old';
      String? opened;
      await showForm(tester, onAdded: (id) => opened = id);
      await enter(tester, 'https://a.com/1');
      await tester.tap(find.text('Continue it with this address'));
      await tester.pumpAndSettle();
      expect(api.calls, ['address old https://a.com/1']);
      expect(opened, 'old');
      expect(api.added, isNull);
    });

    testWidgets('shows the folder for the kind of file', (tester) async {
      await showForm(
        tester,
        settings: const Settings(
          targetPath: '/downloads',
          mcpToken: '',
          sortByType: true,
        ),
      );
      await enter(tester, 'https://a.com/1');
      expect(find.text('/downloads/Disc images'), findsOneWidget);
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      expect(api.added!.settings, isEmpty);
    });
  });

  testWidgets('an expired link can be replaced', (tester) async {
    final item = DownloadItem(info(Phase.failed, error: 'HTTP 403'));
    await show(tester, DownloadView(item: item, api: api));
    expect(find.textContaining('probably expired'), findsOneWidget);
    await tester.tap(find.text('Change address…'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'https://b.com/new');
    await tester.tap(find.text('Continue download'));
    await tester.pumpAndSettle();
    expect(api.calls, ['address a.iso https://b.com/new']);
  });

  testWidgets('a row fits a narrow window', (tester) async {
    await show(
      tester,
      DownloadRow(
        item: DownloadItem(
          info(Phase.failed, filename: '${'long' * 40}.iso', error: 'no ' * 50),
        ),
        api: api,
        selected: false,
        onTap: () {},
      ),
      size: const Size(360, 200),
    );
    expect(tester.takeException(), isNull);
  });
}
