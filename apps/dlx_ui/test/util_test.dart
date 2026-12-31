import 'package:dlx_ui/models/day_range.dart';
import 'package:dlx_ui/models/file_kind.dart';
import 'package:dlx_ui/services/disk_space.dart';
import 'package:dlx_ui/services/downloads_api.dart';
import 'package:dlx_ui/services/system_links.dart';
import 'package:dlx_ui/util/errors.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('periods of the day', () {
    bool contains(int from, int to, int hour) =>
        DayRange(from * 60, to * 60).contains(DateTime(2026, 1, 1, hour));
    expect(contains(9, 18, 9), isTrue);
    expect(contains(9, 18, 18), isFalse);
    expect(contains(22, 6, 23), isTrue);
    expect(contains(22, 6, 5), isTrue);
    expect(contains(22, 6, 12), isFalse);
    expect(contains(5, 5, 12), isTrue);
  });

  test('times of the day', () {
    expect(parseClock('9'), 540);
    expect(parseClock(' 9:30 '), 570);
    expect(parseClock('23.59'), 23 * 60 + 59);
    for (final text in ['', '24:00', '9:60', '9:5', 'x']) {
      expect(parseClock(text), isNull, reason: text);
    }
    expect(formatClock(570), '09:30');
  });

  test('kinds of files', () {
    expect(FileKind.of('Film.MKV'), FileKind.video);
    expect(FileKind.of('a.tar.gz'), FileKind.archive);
    expect(FileKind.of('zip'), FileKind.archive);
    expect(FileKind.of('readme'), FileKind.other);
    expect(FileKind.of(''), FileKind.other);
  });

  test('free space as df prints it', () {
    expect(
      parseDf(
        'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
        '/dev/sd a1 100 40 60 40% /mnt/my disk\n',
      ),
      60 * 1024,
    );
    expect(parseDf('nonsense'), isNull);
  });

  test('addresses in a text', () {
    expect(
      findAddresses('https://a.com/1\r\nhttp://b.com/2, https://a.com/1'),
      ['https://a.com/1', 'http://b.com/2'],
    );
    expect(findAddresses('ftp://a.com file:///x'), isEmpty);
  });

  test('links to the app never do more than show something', () {
    final link = AppLink.parse('dlx://add?url=https%3A%2F%2Fa.com%2Fx%3Fa%3D1');
    expect((link as AddLink).url, 'https://a.com/x?a=1');
    for (final text in [
      'dlx://open',
      'dlx://add?url=file%3A%2F%2F%2Fetc%2Fpasswd',
      'dlx://add',
      'dlx://%%%',
    ]) {
      expect(AppLink.parse(text), isA<OpenLink>(), reason: text);
    }
    expect(linkIn(['--hidden', 'dlx://open']), 'dlx://open');
    expect(linkIn(['--hidden']), isNull);
    expect(
      desktopEntry('/opt/my app/dlx_ui'),
      allOf(contains('Exec="/opt/my app/dlx_ui" %u'), isNot(contains(r'$'))),
    );
  });

  test('explains errors', () {
    String? text(String error) => explainError(error)?.text;
    expect(explainError('HTTP 403')!.newAddress, isTrue);
    expect(text('HTTP 404 Not Found'), contains('no longer'));
    expect(text('HTTP 503'), contains('busy'));
    expect(text('HTTP 502'), contains('problem'));
    expect(
      text(
        "FileSystemException: writeFrom failed, path = '/x' "
        '(OS Error: No space left on device, errno = 28)',
      ),
      contains('disk is full'),
    );
    expect(
      text("SocketException: Failed host lookup: 'a.example'"),
      contains('not found'),
    );
    expect(text('Something else'), isNull);
  });
}
