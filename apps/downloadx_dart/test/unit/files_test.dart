import 'package:downloadx/downloadx.dart';
import 'package:downloadx/src/files.dart';
import 'package:test/test.dart';

import '../helpers/mock_io.dart';

/// Rename always fails, as it does across devices.
class _CrossDeviceIo extends MockIo {
  _CrossDeviceIo({this.copy});

  final Future<void> Function(MockIo io, String from, String to)? copy;

  @override
  Future<void> rename(String from, String to) async => throw StateError('EXDEV');

  @override
  Future<void> Function(String from, String to)? get copyFile {
    final copy = this.copy;
    return copy == null ? null : (from, to) => copy(this, from, to);
  }
}

void main() {
  group('sanitizeFilename', () {
    const cases = {
      'report.pdf': 'report.pdf',
      '../../etc/passwd': 'passwd',
      r'C:\temp\a.txt': 'a.txt',
      'a:b?.txt': 'a_b_.txt',
      'line\nbreak.txt': 'line_break.txt',
      'trailing. . ': 'trailing',
      '.gitignore': '.gitignore',
      'CON.txt': '_CON.txt',
      'örnek dosya.txt': 'örnek dosya.txt',
    };
    cases.forEach((input, expected) {
      test('$input → $expected', () => expect(sanitizeFilename(input), expected));
    });

    for (final input in ['', '..', '.', 'dir/', '  ']) {
      test('rejects "$input"', () => expect(sanitizeFilename(input), isNull));
    }
  });

  test('path helpers split names and directories', () {
    expect(splitExtension('a.tar.gz'), (stem: 'a.tar', ext: '.gz'));
    expect(splitExtension('.env'), (stem: '.env', ext: ''));
    expect(dirname('/a/b.txt'), '/a');
    expect(dirname('/b.txt'), '/');
    expect(dirname(r'C:\dl\b.txt'), r'C:\dl');
    expect(dirname('b.txt'), '.');
  });

  test('claimTarget avoids existing files and names claimed in parallel',
      () async {
    final io = MockIo();
    await io.writeFile('/dl/a.txt', [0]);
    final claims = await Future.wait([
      claimTarget(io, '/dl', 'a.txt'),
      claimTarget(io, '/dl', 'a.txt'),
    ]);
    expect(claims.map((c) => c.filename),
        unorderedEquals(['a (1).txt', 'a (2).txt']));

    for (final c in claims) {
      c.release();
    }
    expect((await claimTarget(io, '/dl', 'a.txt')).filename, 'a (1).txt');
  });

  group('moveFile', () {
    for (final hasCopy in [true, false]) {
      test('copies when rename fails (copyFile available: $hasCopy)', () async {
        final io = _CrossDeviceIo(
            copy: hasCopy
                ? (io, from, to) async => io.files[to] = io.files[from]!
                : null);
        await io.writeFile('/a', [1, 2]);
        await moveFile(io, '/a', '/b');
        expect(io.files, {
          '/b': [1, 2]
        });
      });
    }

    test('keeps the source and leaves no partial target when the copy fails',
        () async {
      final io = _CrossDeviceIo(copy: (io, from, to) async {
        await io.writeFile(to, [1]);
        throw StateError('disk full');
      });
      await io.writeFile('/a', [1, 2]);
      await expectLater(
          moveFile(io, '/a', '/b'),
          throwsA(isA<StateError>()
              .having((e) => e.message, 'message', 'EXDEV')));
      expect(io.files.keys, ['/a']);
    });

    test('NativeIo.copyFile exists so large files skip memory', () {
      expect(NativeIo().copyFile, isNotNull);
    });
  });
}
