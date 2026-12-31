import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'android.dart';

/// Free bytes on the disk that holds [path], which need not exist yet. Null
/// when the system doesn't tell.
Future<int?> freeBytes(String path) async {
  var folder = Directory(path);
  while (!await folder.exists()) {
    if (folder.parent.path == folder.path) return null;
    folder = folder.parent;
  }
  try {
    if (Platform.isAndroid) return await androidFreeBytes(folder.path);
    if (Platform.isWindows) return _freeBytesWindows(folder.path);
    final result = await Process.run(
      'df',
      ['-Pk', folder.path],
      environment: {'LC_ALL': 'C'},
    );
    return result.exitCode == 0 ? parseDf('${result.stdout}') : null;
  } catch (_) {
    return null;
  }
}

/// Reads the "Available" column of `df -Pk`.
int? parseDf(String output) {
  final lines = output.trim().split('\n');
  if (lines.length < 2) return null;
  // Only the names at both ends can contain spaces.
  final m = RegExp(r'\s(\d+)\s+(\d+)\s+(-?\d+)\s+\d+%\s').firstMatch(lines[1]);
  final free = int.tryParse(m?[3] ?? '');
  return free == null || free < 0 ? null : free * 1024;
}

int? _freeBytesWindows(String path) {
  final query = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<
        Int32 Function(
          Pointer<Utf16>,
          Pointer<Uint64>,
          Pointer<Uint64>,
          Pointer<Uint64>,
        ),
        int Function(
          Pointer<Utf16>,
          Pointer<Uint64>,
          Pointer<Uint64>,
          Pointer<Uint64>,
        )
      >('GetDiskFreeSpaceExW');
  return using((arena) {
    final free = arena<Uint64>();
    final ok = query(
      path.toNativeUtf16(allocator: arena),
      free,
      nullptr,
      nullptr,
    );
    return ok == 0 ? null : free.value;
  });
}
