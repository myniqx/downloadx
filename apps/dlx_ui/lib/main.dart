import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'desktop.dart';
import 'dev/demo_io.dart';
import 'download_window.dart';
import 'services/android.dart';
import 'services/bridge_server.dart';
import 'services/download_service.dart';
import 'services/downloads_api.dart';
import 'services/mcp_service.dart';
import 'services/single_instance.dart';
import 'services/window_launcher.dart';
import 'ui/home_screen.dart';
import 'ui/theme.dart';

/// Made-up downloads instead of the network and disk, to work on the UI.
const _demo = bool.fromEnvironment('DLX_DEMO');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final ticket = isDesktop ? readWindowTicket() : null;
  if (ticket != null) return runDownloadWindow(ticket, () => exit(0));

  final support = await _supportDir();
  final instance = SingleInstance(support);
  if (isDesktop && await instance.showRunning()) exit(0);

  final service = await DownloadService.open(
    supportDir: support,
    downloadsDir: await _downloadsDir(),
    io: _demo ? DemoIo() : null,
  );
  if (!isDesktop) return _runMobile(service);

  final window = DesktopWindow(
    title: 'dlx',
    size: const Size(1160, 720),
    minimum: const Size(420, 480),
  );
  final dialogs = StreamController<AddRequest>.broadcast();
  late final BridgeServer bridge;
  Future<void> openWindow(WindowRequest request) async {
    try {
      await launchWindow(bridge, request);
    } on ProcessException {
      window.show();
      if (request.downloadId == null) {
        dialogs.add(request.prefill ?? const AddRequest(url: ''));
      }
    }
  }

  bridge = BridgeServer(
    service,
    onOpenWindow: openWindow,
    onShowApp: window.show,
  );
  await bridge.start();
  await instance.announce(bridge);
  final mcp = McpService(service);
  final tray = AppTray();

  Future<void> quit() async {
    window.hide();
    tray.remove();
    await instance.withdraw();
    await service.shutdown();
    exit(0);
  }

  window.interceptClose(
    () => service.settings.keepRunning ? window.hide() : quit(),
  );
  tray.create(
    onShow: window.show,
    onAdd: () => openWindow(const WindowRequest.add()),
    onPauseAll: service.pauseAll,
    onResumeAll: service.startAll,
    onQuit: quit,
  );
  runApp(
    DlxApp(
      service: service,
      bridge: bridge,
      mcp: mcp,
      onOpenWindow: (id) => openWindow(WindowRequest.show(id)),
      onQuit: quit,
      dialogRequests: dialogs.stream,
    ),
  );
}

void _runMobile(DownloadService service) {
  // Keeps a link that arrives before the first frame.
  final dialogs = StreamController<AddRequest>();
  final host = Platform.isAndroid
      ? AndroidHost(service, onShared: dialogs.add)
      : null;
  runApp(DlxApp(service: service, dialogRequests: dialogs.stream));
  host?.start();
}

class DlxApp extends StatelessWidget {
  const DlxApp({
    super.key,
    required this.service,
    this.bridge,
    this.mcp,
    this.onOpenWindow,
    this.onQuit,
    this.dialogRequests,
  });

  final DownloadService service;
  final BridgeServer? bridge;
  final McpService? mcp;
  final void Function(String id)? onOpenWindow;
  final VoidCallback? onQuit;
  final Stream<AddRequest>? dialogRequests;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: service,
    builder: (context, home) => MaterialApp(
      title: 'dlx',
      debugShowCheckedModeBanner: false,
      theme: lightTheme,
      darkTheme: darkTheme,
      themeMode: themeModeOf(service.settings),
      home: home,
    ),
    child: HomeScreen(
      service: service,
      bridge: bridge,
      mcp: mcp,
      onOpenWindow: onOpenWindow,
      onQuit: onQuit,
      dialogRequests: dialogRequests,
    ),
  );
}

Future<String> _supportDir() async {
  final dir = (await getApplicationSupportDirectory()).path;
  await Directory(dir).create(recursive: true);
  if (Platform.isLinux) {
    // Holds access tokens and the headers of downloads.
    await Process.run('chmod', ['700', dir]);
  }
  return dir;
}

Future<String> _downloadsDir() async {
  if (Platform.isAndroid) return '${await androidDownloadsFolder()}/dlx';
  final sep = Platform.pathSeparator;
  for (final find in [
    getDownloadsDirectory,
    getApplicationDocumentsDirectory,
  ]) {
    try {
      final dir = await find();
      if (dir != null) return '${dir.path}${sep}dlx';
    } catch (_) {
      // Not available here, for example on Linux without xdg-user-dirs.
    }
  }
  final home =
      Platform.environment['HOME'] ??
      Platform.environment['USERPROFILE'] ??
      Directory.systemTemp.path;
  return '$home${sep}Downloads${sep}dlx';
}
