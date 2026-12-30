import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/download_info.dart';
import '../../models/download_item.dart';
import '../../services/downloads_api.dart';
import '../../services/file_actions.dart';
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
              tabs: const [
                Tab(height: 36, text: 'Progress'),
                Tab(height: 36, text: 'Options'),
                Tab(height: 36, text: 'Log'),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  info.streams.isEmpty
                      ? _ProgressTab(item: item)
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

  static final _types = {
    Icons.movie_outlined: 'mp4 mkv avi mov webm flv wmv m4v ts m3u8',
    Icons.music_note_outlined: 'mp3 flac aac wav ogg opus m4a',
    Icons.image_outlined: 'jpg jpeg png gif webp svg avif bmp',
    Icons.folder_zip_outlined: 'zip gz tar rar 7z bz2 xz zst',
    Icons.album_outlined: 'iso dmg img',
    Icons.apps_outlined: 'exe msi deb rpm apk pkg appimage',
    Icons.description_outlined: 'pdf epub mobi djvu doc docx txt md',
  };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final type = info.filename.split('.').last.toLowerCase();
    final icon = info.isHls
        ? Icons.movie_outlined
        : _types.entries
                  .where((e) => e.value.split(' ').contains(type))
                  .firstOrNull
                  ?.key ??
              Icons.insert_drive_file_outlined;
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: colors.raised,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(icon, size: 19, color: colors.muted),
    );
  }
}

/// "12.4 MB of 60.0 MB", or segments for a stream.
String amountText(DownloadInfo info) {
  if (info.streams.isNotEmpty) return '${info.streams.length} qualities';
  final done = formatBytes(info.downloadedBytes);
  if (info.isHls) {
    // Unknown before the playlist is read and after a restart of the app.
    final segments = info.segmentsTotal;
    return segments == null || info.phase == Phase.completed
        ? done
        : '${info.segmentsDone ?? 0} of $segments segments · $done';
  }
  final total = info.totalBytes;
  if (total == null) return done;
  return info.phase == Phase.completed
      ? formatBytes(total)
      : '$done of ${formatBytes(total)}';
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
      Text('Choose a quality', style: TextSizes.heading),
      const SizedBox(height: Gap.xs),
      Text(
        'This address offers the same video in several versions. '
        'Each one is a download of its own.',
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
                child: const Text('Download'),
              ),
            ],
          ),
        ),
      const SizedBox(height: Gap.l),
      _Fact('Address', info.url, copy: true),
    ],
  );
}

class _ProgressTab extends StatelessWidget {
  const _ProgressTab({required this.item});
  final DownloadItem item;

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
          _Notice(
            icon: Icons.error_outline,
            color: colors.bad,
            text: info.error!,
          ),
        ],
        const SizedBox(height: Gap.l),
        Row(
          children: [
            _Stat(
              'Speed',
              info.phase == Phase.downloading ? formatSpeed(info.speed) : '—',
            ),
            _Stat(
              'Time left',
              info.etaMs == null ? '—' : formatDuration(info.etaMs!),
            ),
            _Stat('Elapsed', formatDuration(info.elapsedMs)),
          ],
        ),
        if (info.phase != Phase.completed) ...[
          const SizedBox(height: Gap.l),
          SpeedChart(
            history: item.speedHistory,
            limit: info.config['speedLimit'] as int? ?? 0,
          ),
          const SizedBox(height: Gap.l),
          Text('Connections (${info.activeChunks})', style: TextSizes.heading),
          const SizedBox(height: Gap.s),
          ConnectionList(info: info),
        ],
        const SizedBox(height: Gap.l),
        _Fact('Address', info.url, copy: true),
        _Fact('Folder', '${info.config['targetPath']}', copy: true),
        if (info.contentType != null) _Fact('Type', info.contentType!),
        if (info.acceptsRanges != null)
          _Fact('Can be resumed', info.acceptsRanges! ? 'Yes' : 'No'),
        _Fact('Added', _time(info.addedAt)),
        if (info.completedAt != null)
          _Fact('Finished', _time(info.completedAt!)),
        if (info.description != null) _Fact('Note', info.description!),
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
              message: 'Copy',
              child: InkWell(
                borderRadius: BorderRadius.circular(4),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: value));
                  notify(context, '$label copied');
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
              ? 'This download is finished. Changes apply if you download it again.'
              : 'Changes take effect right away, also while downloading.',
          style: TextSizes.small.copyWith(color: colors.muted),
        ),
        if (!done) ...[
          const SizedBox(height: Gap.m),
          Text('File name', style: TextSizes.body),
          const SizedBox(height: Gap.s),
          CommitField(
            label: 'File name',
            value: info.filename,
            parse: (s) => s.trim().isEmpty ? null : s.trim(),
            expected: 'Enter a name',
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
        Text('Note', style: TextSizes.body),
        const SizedBox(height: Gap.s),
        CommitField(
          label: 'Note',
          value: info.description ?? '',
          maxLines: 3,
          parse: (s) => s,
          onCommit: (v) =>
              set('description', '$v'.trim().isEmpty ? null : '$v'.trim()),
        ),
        const SizedBox(height: Gap.l),
        Text('Your own data', style: TextSizes.body),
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
              ? const EmptyState(
                  icon: Icons.notes_outlined,
                  title: 'Nothing logged yet',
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
              label: const Text('Copy report'),
              onPressed: () => guard(context, () async {
                final report = await widget.api.report(widget.item.id);
                await Clipboard.setData(
                  ClipboardData(
                    text:
                        '$report\n\n${[for (final l in _lines) '${_clock(l.timestamp)} ${l.level.name}: ${l.message}'].join('\n')}',
                  ),
                );
                if (context.mounted) notify(context, 'Report copied');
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
                        label: const Text('Open'),
                      )
                    : FilledButton.icon(
                        onPressed: () => guard(context, () => api.restart(id)),
                        icon: const Icon(Icons.refresh, size: 17),
                        label: Text(playlist ? 'Look again' : 'Download again'),
                      ))
              : phase.canPause
              ? FilledButton.icon(
                  onPressed: () => guard(context, () => api.pause(id)),
                  icon: const Icon(Icons.pause, size: 17),
                  label: const Text('Pause'),
                )
              : FilledButton.icon(
                  onPressed: () => guard(context, () => api.start(id)),
                  icon: const Icon(Icons.play_arrow, size: 17),
                  label: Text(switch (phase) {
                    Phase.failed => 'Try again',
                    Phase.idle => 'Start',
                    _ => 'Resume',
                  }),
                ),
        ),
        if (phase == Phase.completed && canOpenFiles && !playlist) ...[
          const SizedBox(width: Gap.s),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => guard(context, () => api.showInFolder(id)),
              icon: const Icon(Icons.folder_open, size: 17),
              label: const Text('Show in folder'),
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
  });

  final DownloadInfo info;
  final DownloadsApi api;
  final VoidCallback? onRemoved;
  final VoidCallback? onOpenWindow;

  @override
  Widget build(BuildContext context) {
    final done = info.phase == Phase.completed;
    PopupMenuItem<VoidCallback> entry(
      IconData icon,
      String label,
      VoidCallback run,
    ) => PopupMenuItem(
      value: run,
      height: 38,
      child: Row(
        children: [
          Icon(icon, size: 17, color: context.colors.muted),
          const SizedBox(width: Gap.m),
          Text(label),
        ],
      ),
    );
    return PopupMenuButton<VoidCallback>(
      tooltip: 'More',
      icon: const Icon(Icons.more_vert),
      onSelected: (run) => run(),
      itemBuilder: (_) => [
        if (onOpenWindow != null)
          entry(
            Icons.picture_in_picture_alt_outlined,
            'Open in its own window',
            onOpenWindow!,
          ),
        entry(Icons.link, 'Copy address', () {
          Clipboard.setData(ClipboardData(text: info.url));
          notify(context, 'Address copied');
        }),
        entry(
          Icons.refresh,
          done ? 'Download again' : 'Start over',
          () => _restart(context),
        ),
        entry(Icons.close, 'Remove from list', () => _remove(context)),
        if (done && info.streams.isEmpty)
          entry(
            Icons.delete_outline,
            'Delete file',
            () => _remove(context, deleteFile: true),
          ),
      ],
    );
  }

  Future<void> _restart(BuildContext context) async {
    if (info.phase != Phase.completed &&
        info.downloadedBytes > 0 &&
        !await confirm(
          context,
          title: 'Start over?',
          message:
              'The ${formatBytes(info.downloadedBytes)} downloaded so far will be discarded.',
          action: 'Start over',
        )) {
      return;
    }
    if (context.mounted) await guard(context, () => api.restart(info.id));
  }

  Future<void> _remove(BuildContext context, {bool deleteFile = false}) async {
    final losesData = info.phase != Phase.completed && info.downloadedBytes > 0;
    if ((deleteFile || losesData) &&
        !await confirm(
          context,
          title: deleteFile ? 'Delete the file?' : 'Remove this download?',
          message: deleteFile
              ? '${info.filename} will be deleted from your disk.'
              : 'The ${formatBytes(info.downloadedBytes)} downloaded so far will be deleted.',
          action: deleteFile ? 'Delete' : 'Remove',
        )) {
      return;
    }
    if (!context.mounted) return;
    await guard(context, () => api.remove(info.id, deleteFile: deleteFile));
    onRemoved?.call();
  }
}
