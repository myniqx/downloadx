import 'dart:io';

import 'package:dlx_ui/models/settings.dart';
import 'package:dlx_ui/services/downloads_api.dart';
import 'package:downloadx/downloadx.dart';
import 'package:flutter_test/flutter_test.dart';

const fallback = Settings(targetPath: '/downloads', mcpToken: 'token');

void main() {
  test('a damaged value does not cost the other settings', () {
    final s = Settings.fromJson({
      'maxParallel': 0,
      'retryBackoff': 'x',
      'chunkMode': 'triple',
      'targetPath': '',
      'speedLimit': 5000,
      'themeMode': 'dark',
    }, fallback: fallback);
    expect(s.maxParallel, fallback.maxParallel);
    expect(s.retryBackoff, fallback.retryBackoff);
    expect(s.chunkMode, ChunkMode.auto);
    expect(s.targetPath, '/downloads');
    expect(s.speedLimit, 5000);
    expect(s.themeMode, AppThemeMode.dark);
  });

  test('defaults keep the folder and the token', () {
    final s = fallback.merge({'maxParallel': 9, 'mcpEnabled': true}).defaults();
    expect(s.toJson(), fallback.merge({'welcomed': true}).toJson());
  });

  test(
    'settings survive a restart, a broken file does not stop the app',
    () async {
      final dir = await Directory.systemTemp.createTemp('dlx_settings');
      addTearDown(() => dir.delete(recursive: true));
      final store = SettingsStore('${dir.path}/settings.json', fallback);
      final changed = fallback.merge({
        'maxRetries': 7,
        'headers': {'A': 'b'},
        'fileTypes': ['ZIP'],
      });
      await store.save(changed);
      expect((await store.load()).toJson(), changed.toJson());
      expect(changed.fileTypes, ['zip']);

      await File('${dir.path}/settings.json').writeAsString('{');
      expect((await store.load()).toJson(), fallback.toJson());
    },
  );

  group('checkSettings', () {
    Matcher fails(String text) => throwsA(
      isA<RequestError>().having((e) => e.message, 'message', contains(text)),
    );
    check(Map<String, Object?> s) => checkSettings(s, downloadSettingKeys);

    test('names what is wrong', () {
      expect(() => check({'speed': 1}), fails('Unknown setting "speed"'));
      expect(() => check({'speedLimit': -1}), fails('speedLimit'));
      expect(() => check({'targetChunkCount': 1.5}), fails('whole number'));
      expect(() => check({'chunkMode': 'x'}), fails('auto, single'));
      expect(() => check({'targetPath': 'relative/dir'}), fails('absolute'));
      expect(() => check({'journal': 'yes'}), fails('true or false'));
    });

    test('null means the global value', () {
      expect(check({'speedLimit': null}), {'speedLimit': null});
    });

    test('a file name cannot leave the folder', () {
      expect(check({'filename': '../../etc/passwd'}), {'filename': 'passwd'});
      expect(check({'filename': r'C:\x\a?.txt'}), {'filename': 'a_.txt'});
      expect(() => check({'filename': '..'}), fails('plain file name'));
      expect(() => check({'filename': 'a/'}), fails('plain file name'));
    });
  });
}
