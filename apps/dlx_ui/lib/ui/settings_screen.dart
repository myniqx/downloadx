import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/settings.dart';
import '../services/bridge_server.dart';
import '../services/mcp_service.dart';
import '../services/download_service.dart';
import 'theme.dart';
import 'widgets/basics.dart';
import 'widgets/fields.dart';

/// The global settings. Every change is applied and saved right away.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.service,
    this.bridge,
    this.mcp,
    this.onQuit,
    this.onBack,
  });

  final DownloadService service;
  final BridgeServer? bridge;
  final McpService? mcp;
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
                        tooltip: 'Back',
                        icon: const Icon(Icons.arrow_back),
                        onPressed: onBack,
                      ),
                    const Text('Settings', style: TextSizes.title),
                  ],
                ),
                const SizedBox(height: Gap.l),
                Panel(title: 'Files', child: fields(saveFields)),
                const SizedBox(height: Gap.l),
                Panel(title: 'Speed', child: fields(speedFields)),
                const SizedBox(height: Gap.l),
                Panel(title: 'Network', child: fields(networkFields)),
                if (bridge != null) ...[
                  const SizedBox(height: Gap.l),
                  _BrowserPanel(settings: settings, bridge: bridge!, set: set),
                ],
                if (mcp != null) ...[
                  const SizedBox(height: Gap.l),
                  _AgentPanel(settings: settings, mcp: mcp!, set: set),
                ],
                const SizedBox(height: Gap.l),
                Panel(
                  title: 'App',
                  child: Column(
                    children: [
                      _Line(
                        label: 'Appearance',
                        control: SegmentedButton<AppThemeMode>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(
                              value: AppThemeMode.system,
                              label: Text('System'),
                            ),
                            ButtonSegment(
                              value: AppThemeMode.light,
                              label: Text('Light'),
                            ),
                            ButtonSegment(
                              value: AppThemeMode.dark,
                              label: Text('Dark'),
                            ),
                          ],
                          selected: {settings.themeMode},
                          onSelectionChanged: (s) =>
                              set('themeMode', s.single.name),
                        ),
                      ),
                      if (onQuit != null) ...[
                        _Line(
                          label: 'Keep running when the window is closed',
                          help:
                              'Downloads and the browser connection continue. '
                              'Start dlx again to bring the window back.',
                          control: Switch(
                            value: settings.keepRunning,
                            onChanged: (v) => set('keepRunning', v),
                          ),
                        ),
                        _Line(
                          label: 'Quit dlx',
                          help: 'Pauses all downloads; they can be resumed later.',
                          control: OutlinedButton(
                            onPressed: onQuit,
                            child: const Text('Quit'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: Gap.l),
                Row(
                  children: [
                    Flexible(
                      child: OutlinedButton(
                        onPressed: () => _override(context),
                        child: const Text('Apply to every download'),
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () => _reset(context),
                      child: const Text('Reset to defaults'),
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
      title: 'Apply to every download?',
      message:
          'Unfinished downloads lose the speed, network and folder '
          'options you set for them and follow the global settings.',
      action: 'Apply',
    )) {
      return;
    }
    if (!context.mounted) return;
    await guard(context, () async {
      await service.updateSettings(
        _engineValues(service.settings, {'headers'}),
        override: true,
      );
      if (context.mounted) notify(context, 'All downloads use these settings');
    });
  }

  Future<void> _reset(BuildContext context) async {
    if (!await confirm(
      context,
      title: 'Reset to defaults?',
      message:
          'All settings except the folder and the agent token go back '
          'to their defaults.',
      action: 'Reset',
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
  });
  final Settings settings;
  final BridgeServer bridge;
  final _Set set;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Panel(
      title: 'Browser extension',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!bridge.reachableByExtension)
            Text(
              'The extension can\'t connect: another program uses port $extensionPort. '
              'Close it and start dlx again.',
              style: TextSizes.small.copyWith(color: colors.bad),
            ),
          _Line(
            label: 'Find downloads on pages',
            help: 'The extension lists files and media it sees on the current tab',
            control: Switch(
              value: settings.browserMonitor,
              onChanged: (v) => set('browserMonitor', v),
            ),
          ),
          _Line(
            label: 'Take over downloads',
            help:
                'Files of these types that you click in the browser open in dlx. '
                'What dlx can\'t fetch stays in the browser.',
            control: Switch(
              value: settings.browserTakeOver,
              onChanged: (v) => set('browserTakeOver', v),
            ),
          ),
          const SizedBox(height: Gap.s),
          const Text('File types', style: TextSizes.body),
          const SizedBox(height: Gap.s),
          CommitField(
            label: 'File types',
            value: settings.fileTypes.join(' '),
            maxLines: 4,
            expected: 'Enter endings such as zip or mp4',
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
        notify(context, '$what copied. It contains your access token');
      }

      return Panel(
        title: 'Agents (MCP)',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Line(
              label: 'Let agents manage downloads',
              help:
                  'Programs on this computer that have your access token '
                  'can add, change and remove downloads. They never see '
                  'the values of your HTTP headers.',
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
                'Running at ${mcp.url}',
                style: TextSizes.small.copyWith(color: colors.good),
              ),
              const SizedBox(height: Gap.m),
              Wrap(
                spacing: Gap.s,
                runSpacing: Gap.s,
                children: [
                  OutlinedButton(
                    onPressed: () => copy(command, 'Command'),
                    child: const Text('Copy Claude Code command'),
                  ),
                  OutlinedButton(
                    onPressed: () => copy(config, 'Configuration'),
                    child: const Text('Copy JSON configuration'),
                  ),
                  TextButton(
                    onPressed: () => set('mcpToken', newToken()),
                    child: const Text('Replace token'),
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

class _Line extends StatelessWidget {
  const _Line({required this.label, required this.control, this.help});
  final String label;
  final String? help;
  final Widget control;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Gap.s),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: TextSizes.body),
              if (help != null)
                Text(
                  help!,
                  style: TextSizes.small.copyWith(color: context.colors.muted),
                ),
            ],
          ),
        ),
        const SizedBox(width: Gap.l),
        control,
      ],
    ),
  );
}
