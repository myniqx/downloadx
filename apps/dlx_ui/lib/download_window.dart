import 'package:material_ui/material_ui.dart';

import 'desktop.dart';
import 'services/bridge_client.dart';
import 'services/download_service.dart';
import 'services/window_launcher.dart';
import 'ui/theme.dart';
import 'ui/widgets/add_form.dart';
import 'ui/widgets/basics.dart';
import 'ui/widgets/download_view.dart';

/// Entry point of a process that only shows one download window. The download
/// runs in the main process; this one can be closed at any time.
Future<void> runDownloadWindow(
  WindowTicket ticket,
  void Function() close,
) async {
  final window = DesktopWindow(
    title: 'New download',
    size: const Size(480, 560),
    minimum: const Size(380, 420),
  );
  try {
    final client = await BridgeClient.connect(
      port: ticket.port,
      token: ticket.token,
      request: ticket.request,
    );
    runApp(
      DownloadWindowApp(
        client: client,
        onClose: close,
        onTitle: (title) => window.title = title,
      ),
    );
  } catch (err) {
    runApp(
      MaterialApp(
        theme: lightTheme,
        darkTheme: darkTheme,
        home: Scaffold(
          body: EmptyState(
            icon: Icons.link_off,
            title: "This window couldn't reach dlx",
            hint: describeError(err),
          ),
        ),
      ),
    );
  }
}

/// Starts as a form and turns into the progress of the download, or shows an
/// existing download from the start.
class DownloadWindowApp extends StatefulWidget {
  const DownloadWindowApp({
    super.key,
    required this.client,
    required this.onClose,
    this.onTitle,
  });

  final BridgeClient client;
  final VoidCallback onClose;
  final ValueChanged<String>? onTitle;

  @override
  State<DownloadWindowApp> createState() => _DownloadWindowAppState();
}

class _DownloadWindowAppState extends State<DownloadWindowApp> {
  BridgeClient get _client => widget.client;
  String? _title;
  bool _existed = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _client,
    builder: (context, _) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: lightTheme,
      darkTheme: darkTheme,
      themeMode: themeModeOf(_client.settings),
      home: Builder(
        builder: (context) => Scaffold(
          backgroundColor: context.colors.panel,
          body: _body(context),
        ),
      ),
    ),
  );

  Widget _body(BuildContext context) {
    final item = _client.item;
    if (!_client.connected) {
      return _ended(
        context,
        Icons.link_off,
        'dlx was closed',
        'Start it again to continue your downloads.',
      );
    }
    if (_client.removed) {
      return _ended(
        context,
        Icons.playlist_remove,
        'This download was removed',
      );
    }
    if (item == null) {
      return AddDownloadForm(
        api: _client,
        settings: _client.settings,
        prefill: _client.request.prefill,
        onCancel: widget.onClose,
        // The connection follows the new download, which switches the view.
        onAdded: (_, {required existed}) => setState(() => _existed = existed),
      );
    }
    return Column(
      children: [
        if (_existed)
          Container(
            width: double.infinity,
            color: context.colors.raised,
            padding: const EdgeInsets.symmetric(
              horizontal: Gap.l,
              vertical: Gap.s,
            ),
            child: const Text(
              'This address was already in your list.',
              style: TextSizes.small,
            ),
          ),
        Expanded(
          child: ListenableBuilder(
            listenable: item,
            builder: (_, child) {
              _setTitle(item.info.filename);
              return child!;
            },
            child: DownloadView(
              item: item,
              api: _client,
              onRemoved: widget.onClose,
              onOpenStream: _client.follow,
            ),
          ),
        ),
      ],
    );
  }

  void _setTitle(String title) {
    if (title == _title) return;
    _title = title;
    widget.onTitle?.call(title);
  }

  Widget _ended(
    BuildContext context,
    IconData icon,
    String title, [
    String? hint,
  ]) => Column(
    children: [
      Expanded(
        child: EmptyState(icon: icon, title: title, hint: hint),
      ),
      Padding(
        padding: const EdgeInsets.all(Gap.l),
        child: FilledButton(
          onPressed: widget.onClose,
          child: const Text('Close'),
        ),
      ),
    ],
  );
}
