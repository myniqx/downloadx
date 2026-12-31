import 'dart:io';

import '../l10n/l10n.dart';
import 'android.dart';
import 'downloads_api.dart';

/// Whether the system can open files and folders for us.
final bool canOpenFiles = canPickFolders || Platform.isAndroid;

/// Android's picker returns folders that we then may not write to.
final bool canPickFolders =
    Platform.isLinux || Platform.isWindows || Platform.isMacOS;

Future<void> openPath(String path) async {
  if (!await File(path).exists()) {
    throw const RequestError('The file is no longer there');
  }
  if (Platform.isAndroid) return androidOpenFile(path);
  await _run(switch (Platform.operatingSystem) {
    // Not `start`: cmd would interpret special characters in the name.
    'windows' => ('explorer.exe', [path]),
    'macos' => ('open', [path]),
    _ => ('xdg-open', [path]),
  });
}

/// Opens the folder, with the file selected where the system can do that.
Future<void> revealPath(String path) async {
  final folder = File(path).parent;
  if (!await folder.exists()) {
    throw const RequestError('The folder is no longer there');
  }
  if (Platform.isAndroid) return androidOpenDownloads();
  await _run(switch (Platform.operatingSystem) {
    'windows' => ('explorer.exe', ['/select,', path]),
    'macos' => ('open', ['-R', path]),
    _ => ('xdg-open', [folder.path]),
  });
}

/// Opens a web page in the browser.
Future<void> openLink(String url) async {
  // Addresses come from web pages: nothing but pages may be opened.
  if (!{'http', 'https'}.contains(Uri.tryParse(url)?.scheme)) return;
  if (Platform.isAndroid) return androidOpenLink(url);
  await _run(switch (Platform.operatingSystem) {
    'windows' => ('rundll32.exe', ['url.dll,FileProtocolHandler', url]),
    'macos' => ('open', [url]),
    _ => ('xdg-open', [url]),
  });
}

Future<void> _run((String, List<String>) command) async {
  final (program, args) = command;
  try {
    await Process.start(program, args, mode: ProcessStartMode.detached);
  } on ProcessException {
    throw RequestError(tr('Could not start {program}', {'program': program}));
  }
}
