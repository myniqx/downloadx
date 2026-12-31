import 'dart:io';

import 'package:nativeapi/nativeapi.dart';

import 'downloads_api.dart';

/// Argument that starts the app without showing its window.
const hiddenArgument = '--hidden';

const _appId = 'dev.myniqx.dlx_ui';

/// What a `dlx://` link asks for. Web pages can open these links too, so they
/// never do more than show something.
sealed class AppLink {
  const AppLink();

  /// `dlx://add?url=…` fills in the form for a new download; every other link
  /// brings up the app.
  static AppLink parse(String text) {
    final uri = Uri.tryParse(text);
    if (uri != null && uri.host == 'add') {
      final addresses = findAddresses(uri.queryParameters['url'] ?? '');
      if (addresses.isNotEmpty) return AddLink(addresses.first);
    }
    return const OpenLink();
  }
}

class OpenLink extends AppLink {
  const OpenLink();
}

class AddLink extends AppLink {
  const AddLink(this.url);
  final String url;
}

/// The link among the arguments of the program, if it was started by one.
String? linkIn(List<String> args) =>
    args.where((a) => a.toLowerCase().startsWith('dlx:')).firstOrNull;

/// Makes the system open `dlx://` links with this program.
Future<void> registerLinks() async {
  try {
    if (Platform.isWindows) {
      ProtocolHandler.instance.register('dlx');
    } else if (Platform.isLinux) {
      final data =
          Platform.environment['XDG_DATA_HOME'] ??
          '${Platform.environment['HOME']}/.local/share';
      final entry = File('$data/applications/$_appId.desktop');
      final text = desktopEntry(Platform.resolvedExecutable);
      if (await entry.exists() && await entry.readAsString() == text) return;
      await entry.parent.create(recursive: true);
      await entry.writeAsString(text);
      await Process.run('xdg-mime', [
        'default',
        '$_appId.desktop',
        'x-scheme-handler/dlx',
      ]);
    }
  } catch (_) {
    // The app works without it; only the browser's start button won't.
  }
}

String desktopEntry(String program) {
  final folder = File(program).parent.path;
  // Reserved characters of the Exec key, see the desktop entry specification.
  final quoted = program.replaceAllMapped(
    RegExp(r'["`$\\]'),
    (m) => m[0] == r'\' ? r'\\\\' : '\\\\${m[0]}',
  );
  return '''
[Desktop Entry]
Type=Application
Name=dlx
Comment=Download manager
Exec="${quoted.replaceAll('%', '%%')}" %u
Icon=$folder/data/flutter_assets/assets/tray.png
Categories=Network;FileTransfer;
MimeType=x-scheme-handler/dlx;
StartupWMClass=$_appId
''';
}

/// Whether the app starts, hidden, when the user logs in.
class StartAtLogin {
  final _entry = LaunchAtLogin.isSupported()
      ? LaunchAtLogin.createWithIdAndDisplayName('dlx', 'dlx')
      : null;

  bool get isSupported => _entry != null;
  bool get isOn => _entry?.isEnabled ?? false;

  void set(bool on) {
    final entry = _entry;
    if (entry == null) return;
    entry.setProgram(Platform.resolvedExecutable, [hiddenArgument]);
    if (!(on ? entry.enable() : entry.disable())) {
      throw const RequestError('The system did not accept this change');
    }
  }
}
