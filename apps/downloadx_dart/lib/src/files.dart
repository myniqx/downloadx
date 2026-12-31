import 'dart:math';

import 'io.dart';

final _reservedWindowsNames =
    RegExp(r'^(?:con|prn|aux|nul|com\d|lpt\d)(?:\..*)?$', caseSensitive: false);
final _invalidCharacters = RegExp(r'[\p{Cc}<>:"|?*]', unicode: true);

/// Turns a server-supplied name into a plain filename: directories are dropped
/// and characters that are invalid on any major platform are replaced. Returns
/// null when nothing usable is left.
String? sanitizeFilename(String name) {
  final base = name.split(RegExp(r'[/\\]')).last;
  final cleaned = base
      .replaceAll(_invalidCharacters, '_')
      .trim()
      .replaceFirst(RegExp(r'[. ]+$'), '');
  if (cleaned.isEmpty) return null;
  return _reservedWindowsNames.hasMatch(cleaned) ? '_$cleaned' : cleaned;
}

/// Splits [name] into stem and extension; the extension includes its dot.
({String stem, String ext}) splitExtension(String name) {
  final dot = name.lastIndexOf('.');
  return dot > 0
      ? (stem: name.substring(0, dot), ext: name.substring(dot))
      : (stem: name, ext: '');
}

/// Parent directory of [path]; accepts both `/` and `\` separators.
String dirname(String path) {
  final idx = max(path.lastIndexOf('/'), path.lastIndexOf(r'\'));
  if (idx < 0) return '.';
  return idx == 0 ? path.substring(0, 1) : path.substring(0, idx);
}

/// Output paths being written right now, per I/O backend.
final _claimedPaths = Expando<Set<String>>();

/// An output path reserved by [claimTarget]; call [release] once it is written.
class ClaimedTarget {
  final String filename;
  final String path;
  final void Function() release;

  /// Creates a [ClaimedTarget].
  const ClaimedTarget(
      {required this.filename, required this.path, required this.release});
}

/// Picks an output path that neither exists nor is being written by another
/// download, appending ` (1)`, ` (2)`, ... to the name when needed.
Future<ClaimedTarget> claimTarget(
    DownloadxIo io, String dir, String filename) async {
  final claimed = _claimedPaths[io] ??= <String>{};
  final (:stem, :ext) = splitExtension(filename);
  for (var n = 0;; n += 1) {
    final candidate = n == 0 ? filename : '$stem ($n)$ext';
    final path = io.joinPath([dir, candidate]);
    // Claim before the async check so two finishing downloads can't both win.
    if (!claimed.add(path)) continue;
    var taken = true;
    try {
      taken = await io.exists(path);
    } finally {
      if (taken) claimed.remove(path);
    }
    if (!taken) {
      return ClaimedTarget(
          filename: candidate, path: path, release: () => claimed.remove(path));
    }
  }
}

/// Moves a file, falling back to copy + delete when `rename` fails (typically
/// because source and target live on different devices).
Future<void> moveFile(DownloadxIo io, String from, String to) async {
  try {
    await io.rename(from, to);
    return;
  } catch (_) {
    if (!await io.exists(from) || !await _copy(io, from, to)) rethrow;
  }
  await safeUnlink(io, from);
}

Future<bool> _copy(DownloadxIo io, String from, String to) async {
  try {
    final copyFile = io.copyFile;
    if (copyFile != null) {
      await copyFile(from, to);
    } else {
      await io.writeFile(to, await io.readFile(from));
    }
    return true;
  } catch (_) {
    await safeUnlink(io, to);
    return false;
  }
}

/// Deletes [path] if it exists; failures are ignored.
Future<void> safeUnlink(DownloadxIo io, String path) async {
  try {
    if (await io.exists(path)) await io.unlink(path);
  } catch (_) {
    /* ignore */
  }
}
