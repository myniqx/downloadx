import 'dart:convert';
import 'dart:io';

import 'bridge_server.dart';

const _windowVariable = 'DLX_WINDOW';

/// How a download window finds the app that opened it.
typedef WindowTicket = ({int port, String token, String request});

/// Set when this process was started to be a download window.
WindowTicket? readWindowTicket() {
  final raw = Platform.environment[_windowVariable];
  if (raw == null) return null;
  final j = jsonDecode(raw) as Map<String, dynamic>;
  return (
    port: j['port'] as int,
    token: j['token'] as String,
    request: j['request'] as String,
  );
}

/// Opens a download window: a second process of this program. It only displays
/// and controls, so closing or losing it never affects a download, and windows
/// don't affect each other or the main window.
Future<void> launchWindow(BridgeServer server, WindowRequest request) =>
    Process.start(
      Platform.resolvedExecutable,
      const [],
      // The environment, unlike arguments, is hidden from other users.
      environment: {
        _windowVariable: jsonEncode({
          'port': server.port,
          'token': server.token,
          'request': server.register(request),
        }),
      },
      mode: ProcessStartMode.detached,
    );
