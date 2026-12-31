import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../models/file_kind.dart';
import '../models/settings.dart';
import '../services/bridge_server.dart';
import '../services/mcp_service.dart';
import '../services/download_service.dart';
import '../services/system_links.dart';
import '../util/format.dart';
import 'theme.dart';
import 'welcome_dialog.dart';
import 'widgets/app_options.dart';
import 'widgets/basics.dart';
import 'widgets/fields.dart';

/// The global settings. Every change is applied and saved right away.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.service,
    this.bridge,
    this.mcp,
    this.startAtLogin,
    this.onQuit,
    this.onBack,
  });

  final DownloadService service;
  final BridgeServer? bridge;
  final McpService? mcp;
  final StartAtLogin? startAtLogin;
  final VoidCallback? onQuit;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final settings = service.settings;
    final values = settings.toJson();
    void set(String key, Object? value) =>
        guard(context, () => service.updateSettings({key: value}));

    Widget fields(List<FieldSpec> specs) => Column(
      children: [
        for (final spec in specs)
          if (spec.global)
            SettingField(
              key: ValueKey(spec.key),
              spec: spec,
              value: values[spec.key],
              onChanged: (v) => set(spec.key, v),
            ),
      ],
    );

    return ListView(
      padding: const EdgeInsets.all(Gap.xl),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    if (onBack != null)
                      IconButton(
                        tooltip: tr('Back'),
                        icon: const Icon(Icons.arrow_back),
                        onPressed: onBack,
                      ),
                    Text(tr('Settings'), style: TextSizes.title),
                  ],
                ),
                const SizedBox(height: Gap.l),
                Panel(
                  title: tr('Files'),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      fields(saveFields),
                      _TypeFolders(settings: settings, set: set),
                    ],
                  ),
                ),
                const SizedBox(height: Gap.l),
                Panel(title: tr('Speed'), child: fields(speedFields)),
                const SizedBox(height: Gap.l),
                _TimesPanel(settings: settings, set: set),
                const SizedBox(height: Gap.l),
                Panel(title: tr('Network'), child: fields(networkFields)),
                if (bridge != null) ...[
                  const SizedBox(height: Gap.l),
                  _BrowserPanel(
                    settings: settings,
                    bridge: bridge!,
                    set: set,
                    onSetUp: () => showWelcomeDialog(
                      context,
                      service,
                      bridge: bridge,
                      startAtLogin: startAtLogin,
                    ),
                  ),
                ],
                if (mcp != null) ...[
                  const SizedBox(height: Gap.l),
                  _AgentPanel(settings: settings, mcp: mcp!, set: set),
                ],
                const SizedBox(height: Gap.l),
                Panel(
                  title: tr('App'),
                  child: Column(
                    children: [
                      LanguagePicker(service: service),
                      SettingLine(
                        label: tr('Appearance'),
                        control: SegmentedButton<AppThemeMode>(
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment(
                              value: AppThemeMode.system,
                              label: Text(tr('System')),
                            ),
                            ButtonSegment(
                              value: AppThemeMode.light,
                              label: Text(tr('Light')),
                            ),
                            ButtonSegment(
                              value: AppThemeMode.dark,
                              label: Text(tr('Dark')),
                            ),
                          ],
                          selected: {settings.themeMode},
                          onSelectionChanged: (s) =>
                              set('themeMode', s.single.name),
                        ),
                      ),
                      SettingLine(
                        label: tr('Continue downloads after a restart'),
                        help: tr('What was running when dlx ended goes on'),
                        control: Switch(
                          value: settings.resumeOnStart,
                          onChanged: (v) => set('resumeOnStart', v),
                        ),
                      ),
                      if (startAtLogin?.isSupported ?? false)
                        StartAtLoginLine(startAtLogin: startAtLogin!),
                      if (onQuit != null) ...[
                        SettingLine(
                          label: tr('Notifications'),
                          help: tr(
                            'When a download finishes or fails while you are '
                            'not looking at dlx',
                          ),
                          control: Switch(
                            value: settings.notifications,
                            onChanged: (v) => set('notifications', v),
                          ),
                        ),
                        SettingLine(
                          label: tr('Keep running when the window is closed'),
                          help: tr(
                            'Downloads and the browser connection continue. '
                            'Start dlx again to bring the window back.',
                          ),
                          control: Switch(
                            value: settings.keepRunning,
                            onChanged: (v) => set('keepRunning', v),
                          ),
                        ),
                        SettingLine(
                          label: tr('Quit dlx'),
                          help: tr(
                            'Stops all downloads; they can be continued later.',
                          ),
                          control: OutlinedButton(
                            onPressed: onQuit,
                            child: Text(tr('Quit')),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: Gap.l),
                Wrap(
                  spacing: Gap.s,
                  runSpacing: Gap.s,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    OutlinedButton(
                      onPressed: () => _override(context),
                      child: Text(tr('Apply to every download')),
                    ),
                    TextButton(
                      onPressed: () => _reset(context),
                      child: Text(tr('Reset to defaults')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Map<String, Object?> _engineValues(Settings s, Set<String> without) => {
    for (final e in s.toJson().entries)
      if (Settings.engineKeys.contains(e.key) && !without.contains(e.key))
        e.key: e.value,
  };

  Future<void> _override(BuildContext context) async {
    if (!await confirm(
      context,
      title: tr('Apply to every download?'),
      message: tr(
        'Unfinished downloads lose the speed, network and folder '
        'options you set for them and follow the global settings.',
      ),
      action: tr('Apply'),
    )) {
      return;
    }
    if (!context.mounted) return;
    await guard(context, () async {
      await service.updateSettings(
        _engineValues(service.settings, {'headers'}),
        override: true,
      );
      if (!context.mounted) return;
      notify(context, tr('All downloads use these settings'));
    });
  }

  Future<void> _reset(BuildContext context) async {
    if (!await confirm(
      context,
      title: tr('Reset to defaults?'),
      message: tr(
        'All settings except the folder, the language and the agent token go '
        'back to their defaults.',
      ),
      action: tr('Reset'),
    )) {
      return;
    }
    if (!context.mounted) return;
    await guard(
      context,
      () => service.updateSettings(service.settings.defaults().toJson()),
    );
  }
}

typedef _Set = void Function(String key, Object? value);

class _BrowserPanel extends StatelessWidget {
  const _BrowserPanel({
    required this.settings,
    required this.bridge,
    required this.set,
    required this.onSetUp,
  });
  final Settings settings;
  final BridgeServer bridge;
  final _Set set;
  final VoidCallback onSetUp;

  @override
  Widget build(BuildContext context) {
    return Panel(
      title: tr('Browser extension'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: ExtensionStatus(bridge: bridge)),
              const SizedBox(width: Gap.m),
              TextButton(onPressed: onSetUp, child: Text(tr('Set up'))),
            ],
          ),
          SettingLine(
            label: tr('Find downloads on pages'),
            help: tr(
              'The extension lists files and media it sees on the current tab',
            ),
            control: Switch(
              value: settings.browserMonitor,
              onChanged: (v) => set('browserMonitor', v),
            ),
          ),
          SettingLine(
            label: tr('Take over downloads'),
            help: tr(
              'Files of these types that you click in the browser open in dlx. '
              "What dlx can't fetch stays in the browser.",
            ),
            control: Switch(
              value: settings.browserTakeOver,
              onChanged: (v) => set('browserTakeOver', v),
            ),
          ),
          SettingLine(
            label: tr('Smallest size to take over'),
            help: tr('Smaller files stay in the browser. 0 takes every size'),
            control: SizedBox(
              width: 130,
              child: CommitField(
                label: tr('Smallest size to take over'),
                value: editBytes(settings.takeOverMinSize),
                textAlign: TextAlign.end,
                parse: parseBytes,
                expected: tr('A size, for example 2 MB'),
                onCommit: (v) => set('takeOverMinSize', v),
              ),
            ),
          ),
          const SizedBox(height: Gap.s),
          Text(tr('File types'), style: TextSizes.body),
          const SizedBox(height: Gap.s),
          CommitField(
            label: tr('File types'),
            value: settings.fileTypes.join(' '),
            maxLines: 4,
            expected: tr('Enter endings such as zip or mp4'),
            parse: (s) {
              final types = s
                  .toLowerCase()
                  .split(RegExp(r'[\s,.;*]+'))
                  .where((t) => t.isNotEmpty)
                  .toSet()
                  .toList();
              return types.isEmpty ||
                      types.any((t) => !RegExp(r'^[a-z0-9]+$').hasMatch(t))
                  ? null
                  : types;
            },
            onCommit: (v) => set('fileTypes', v),
          ),
        ],
      ),
    );
  }
}

class _AgentPanel extends StatelessWidget {
  const _AgentPanel({
    required this.settings,
    required this.mcp,
    required this.set,
  });
  final Settings settings;
  final McpService mcp;
  final _Set set;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: mcp,
    builder: (context, _) {
      final colors = context.colors;
      final header = 'Authorization: Bearer ${settings.mcpToken}';
      final command =
          "claude mcp add --transport http dlx ${mcp.url} --header '$header'";
      final config = const JsonEncoder.withIndent('  ').convert({
        'mcpServers': {
          'dlx': {
            'type': 'http',
            'url': mcp.url,
            'headers': {'Authorization': 'Bearer ${settings.mcpToken}'},
          },
        },
      });
      void copy(String text, String what) {
        Clipboard.setData(ClipboardData(text: text));
        notify(
          context,
          tr('{what} copied. It contains your access token', {'what': what}),
        );
      }

      return Panel(
        title: tr('Agents (MCP)'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingLine(
              label: tr('Let agents manage downloads'),
              help: tr(
                'Programs on this computer that have your access token '
                'can add, change and remove downloads. They never see '
                'the values of your HTTP headers.',
              ),
              control: Switch(
                value: settings.mcpEnabled,
                onChanged: (v) => set('mcpEnabled', v),
              ),
            ),
            if (mcp.error != null)
              Text(
                mcp.error!,
                style: TextSizes.small.copyWith(color: colors.bad),
              ),
            if (mcp.running) ...[
              const SizedBox(height: Gap.s),
              Text(
                tr('Running at {url}', {'url': mcp.url}),
                style: TextSizes.small.copyWith(color: colors.good),
              ),
              const SizedBox(height: Gap.m),
              Wrap(
                spacing: Gap.s,
                runSpacing: Gap.s,
                children: [
                  OutlinedButton(
                    onPressed: () => copy(command, tr('Command')),
                    child: Text(tr('Copy Claude Code command')),
                  ),
                  OutlinedButton(
                    onPressed: () => copy(config, tr('Configuration')),
                    child: Text(tr('Copy JSON configuration')),
                  ),
                  TextButton(
                    onPressed: () => set('mcpToken', newToken()),
                    child: Text(tr('Replace token')),
                  ),
                ],
              ),
            ],
          ],
        ),
      );
    },
  );
}

class _TypeFolders extends StatelessWidget {
  const _TypeFolders({required this.settings, required this.set});
  final Settings settings;
  final _Set set;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SettingLine(
        label: tr('A folder for each kind of file'),
        help: tr('Downloads with a folder of their own are not affected'),
        control: Switch(
          value: settings.sortByType,
          onChanged: (v) => set('sortByType', v),
        ),
      ),
      if (settings.sortByType)
        for (final kind in FileKind.values)
          if (kind != FileKind.other)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Gap.xs),
              child: Row(
                children: [
                  Icon(kind.icon, size: 18, color: context.colors.muted),
                  const SizedBox(width: Gap.s),
                  SizedBox(
                    width: 110,
                    child: Text(tr(kind.folder), style: TextSizes.body),
                  ),
                  Expanded(
                    child: CommitField(
                      label: tr(kind.folder),
                      value: settings.typeFolders[kind.name] ?? kind.folder,
                      hint: tr('The main folder'),
                      parse: (s) => s.trim(),
                      onCommit: (v) => set('typeFolders', {
                        ...settings.typeFolders,
                        kind.name: '$v',
                      }),
                    ),
                  ),
                ],
              ),
            ),
    ],
  );
}

/// What depends on the time of the day.
class _TimesPanel extends StatelessWidget {
  const _TimesPanel({required this.settings, required this.set});
  final Settings settings;
  final _Set set;

  Widget _hours(int from, int to, String fromKey, String toKey) => SettingLine(
    label: tr('Between'),
    control: Row(
      children: [
        ClockField(
          label: tr('From'),
          value: from,
          onChanged: (v) => set(fromKey, v),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: Gap.s),
          child: Text('–'),
        ),
        ClockField(label: tr('To'), value: to, onChanged: (v) => set(toKey, v)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Panel(
    title: tr('Schedule'),
    child: Column(
      children: [
        SettingLine(
          label: tr('Download only at certain times'),
          help: tr(
            'Outside of them downloads wait. dlx has to be running when the '
            'time comes.',
          ),
          control: Switch(
            value: settings.scheduleOn,
            onChanged: (v) => set('scheduleOn', v),
          ),
        ),
        if (settings.scheduleOn)
          _hours(
            settings.scheduleFrom,
            settings.scheduleTo,
            'scheduleFrom',
            'scheduleTo',
          ),
        SettingLine(
          label: tr('Slow down at certain times'),
          help: tr('Keeps the connection free for other things'),
          control: Switch(
            value: settings.slowOn,
            onChanged: (v) => set('slowOn', v),
          ),
        ),
        if (settings.slowOn) ...[
          _hours(settings.slowFrom, settings.slowTo, 'slowFrom', 'slowTo'),
          SettingLine(
            label: tr('Speed limit'),
            control: SizedBox(
              width: 130,
              child: CommitField(
                label: tr('Speed limit'),
                value: editBytes(settings.slowLimit),
                textAlign: TextAlign.end,
                parse: (s) => switch (parseBytes(s)) {
                  final int bytes when bytes > 0 => bytes,
                  _ => null,
                },
                expected: tr('A size, for example 2 MB'),
                onCommit: (v) => set('slowLimit', v),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}
