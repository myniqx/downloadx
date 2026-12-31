import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../models/download_info.dart';
import '../../models/download_item.dart';
import '../../models/file_kind.dart';
import '../../services/downloads_api.dart';
import '../../services/file_actions.dart';
import '../../util/errors.dart';
import '../../util/format.dart';
import '../theme.dart';
import 'basics.dart';
import 'charts.dart';
import 'fields.dart';

/// One download with everything that can be done to it. Used by the side panel
/// of the main window and by download windows alike.
class DownloadView extends StatelessWidget {
  const DownloadView({
    super.key,
    required this.item,
    required this.api,
    this.header,
    this.onRemoved,
    this.onOpenStream,
  });

  final DownloadItem item;
  final DownloadsApi api;

  /// Extra controls next to the name, for example to close the panel.
  final Widget? header;
  final VoidCallback? onRemoved;

  /// Shows a stream of a playlist instead, after it was started.
  final ValueChanged<String>? onOpenStream;

  @override
  Widget build(BuildContext context) => DefaultTabController(
    key: ValueKey(item.id),
    length: 3,
    child: ListenableBuilder(
      listenable: item,
      builder: (context, _) {
        final info = item.info;
        final colors = context.colors;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.s, 0),
              child: Row(
                children: [
                  FileIcon(info: info),
                  const SizedBox(width: Gap.m),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Tooltip(
                          message: info.filename,
                          child: Text(
                            info.filename,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextSizes.heading,
                          ),
                        ),
                        Text(
                          Uri.tryParse(info.url)?.host ?? info.url,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextSizes.small.copyWith(color: colors.muted),
                        ),
                      ],
                    ),
                  ),
                  ?header,
                ],
              ),
            ),
            const SizedBox(height: Gap.s),
            TabBar(
              dividerColor: colors.line,
              labelStyle: TextSizes.body.copyWith(
                fontWeight: FontWeight.w600,
                fontFamily: 'Inter',
              ),
              unselectedLabelStyle: TextSizes.body.copyWith(
                fontFamily: 'Inter',
              ),
              tabs: [
                Tab(height: 36, text: tr('Progress')),
                Tab(height: 36, text: tr('Options')),
                Tab(height: 36, text: tr('Log')),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  info.streams.isEmpty
                      ? _ProgressTab(item: item, api: api)
                      : _StreamsTab(
                          info: info,
                          api: api,
                          onOpenStream: onOpenStream,
                        ),
                  _OptionsTab(info: info, api: api),
                  _LogTab(item: item, api: api),
                ],
              ),
            ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.all(Gap.m),
              child: DownloadActions(
                info: info,
                api: api,
                onRemoved: onRemoved,
              ),
            ),
          ],
        );
      },
    ),
  );
}

class FileIcon extends StatelessWidget {
  const FileIcon({super.key, required this.info});
  final DownloadInfo info;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final kind = info.isHls ? FileKind.video : FileKind.of(info.filename);
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: colors.raised,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(kind.icon, size: 19, color: colors.muted),
    );
  }
}

/// "12.4 MB of 60.0 MB", or segments for a stream.
String amountText(DownloadInfo info) {
  if (info.streams.isNotEmpty) {
    return tr('{n} qualities', {'n': info.streams.length});
  }
  final done = formatBytes(info.downloadedBytes);
  if (info.isHls) {
    // Unknown before the playlist is read and after a restart of the app.
    final segments = info.segmentsTotal;
    return segments == null || info.phase == Phase.completed
        ? done
        : tr('{done} of {total} segments · {size}', {
            'done': info.segmentsDone ?? 0,
            'total': segments,
            'size': done,
          });
  }
  final total = info.totalBytes;
  if (total == null) return done;
  return info.phase == Phase.completed
      ? formatBytes(total)
      : tr('{done} of {total}', {'done': done, 'total': formatBytes(total)});
}

/// The qualities a master playlist offers.
class _StreamsTab extends StatelessWidget {
  const _StreamsTab({
    required this.info,
    required this.api,
    required this.onOpenStream,
  });
  final DownloadInfo info;
  final DownloadsApi api;
  final ValueChanged<String>? onOpenStream;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(Gap.l),
    children: [
      Text(tr('Choose a quality'), style: TextSizes.heading),
      const SizedBox(height: Gap.xs),
      Text(
        tr(
          'This address offers the same video in several versions. '
          'Each one is a download of its own.',
        ),
        style: TextSizes.small.copyWith(color: context.colors.muted),
      ),
      const SizedBox(height: Gap.m),
      for (final MapEntry(key: id, value: name) in info.streams.entries)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.xs),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextSizes.body,
                ),
              ),
              const SizedBox(width: Gap.m),
              OutlinedButton(
                onPressed: () => guard(context, () async {
                  await api.start(id);
                  onOpenStream?.call(id);
                }),
                child: Text(tr('Download')),
              ),
            ],
          ),
        ),
      const SizedBox(height: Gap.l),
      _Fact(tr('Address'), info.url, copy: true),
    ],
  );
}

class _ProgressTab extends StatelessWidget {
  const _ProgressTab({required this.item, required this.api});
  final DownloadItem item;
  final DownloadsApi api;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final info = item.info;
    final phaseColor = colors.phase(info.phase);
    return ListView(
      padding: const EdgeInsets.all(Gap.l),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              info.progress == null
                  ? formatBytes(info.downloadedBytes)
                  : formatPercent(info.progress),
              style: TextSizes.number.copyWith(
                fontSize: 30,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            Text(
              info.phase.label,
              style: TextSizes.body.copyWith(
                color: phaseColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: Gap.s),
        DownloadBar(info: info, height: 10),
        const SizedBox(height: Gap.s),
        Text(
          amountText(info),
          style: TextSizes.number.copyWith(color: colors.muted),
        ),
        if (info.error != null && info.phase == Phase.failed) ...[
          const SizedBox(height: Gap.m),
          _Failure(info: info, api: api),
        ],
        if (info.startsAt != null) ...[
          const SizedBox(height: Gap.m),
          _Notice(
            icon: Icons.schedule,
            color: colors.muted,
            text: tr('Waits for the scheduled hours, from {time}.', {
              'time': info.startsAt,
            }),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () =>
                  guard(context, () => api.start(info.id, now: true)),
              child: Text(tr('Start now')),
            ),
          ),
        ],
        const SizedBox(height: Gap.l),
        Row(
          children: [
            _Stat(
              tr('Speed'),
              info.phase == Phase.downloading ? formatSpeed(info.speed) : '—',
            ),
            _Stat(
              tr('Time left'),
              info.etaMs == null ? '—' : formatDuration(info.etaMs!),
            ),
            _Stat(tr('Elapsed'), formatDuration(info.elapsedMs)),
          ],
        ),
        if (info.phase != Phase.completed) ...[
          const SizedBox(height: Gap.l),
          SpeedChart(
            history: item.speedHistory,
            limit: info.config['speedLimit'] as int? ?? 0,
          ),
          const SizedBox(height: Gap.l),
          Text(
            tr('Connections ({n})', {'n': info.activeChunks}),
            style: TextSizes.heading,
          ),
          const SizedBox(height: Gap.s),
          ConnectionList(info: info),
        ],
        const SizedBox(height: Gap.l),
        _Fact(tr('Address'), info.url, copy: true),
        _Fact(tr('Folder'), '${info.config['targetPath']}', copy: true),
        if (info.contentType != null) _Fact(tr('Type'), info.contentType!),
        if (info.acceptsRanges != null)
          _Fact(
            tr('Can be resumed'),
            info.acceptsRanges! ? tr('Yes') : tr('No'),
          ),
        _Fact(tr('Added'), _time(info.addedAt)),
        if (info.completedAt != null)
          _Fact(tr('Finished'), _time(info.completedAt!)),
        if (info.description != null) _Fact(tr('Note'), info.description!),
        for (final e in info.metadata.entries) _Fact(e.key, e.value),
      ],
    );
  }

  static String _time(int ms) {
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => '$n'.padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}

/// Why a download failed and the ways out of it.
class _Failure extends StatelessWidget {
  const _Failure({required this.info, required this.api});
  final DownloadInfo info;
  final DownloadsApi api;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final error = info.error!;
    final explained = explainError(error);
    final page = info.metadata['page'] ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Notice(
          icon: Icons.error_outline,
          color: colors.bad,
          text: explained?.text ?? tr(error),
        ),
        if (explained != null)
          Padding(
            padding: const EdgeInsets.only(left: 26, top: Gap.xs),
            child: SelectableText(
              error,
              style: TextSizes.small.copyWith(color: colors.muted),
            ),
          ),
        if (explained?.newAddress ?? false)
          Padding(
            padding: const EdgeInsets.only(left: 26, top: Gap.s),
            child: Wrap(
              spacing: Gap.s,
              runSpacing: Gap.s,
              children: [
                if (page.startsWith('http'))
                  OutlinedButton(
                    onPressed: () => guard(context, () => openLink(page)),
                    child: Text(tr('Open page')),
                  ),
                OutlinedButton(
                  onPressed: () => changeAddress(context, info, api),
                  child: Text(tr('Change address…')),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Asks for another address of the same file and continues from there.
Future<void> changeAddress(
  BuildContext context,
  DownloadInfo info,
  DownloadsApi api,
) async {
  final url = await showDialog<String>(
    context: context,
    builder: (_) => _AddressDialog(info: info),
  );
  if (url == null || !context.mounted) return;
  await guard(context, () => api.changeAddress(info.id, url));
}

class _AddressDialog extends StatefulWidget {
  const _AddressDialog({required this.info});
  final DownloadInfo info;

  @override
  State<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<_AddressDialog> {
  late final _url = TextEditingController(text: widget.info.url)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.info.url.length,
    );

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _url.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('Change address')),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr(
              'Enter a new link to the same file. What is already downloaded '
              'is kept if the server has the same file there.',
            ),
          ),
          const SizedBox(height: Gap.m),
          TextField(
            controller: _url,
            autofocus: true,
            style: TextSizes.body,
            keyboardType: TextInputType.url,
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('Cancel')),
      ),
      FilledButton(onPressed: _submit, child: Text(tr('Continue download'))),
    ],
  );
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.color, required this.text});
  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, size: 18, color: color),
      const SizedBox(width: Gap.s),
      Expanded(
        child: SelectableText(
          text,
          style: TextSizes.body.copyWith(color: color),
        ),
      ),
    ],
  );
}

class _Stat extends StatelessWidget {
  const _Stat(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextSizes.small.copyWith(color: context.colors.muted),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          maxLines: 1,
          style: TextSizes.number.copyWith(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value, {this.copy = false});
  final String label;
  final String value;
  final bool copy;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 116,
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextSizes.small.copyWith(color: colors.muted),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextSizes.small,
            ),
          ),
          if (copy)
            Tooltip(
              message: tr('Copy'),
              child: InkWell(
                borderRadius: BorderRadius.circular(4),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: value));
                  notify(context, tr('{what} copied', {'what': label}));
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Icon(Icons.copy, size: 14, color: colors.muted),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _OptionsTab extends StatelessWidget {
  const _OptionsTab({required this.info, required this.api});
  final DownloadInfo info;
  final DownloadsApi api;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    void set(String key, Object? value) =>
        guard(context, () => api.configure(info.id, {key: value}));
    final done = info.phase == Phase.completed;
    return ListView(
      padding: const EdgeInsets.all(Gap.l),
      children: [
        Text(
          done
              ? tr(
                  'This download is finished. Changes apply if you download '
                  'it again.',
                )
              : tr('Changes take effect right away, also while downloading.'),
          style: TextSizes.small.copyWith(color: colors.muted),
        ),
        if (!done) ...[
          const SizedBox(height: Gap.m),
          Text(tr('File name'), style: TextSizes.body),
          const SizedBox(height: Gap.s),
          CommitField(
            label: tr('File name'),
            value: info.filename,
            parse: (s) => s.trim().isEmpty ? null : s.trim(),
            expected: tr('Enter a name'),
            onCommit: (v) => set('filename', v),
          ),
        ],
        for (final spec in [
          if (!done) ...saveFields,
          ...speedFields,
          ...networkFields,
        ])
          if (spec.perDownload)
            SettingField(
              key: ValueKey(spec.key),
              spec: spec,
              value: info.config[spec.key],
              inherits: true,
              overridden: info.overrides.contains(spec.key),
              onChanged: (v) => set(spec.key, v),
            ),
        const SizedBox(height: Gap.s),
        Text(tr('Note'), style: TextSizes.body),
        const SizedBox(height: Gap.s),
        CommitField(
          label: tr('Note'),
          value: info.description ?? '',
          maxLines: 3,
          parse: (s) => s,
          onCommit: (v) =>
              set('description', '$v'.trim().isEmpty ? null : '$v'.trim()),
        ),
        const SizedBox(height: Gap.l),
        Text(tr('Your own data'), style: TextSizes.body),
        const SizedBox(height: Gap.s),
        MapField(values: info.metadata, onChanged: (v) => set('metadata', v)),
      ],
    );
  }
}

class _LogTab extends StatefulWidget {
  const _LogTab({required this.item, required this.api});
  final DownloadItem item;
  final DownloadsApi api;

  @override
  State<_LogTab> createState() => _LogTabState();
}

class _LogTabState extends State<_LogTab> {
  List<LogLine> _lines = const [];
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    widget.item.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    widget.item.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final lines = await widget.api.logs(widget.item.id);
      if (mounted) setState(() => _lines = lines);
    } catch (_) {
      // Removed meanwhile; the view is about to go away.
    } finally {
      _loading = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      children: [
        Expanded(
          child: _lines.isEmpty
              ? EmptyState(
                  icon: Icons.notes_outlined,
                  title: tr('Nothing logged yet'),
                )
              : SelectionArea(
                  child: ListView.builder(
                    padding: const EdgeInsets.all(Gap.l),
                    itemCount: _lines.length,
                    itemBuilder: (context, i) {
                      // Newest first.
                      final line = _lines[_lines.length - 1 - i];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '${_clock(line.timestamp)}  ',
                                style: TextStyle(color: colors.faint),
                              ),
                              TextSpan(
                                text: line.message,
                                style: TextStyle(
                                  color: switch (line.level.name) {
                                    'error' => colors.bad,
                                    'warn' => colors.warn,
                                    _ => colors.text,
                                  },
                                ),
                              ),
                            ],
                          ),
                          style: TextSizes.number.copyWith(fontSize: 12),
                        ),
                      );
                    },
                  ),
                ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.all(Gap.s),
            child: TextButton.icon(
              icon: const Icon(Icons.copy, size: 16),
              label: Text(tr('Copy report')),
              onPressed: () => guard(context, () async {
                final report = await widget.api.report(widget.item.id);
                await Clipboard.setData(
                  ClipboardData(
                    text:
                        '$report\n\n${[for (final l in _lines) '${_clock(l.timestamp)} ${l.level.name}: ${l.message}'].join('\n')}',
                  ),
                );
                if (context.mounted) notify(context, tr('Report copied'));
              }),
            ),
          ),
        ),
      ],
    );
  }

  static String _clock(int ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms)
          .toIso8601String()
          .substring(11, 19);
}

/// The main action for the current state, and the rest in a menu.
class DownloadActions extends StatelessWidget {
  const DownloadActions({
    super.key,
    required this.info,
    required this.api,
    this.onRemoved,
  });

  final DownloadInfo info;
  final DownloadsApi api;
  final VoidCallback? onRemoved;

  @override
  Widget build(BuildContext context) {
    final phase = info.phase;
    final id = info.id;
    final playlist = info.streams.isNotEmpty;
    return Row(
      children: [
        Expanded(
          child: phase == Phase.completed
              ? (canOpenFiles && !playlist
                    ? FilledButton.icon(
                        onPressed: () => guard(context, () => api.openFile(id)),
                        icon: const Icon(Icons.open_in_new, size: 17),
                        label: Text(tr('Open')),
                      )
                    : FilledButton.icon(
                        onPressed: () => guard(context, () => api.restart(id)),
                        icon: const Icon(Icons.refresh, size: 17),
                        label: Text(
                          playlist ? tr('Look again') : tr('Download again'),
                        ),
                      ))
              : phase.canPause
              ? FilledButton.icon(
                  onPressed: () => guard(context, () => api.pause(id)),
                  icon: const Icon(Icons.pause, size: 17),
                  label: Text(tr('Pause')),
                )
              : FilledButton.icon(
                  onPressed: () => guard(context, () => api.start(id)),
                  icon: const Icon(Icons.play_arrow, size: 17),
                  label: Text(switch (phase) {
                    Phase.failed => tr('Try again'),
                    Phase.idle => tr('Start'),
                    _ => tr('Resume'),
                  }),
                ),
        ),
        if (phase == Phase.completed && canOpenFiles && !playlist) ...[
          const SizedBox(width: Gap.s),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => guard(context, () => api.showInFolder(id)),
              icon: const Icon(Icons.folder_open, size: 17),
              label: Text(tr('Show in folder')),
            ),
          ),
        ],
        const SizedBox(width: Gap.xs),
        DownloadMenu(info: info, api: api, onRemoved: onRemoved),
      ],
    );
  }
}

class DownloadMenu extends StatelessWidget {
  const DownloadMenu({
    super.key,
    required this.info,
    required this.api,
    this.onRemoved,
    this.onOpenWindow,
    this.onStartNext,
  });

  final DownloadInfo info;
  final DownloadsApi api;
  final VoidCallback? onRemoved;
  final VoidCallback? onOpenWindow;

  /// Moves a waiting download to the front of the queue.
  final VoidCallback? onStartNext;

  @override
  Widget build(BuildContext context) => PopupMenuButton<VoidCallback>(
    tooltip: tr('More'),
    icon: const Icon(Icons.more_vert),
    onSelected: (run) => run(),
    itemBuilder: (_) => downloadMenuEntries(
      context,
      info,
      api,
      onRemoved: onRemoved,
      onOpenWindow: onOpenWindow,
      onStartNext: onStartNext,
    ),
  );
}

/// What can be done to [info]. With [quick], also what has a button next to
/// the menu in other places.
List<PopupMenuEntry<VoidCallback>> downloadMenuEntries(
  BuildContext context,
  DownloadInfo info,
  DownloadsApi api, {
  bool quick = false,
  VoidCallback? onRemoved,
  VoidCallback? onOpenWindow,
  VoidCallback? onStartNext,
}) {
  final phase = info.phase;
  final done = phase == Phase.completed;
  final hasFile = done && info.streams.isEmpty;
  PopupMenuItem<VoidCallback> entry(
    IconData icon,
    String label,
    VoidCallback run,
  ) => menuEntry(context, icon, label, run);
  VoidCallback call(Future<void> Function() run) =>
      () => guard(context, run);

  return [
    if (quick) ...[
      if (hasFile && canOpenFiles) ...[
        entry(Icons.open_in_new, tr('Open'), call(() => api.openFile(info.id))),
        entry(
          Icons.folder_open,
          tr('Show in folder'),
          call(() => api.showInFolder(info.id)),
        ),
      ],
      if (phase.canPause)
        entry(Icons.pause, tr('Pause'), call(() => api.pause(info.id))),
      if (phase.canStart)
        entry(
          Icons.play_arrow,
          phase == Phase.failed ? tr('Try again') : tr('Resume'),
          call(() => api.start(info.id)),
        ),
    ],
    if (onStartNext != null)
      entry(Icons.vertical_align_top, tr('Start next'), onStartNext),
    if (info.startsAt != null)
      entry(
        Icons.play_arrow,
        tr('Start now'),
        call(() => api.start(info.id, now: true)),
      ),
    if (onOpenWindow != null)
      entry(
        Icons.picture_in_picture_alt_outlined,
        tr('Open in its own window'),
        onOpenWindow,
      ),
    entry(Icons.link, tr('Copy address'), () {
      Clipboard.setData(ClipboardData(text: info.url));
      notify(context, tr('Address copied'));
    }),
    if (!done)
      entry(
        Icons.edit_outlined,
        tr('Change address…'),
        () => changeAddress(context, info, api),
      ),
    entry(
      Icons.refresh,
      done ? tr('Download again') : tr('Start over'),
      () => _restart(context, info, api),
    ),
    entry(Icons.close, tr('Remove from list'), () async {
      if (await confirmRemoval(context, api, [info])) onRemoved?.call();
    }),
    if (hasFile)
      entry(Icons.delete_outline, tr('Delete file'), () async {
        if (await confirmRemoval(context, api, [info], deleteFiles: true)) {
          onRemoved?.call();
        }
      }),
  ];
}

Future<void> _restart(
  BuildContext context,
  DownloadInfo info,
  DownloadsApi api,
) async {
  if (info.phase != Phase.completed &&
      info.downloadedBytes > 0 &&
      !await confirm(
        context,
        title: tr('Start over?'),
        message: tr('The {size} downloaded so far will be discarded.', {
          'size': formatBytes(info.downloadedBytes),
        }),
        action: tr('Start over'),
      )) {
    return;
  }
  if (context.mounted) await guard(context, () => api.restart(info.id));
}

/// Takes [infos] off the list, after asking when data would be lost. False
/// when the user changed their mind.
Future<bool> confirmRemoval(
  BuildContext context,
  DownloadsApi api,
  List<DownloadInfo> infos, {
  bool deleteFiles = false,
}) async {
  if (infos.isEmpty) return false;
  final files = deleteFiles
      ? infos.where((i) => i.phase == Phase.completed && i.streams.isEmpty)
      : const <DownloadInfo>[];
  final partial = infos
      .where((i) => i.phase != Phase.completed)
      .fold(0, (sum, i) => sum + i.downloadedBytes);
  if (files.isNotEmpty || partial > 0) {
    final many = infos.length > 1;
    final yes = await confirm(
      context,
      title: files.isNotEmpty
          ? (many
                ? tr('Delete {n} files?', {'n': files.length})
                : tr('Delete the file?'))
          : (many
                ? tr('Remove {n} downloads?', {'n': infos.length})
                : tr('Remove this download?')),
      message: [
        if (files.length > 1)
          tr('The files will be deleted from your disk.')
        else if (files.isNotEmpty)
          tr('{name} will be deleted from your disk.', {
            'name': files.first.filename,
          }),
        if (partial > 0)
          tr('The {size} downloaded so far will be deleted.', {
            'size': formatBytes(partial),
          }),
      ].join(' '),
      action: files.isNotEmpty ? tr('Delete') : tr('Remove'),
    );
    if (!yes) return false;
  }
  if (!context.mounted) return false;
  await guard(context, () async {
    for (final info in infos) {
      await api.remove(info.id, deleteFile: files.contains(info));
    }
  });
  return true;
}
