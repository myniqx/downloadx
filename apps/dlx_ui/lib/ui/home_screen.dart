import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/download_info.dart';
import '../models/download_item.dart';
import '../services/bridge_server.dart';
import '../services/mcp_service.dart';
import '../services/download_service.dart';
import '../services/downloads_api.dart';
import '../util/format.dart';
import 'settings_screen.dart';
import 'theme.dart';
import 'widgets/add_form.dart';
import 'widgets/basics.dart';
import 'widgets/charts.dart';
import 'widgets/download_view.dart';

enum _Filter {
  all('All', Icons.inbox_outlined),
  active('Active', Icons.downloading_outlined),
  paused('Paused', Icons.pause_circle_outline),
  completed('Completed', Icons.check_circle_outline),
  failed('Failed', Icons.error_outline);

  const _Filter(this.label, this.icon);
  final String label;
  final IconData icon;

  bool matches(Phase p) => switch (this) {
    all => true,
    active => p.canPause,
    paused => p == Phase.paused || p == Phase.idle || p == Phase.cancelled,
    completed => p == Phase.completed,
    failed => p == Phase.failed,
  };
}

/// The main window.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.service,
    this.bridge,
    this.mcp,
    this.onOpenWindow,
    this.onQuit,
    this.dialogRequests,
  });

  final DownloadService service;
  final BridgeServer? bridge;
  final McpService? mcp;

  /// Shows a download in a window of its own; null where there are none.
  final void Function(String id)? onOpenWindow;
  final VoidCallback? onQuit;

  /// Downloads to ask about here, when no window can be opened for them.
  final Stream<AddRequest>? dialogRequests;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  _Filter _filter = _Filter.all;
  bool _settings = false;
  String? _selected;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  DownloadService get _service => widget.service;

  @override
  void initState() {
    super.initState();
    widget.dialogRequests?.listen((request) {
      if (mounted) _add(request);
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _add([AddRequest? prefill]) => showAddDialog(
    context,
    _service,
    prefill: prefill,
    onAdded: (id) {
      setState(() => _settings = false);
      _open(id);
    },
  );

  void _open(String id) {
    if (MediaQuery.sizeOf(context).width >= 1000) {
      setState(() => _selected = _selected == id ? null : id);
      return;
    }
    final item = _service.item(id);
    if (item == null) return;
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (page) => Scaffold(
          backgroundColor: page.colors.panel,
          body: SafeArea(
            child: DownloadView(
              item: item,
              api: _service,
              header: IconButton(
                tooltip: 'Back',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(page),
              ),
              onRemoved: () => Navigator.pop(page),
              onOpenStream: (id) {
                Navigator.pop(page);
                _open(id);
              },
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final sidebar = width >= 720;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): _add,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
          setState(() => _settings = false);
          _searchFocus.requestFocus();
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: SafeArea(
            child: ListenableBuilder(
              listenable: _service,
              builder: (context, _) {
                final selected = _selected == null
                    ? null
                    : _service.item(_selected!);
                final content = _settings
                    ? SettingsScreen(
                        service: _service,
                        bridge: widget.bridge,
                        mcp: widget.mcp,
                        onQuit: widget.onQuit,
                        onBack: sidebar
                            ? null
                            : () => setState(() => _settings = false),
                      )
                    : _list(sidebar);
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (sidebar) _sidebar(),
                    Expanded(child: content),
                    if (!_settings && selected != null && width >= 1000)
                      Container(
                        width: 400,
                        decoration: BoxDecoration(
                          color: context.colors.panel,
                          border: Border(
                            left: BorderSide(color: context.colors.line),
                          ),
                        ),
                        child: DownloadView(
                          item: selected,
                          api: _service,
                          onOpenStream: _open,
                          header: Row(
                            children: [
                              if (widget.onOpenWindow != null)
                                IconButton(
                                  tooltip: 'Open in its own window',
                                  icon: const Icon(
                                    Icons.picture_in_picture_alt_outlined,
                                  ),
                                  onPressed: () =>
                                      widget.onOpenWindow!(selected.id),
                                ),
                              IconButton(
                                tooltip: 'Close',
                                icon: const Icon(Icons.close),
                                onPressed: () =>
                                    setState(() => _selected = null),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _sidebar() {
    final colors = context.colors;
    return Container(
      width: 208,
      decoration: BoxDecoration(
        color: colors.panel,
        border: Border(right: BorderSide(color: colors.line)),
      ),
      padding: const EdgeInsets.all(Gap.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, Gap.xs, 0, Gap.l),
            child: Row(
              children: [
                Image.asset('assets/tray.png', width: 24, height: 24),
                const SizedBox(width: Gap.s),
                const Text('dlx', style: TextSizes.title),
              ],
            ),
          ),
          for (final f in _Filter.values)
            _NavItem(
              icon: f.icon,
              label: f.label,
              count: _service.count(f.matches),
              selected: !_settings && _filter == f,
              onTap: () => setState(() {
                _filter = f;
                _settings = false;
              }),
            ),
          const Spacer(),
          ValueListenableBuilder(
            valueListenable: _service.ticker,
            builder: (context, _, _) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.s),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SpeedChart(
                    history: _service.totalHistory,
                    limit: _service.settings.speedLimit,
                    height: 44,
                    labels: false,
                  ),
                  const SizedBox(height: Gap.s),
                  Text(
                    formatSpeed(_service.totalSpeed),
                    style: TextSizes.number.copyWith(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          _SpeedLimitButton(service: _service),
          const Divider(height: Gap.l),
          _NavItem(
            icon: Icons.settings_outlined,
            label: 'Settings',
            selected: _settings,
            onTap: () => setState(() => _settings = true),
          ),
        ],
      ),
    );
  }

  Widget _list(bool sidebar) {
    final query = _search.text.trim().toLowerCase();
    final items = [
      for (final item in _service.items)
        if (_filter.matches(item.info.phase) &&
            (query.isEmpty ||
                item.info.filename.toLowerCase().contains(query) ||
                item.info.url.toLowerCase().contains(query)))
          item,
    ];
    final canPause = _service.count((p) => p.canPause) > 0;
    final canStart = _service.count((p) => p.canStart) > 0;
    final hasCompleted = _service.count((p) => p == Phase.completed) > 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(Gap.m),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  focusNode: _searchFocus,
                  style: TextSizes.body,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: 'Search by name or address',
                    fillColor: context.colors.panel,
                    prefixIcon: const Icon(Icons.search, size: 18),
                    suffixIcon: query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close, size: 16),
                            onPressed: () => setState(_search.clear),
                          ),
                  ),
                ),
              ),
              const SizedBox(width: Gap.s),
              IconButton(
                tooltip: 'Resume all',
                onPressed: canStart
                    ? () => guard(context, _service.startAll)
                    : null,
                icon: const Icon(Icons.play_arrow),
              ),
              IconButton(
                tooltip: 'Pause all',
                onPressed: canPause ? _service.pauseAll : null,
                icon: const Icon(Icons.pause),
              ),
              IconButton(
                tooltip: 'Clear completed from the list',
                onPressed: hasCompleted
                    ? () => guard(context, _service.clearCompleted)
                    : null,
                icon: const Icon(Icons.playlist_remove),
              ),
              if (!sidebar)
                IconButton(
                  tooltip: 'Settings',
                  onPressed: () => setState(() => _settings = true),
                  icon: const Icon(Icons.settings_outlined),
                ),
              const SizedBox(width: Gap.s),
              FilledButton.icon(
                onPressed: _add,
                icon: const Icon(Icons.add, size: 18),
                label: Text(sidebar ? 'New download' : 'New'),
              ),
            ],
          ),
        ),
        if (!sidebar)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.s),
            child: Row(
              children: [
                for (final f in _Filter.values)
                  Padding(
                    padding: const EdgeInsets.only(right: Gap.s),
                    child: ChoiceChip(
                      label: Text('${f.label} ${_service.count(f.matches)}'),
                      selected: _filter == f,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _filter = f),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: items.isEmpty
              ? _empty(query)
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.l),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: Gap.s),
                  itemBuilder: (context, i) => DownloadRow(
                    key: ValueKey(items[i].id),
                    item: items[i],
                    api: _service,
                    selected: items[i].id == _selected,
                    onTap: () => _open(items[i].id),
                    onOpenWindow: widget.onOpenWindow == null
                        ? null
                        : () => widget.onOpenWindow!(items[i].id),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _empty(String query) {
    if (query.isNotEmpty) {
      return const EmptyState(
        icon: Icons.search_off,
        title: 'Nothing matches your search',
      );
    }
    if (_filter != _Filter.all) {
      return EmptyState(
        icon: _filter.icon,
        title: 'No ${_filter.label.toLowerCase()} downloads',
      );
    }
    return const EmptyState(
      icon: Icons.download_outlined,
      title: 'No downloads yet',
      hint:
          'Press Ctrl+N to add an address, or right-click a link in your '
          'browser and choose "Download with dlx".',
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.count,
  });

  final IconData icon;
  final String label;
  final int? count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final color = selected ? colors.text : colors.muted;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: selected ? colors.raised : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.s, vertical: 9),
            child: Row(
              children: [
                Icon(icon, size: 18, color: selected ? colors.accent : color),
                const SizedBox(width: Gap.m),
                Expanded(
                  child: Text(
                    label,
                    style: TextSizes.body.copyWith(
                      color: color,
                      fontWeight: selected ? FontWeight.w600 : null,
                    ),
                  ),
                ),
                if ((count ?? 0) > 0)
                  Text(
                    '$count',
                    style: TextSizes.number.copyWith(
                      fontSize: 12,
                      color: colors.muted,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SpeedLimitButton extends StatelessWidget {
  const _SpeedLimitButton({required this.service});
  final DownloadService service;

  static const _choices = [0, 512 << 10, 1 << 20, 2 << 20, 5 << 20, 10 << 20];

  @override
  Widget build(BuildContext context) {
    final limit = service.settings.speedLimit;
    String label(int v) => v == 0 ? 'No limit' : '${editBytes(v)}/s';
    return PopupMenuButton<int>(
      tooltip: 'Limit the total speed',
      onSelected: (v) =>
          guard(context, () => service.updateSettings({'speedLimit': v})),
      itemBuilder: (_) => [
        for (final v in {..._choices, limit}.toList()..sort())
          CheckedPopupMenuItem(
            value: v,
            checked: v == limit,
            height: 38,
            child: Text(label(v)),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.all(Gap.s),
        child: Row(
          children: [
            Expanded(
              child: Text(
                limit == 0 ? 'No speed limit' : 'Limit ${label(limit)}',
                style: TextSizes.small.copyWith(
                  color: limit == 0
                      ? context.colors.muted
                      : context.colors.warn,
                ),
              ),
            ),
            Icon(Icons.expand_more, size: 16, color: context.colors.muted),
          ],
        ),
      ),
    );
  }
}

/// One line of the list.
class DownloadRow extends StatelessWidget {
  const DownloadRow({
    super.key,
    required this.item,
    required this.api,
    required this.selected,
    required this.onTap,
    this.onOpenWindow,
  });

  final DownloadItem item;
  final DownloadsApi api;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onOpenWindow;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Material(
      color: colors.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(cornerRadius),
        side: BorderSide(color: selected ? colors.accent : colors.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        // Lighter than the track of the progress bar.
        hoverColor: colors.raised.withValues(alpha: 0.4),
        focusColor: colors.raised.withValues(alpha: 0.4),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Gap.m, Gap.m, Gap.xs, Gap.m),
          child: ListenableBuilder(
            listenable: item,
            builder: (context, _) => _content(context, item.info),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, DownloadInfo info) {
    final colors = context.colors;
    final phase = info.phase;
    final done = phase == Phase.completed;
    final playlist = info.streams.isNotEmpty;
    final status = switch (phase) {
      _ when playlist => 'Choose a quality',
      Phase.downloading => [
        formatSpeed(info.speed),
        if (info.etaMs != null) '${formatDuration(info.etaMs!)} left',
      ].join(' · '),
      Phase.failed => info.error ?? phase.label,
      _ => phase.label,
    };
    return Row(
      children: [
        FileIcon(info: info),
        const SizedBox(width: Gap.m),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      info.filename,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextSizes.body.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: Gap.m),
                  if (!done)
                    Text(
                      formatPercent(info.progress),
                      style: TextSizes.number.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                ],
              ),
              if (!done) ...[
                const SizedBox(height: 7),
                DownloadBar(info: info),
              ],
              const SizedBox(height: 6),
              Row(
                children: [
                  Text(
                    amountText(info),
                    style: TextSizes.number.copyWith(
                      fontSize: 12,
                      color: colors.muted,
                    ),
                  ),
                  const SizedBox(width: Gap.m),
                  Expanded(
                    child: Text(
                      status,
                      maxLines: 1,
                      textAlign: TextAlign.end,
                      overflow: TextOverflow.ellipsis,
                      style: TextSizes.number.copyWith(
                        fontSize: 12,
                        color: phase == Phase.downloading
                            ? colors.muted
                            : colors.phase(phase),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(width: Gap.s),
        if (phase.canPause)
          IconButton(
            tooltip: 'Pause',
            icon: const Icon(Icons.pause),
            onPressed: () => guard(context, () => api.pause(info.id)),
          )
        else if (!done)
          IconButton(
            tooltip: phase == Phase.failed ? 'Try again' : 'Resume',
            icon: const Icon(Icons.play_arrow),
            onPressed: () => guard(context, () => api.start(info.id)),
          )
        else if (!playlist)
          IconButton(
            tooltip: 'Show in folder',
            icon: const Icon(Icons.folder_open),
            onPressed: () => guard(context, () => api.showInFolder(info.id)),
          ),
        DownloadMenu(info: info, api: api, onOpenWindow: onOpenWindow),
      ],
    );
  }
}
