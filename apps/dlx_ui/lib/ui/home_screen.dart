import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../models/download_info.dart';
import '../models/download_item.dart';
import '../models/settings.dart';
import '../services/bridge_server.dart';
import '../services/download_service.dart';
import '../services/downloads_api.dart';
import '../services/file_actions.dart';
import '../services/link_drop.dart';
import '../services/mcp_service.dart';
import '../services/system_links.dart';
import '../util/format.dart';
import 'settings_screen.dart';
import 'theme.dart';
import 'welcome_dialog.dart';
import 'widgets/add_form.dart';
import 'widgets/basics.dart';
import 'widgets/charts.dart';
import 'widgets/download_row.dart';
import 'widgets/download_view.dart';
import 'widgets/sidebar.dart';

enum _Filter {
  all('All', Icons.inbox_outlined),
  active('Active', Icons.downloading_outlined),
  paused('Paused', Icons.pause_circle_outline),
  completed('Completed', Icons.check_circle_outline),
  failed('Failed', Icons.error_outline);

  const _Filter(this._label, this.icon);
  final String _label;
  String get label => tr(_label);
  final IconData icon;

  String get emptyText => switch (this) {
    all => tr('No downloads yet'),
    active => tr('No active downloads'),
    paused => tr('No paused downloads'),
    completed => tr('No completed downloads'),
    failed => tr('No failed downloads'),
  };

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
    this.startAtLogin,
    this.drop,
    this.onOpenWindow,
    this.onQuit,
    this.dialogRequests,
    this.showRequests,
  });

  final DownloadService service;
  final BridgeServer? bridge;
  final McpService? mcp;
  final StartAtLogin? startAtLogin;
  final LinkDrop? drop;

  /// Shows a download in a window of its own; null where there are none.
  final void Function(String id)? onOpenWindow;
  final VoidCallback? onQuit;

  /// Downloads to ask about here: dropped, shared, or when no window can be
  /// opened for them.
  final Stream<AddRequest>? dialogRequests;

  /// Ids of downloads to show, for example from a notification.
  final Stream<String>? showRequests;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  _Filter _filter = _Filter.all;
  bool _settings = false;

  /// The download in the side panel.
  String? _opened;

  /// What the keys and the selection bar act on.
  final Set<String> _selected = {};

  /// Where the arrow keys are, and where a selection with Shift began.
  String? _cursor;
  String? _anchor;

  /// Taps select instead of opening; for touch screens, after a long press.
  bool _picking = false;

  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _listFocus = FocusNode(debugLabel: 'downloads');
  final _scroll = ScrollController();
  final List<StreamSubscription<Object?>> _subscriptions = [];

  DownloadService get _service => widget.service;
  bool get _hasPanel => MediaQuery.sizeOf(context).width >= 1000;
  bool get _selecting => _picking || _selected.length > 1;

  @override
  void initState() {
    super.initState();
    _subscriptions.addAll([
      ?widget.dialogRequests?.listen((request) {
        if (mounted) _add(request);
      }),
      ?widget.showRequests?.listen((id) {
        if (mounted) _show(id);
      }),
    ]);
    if (!_service.settings.welcomed) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _welcome());
    }
  }

  @override
  void dispose() {
    for (final s in _subscriptions) {
      s.cancel();
    }
    _search.dispose();
    _searchFocus.dispose();
    _listFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _welcome() async {
    if (!mounted) return;
    await showWelcomeDialog(
      context,
      _service,
      bridge: widget.bridge,
      startAtLogin: widget.startAtLogin,
    );
    await _service.updateSettings({'welcomed': true});
  }

  void _add([AddRequest? prefill]) =>
      showAddDialog(context, _service, prefill: prefill, onAdded: _show);

  /// Selects and opens a download, wherever the user is in the app.
  void _show(String id) {
    if (_service.item(id) == null) return;
    setState(() {
      _settings = false;
      _filter = _Filter.all;
      _search.clear();
      _selectOnly(id);
      _opened = _hasPanel ? id : _opened;
    });
    if (!_hasPanel) _openPage(id);
  }

  void _openPage(String id) {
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
                tooltip: tr('Back'),
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(page),
              ),
              onRemoved: () => Navigator.pop(page),
              onOpenStream: (id) {
                Navigator.pop(page);
                _show(id);
              },
            ),
          ),
        ),
      ),
    );
  }

  // -- Selection --------------------------------------------------------------

  void _selectOnly(String id) {
    _selected
      ..clear()
      ..add(id);
    _cursor = _anchor = id;
    _picking = false;
  }

  void _clearSelection() => setState(() {
    _selected.clear();
    _cursor = _anchor = null;
    _picking = false;
  });

  void _toggle(String id) => setState(() {
    _selected.contains(id) ? _selected.remove(id) : _selected.add(id);
    _cursor = _anchor = id;
    if (_selected.isEmpty) _picking = false;
  });

  /// Selects from where the selection began up to [id].
  void _extendTo(String id) {
    final ids = [for (final item in _visible()) item.id];
    final from = ids.indexOf(_anchor ?? id);
    final to = ids.indexOf(id);
    if (from < 0 || to < 0) return _toggle(id);
    setState(() {
      _selected
        ..clear()
        ..addAll(
          from <= to ? ids.sublist(from, to + 1) : ids.sublist(to, from + 1),
        );
      _cursor = id;
    });
  }

  void _tap(String id) {
    _listFocus.requestFocus();
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed) return _extendTo(id);
    if (keys.isControlPressed || keys.isMetaPressed || _picking) {
      return _toggle(id);
    }
    if (!_hasPanel) {
      setState(() => _selectOnly(id));
      return _openPage(id);
    }
    setState(() {
      // A second click closes the panel again.
      _opened = _opened == id && _selected.length == 1 ? null : id;
      _selectOnly(id);
    });
  }

  void _moveCursor(int step, {bool extend = false}) {
    final ids = [for (final item in _visible()) item.id];
    if (ids.isEmpty) return;
    final at = ids.indexOf(_cursor ?? '');
    final next = at < 0
        ? (step > 0 ? 0 : ids.length - 1)
        : (at + step).clamp(0, ids.length - 1);
    if (extend) {
      _extendTo(ids[next]);
    } else {
      setState(() {
        _selectOnly(ids[next]);
        if (_opened != null && _hasPanel) _opened = ids[next];
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(next));
  }

  final _rowKeys = <String, GlobalKey>{};

  void _reveal(int index) {
    final row = _rowKeys[_cursor]?.currentContext;
    if (row != null && row.mounted) {
      Scrollable.ensureVisible(
        row,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
      Scrollable.ensureVisible(
        row,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    } else if (_scroll.hasClients) {
      // Not built yet, because it is far away: rows are about equally high.
      final position = _scroll.position;
      _scroll.jumpTo(
        (position.maxScrollExtent * index / _visible().length).clamp(
          0,
          position.maxScrollExtent,
        ),
      );
    }
  }

  List<DownloadInfo> get _chosen => [
    for (final item in _visible())
      if (_selected.contains(item.id)) item.info,
  ];

  Future<void> _each(
    Iterable<DownloadInfo> infos,
    Future<void> Function(String id) run,
  ) => guard(context, () async {
    for (final info in infos.toList()) {
      if (_service.item(info.id) != null) await run(info.id);
    }
  });

  void _pauseOrResume() {
    final chosen = _chosen;
    final running = chosen.where((i) => i.phase.canPause);
    running.isNotEmpty ? _each(running, _service.pause) : _resume(chosen);
  }

  // Oldest first, the order they were added in.
  Future<void> _resume(List<DownloadInfo> infos) => _each(
    infos.where((i) => i.phase.canStart).toList()
      ..sort((a, b) => a.addedAt.compareTo(b.addedAt)),
    _service.start,
  );

  void _openChosen() {
    final chosen = _chosen;
    if (chosen.length != 1) return;
    final info = chosen.single;
    if (info.phase == Phase.completed && info.streams.isEmpty && canOpenFiles) {
      guard(context, () => _service.openFile(info.id));
    } else {
      _show(info.id);
    }
  }

  Future<void> _removeChosen({bool deleteFiles = false}) async {
    final removed = await confirmRemoval(
      context,
      _service,
      _chosen,
      deleteFiles: deleteFiles,
    );
    if (removed && mounted) _clearSelection();
  }

  Future<void> _menu(DownloadItem item, Offset position) async {
    _listFocus.requestFocus();
    if (!_selected.contains(item.id)) setState(() => _selectOnly(item.id));
    final area = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final run = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromSize(position & Size.zero, area.size),
      items: _selected.length > 1
          ? _groupEntries()
          : downloadMenuEntries(
              context,
              item.info,
              _service,
              quick: true,
              onOpenWindow: widget.onOpenWindow == null
                  ? null
                  : () => widget.onOpenWindow!(item.id),
              onStartNext: _startNext(item.info),
            ),
    );
    run?.call();
  }

  /// Puts a waiting download at the front of the queue.
  VoidCallback? _startNext(DownloadInfo info) =>
      info.phase == Phase.queued && _service.waiting.firstOrNull != info.id
      ? () => guard(context, () async => _service.moveInQueue(info.id, 0))
      : null;

  List<PopupMenuEntry<VoidCallback>> _groupEntries() {
    final chosen = _chosen;
    return [
      if (chosen.any((i) => i.phase.canStart))
        menuEntry(
          context,
          Icons.play_arrow,
          tr('Resume'),
          () => _resume(chosen),
        ),
      if (chosen.any((i) => i.phase.canPause))
        menuEntry(
          context,
          Icons.pause,
          tr('Pause'),
          () => _each(chosen.where((i) => i.phase.canPause), _service.pause),
        ),
      menuEntry(context, Icons.link, tr('Copy addresses'), () {
        Clipboard.setData(
          ClipboardData(text: [for (final i in chosen) i.url].join('\n')),
        );
        notify(context, tr('Addresses copied'));
      }),
      menuEntry(context, Icons.close, tr('Remove from list'), _removeChosen),
      if (chosen.any((i) => i.phase == Phase.completed && i.streams.isEmpty))
        menuEntry(
          context,
          Icons.delete_outline,
          tr('Delete files'),
          () => _removeChosen(deleteFiles: true),
        ),
    ];
  }

  // -- Layout -----------------------------------------------------------------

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
      child: Scaffold(
        body: SafeArea(
          child: _dropArea(
            ListenableBuilder(
              listenable: _service,
              builder: (context, _) {
                _selected.removeWhere((id) => _service.item(id) == null);
                final opened = _opened == null ? null : _service.item(_opened!);
                final content = _settings
                    ? SettingsScreen(
                        service: _service,
                        bridge: widget.bridge,
                        mcp: widget.mcp,
                        startAtLogin: widget.startAtLogin,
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
                    if (!_settings && opened != null && width >= 1000)
                      _panel(opened),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _dropArea(Widget child) {
    final drop = widget.drop;
    if (drop == null) return child;
    return Stack(
      children: [
        child,
        ValueListenableBuilder(
          valueListenable: drop.hovering,
          builder: (context, hovering, _) => hovering
              ? Positioned.fill(
                  child: Container(
                    margin: const EdgeInsets.all(Gap.s),
                    decoration: BoxDecoration(
                      color: context.colors.panel.withValues(alpha: 0.94),
                      borderRadius: BorderRadius.circular(cornerRadius),
                      border: Border.all(
                        color: context.colors.accent,
                        width: 2,
                      ),
                    ),
                    child: EmptyState(
                      icon: Icons.add_link,
                      title: tr('Drop links here to download them'),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _panel(DownloadItem opened) => Container(
    width: 400,
    decoration: BoxDecoration(
      color: context.colors.panel,
      border: Border(left: BorderSide(color: context.colors.line)),
    ),
    child: DownloadView(
      item: opened,
      api: _service,
      onOpenStream: _show,
      header: Row(
        children: [
          if (widget.onOpenWindow != null)
            IconButton(
              tooltip: tr('Open in its own window'),
              icon: const Icon(Icons.picture_in_picture_alt_outlined),
              onPressed: () => widget.onOpenWindow!(opened.id),
            ),
          IconButton(
            tooltip: tr('Close'),
            icon: const Icon(Icons.close),
            onPressed: () => setState(() => _opened = null),
          ),
        ],
      ),
    ),
  );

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
            NavItem(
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
                    limit: _service.speedLimit,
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
          SpeedLimitButton(service: _service),
          const Divider(height: Gap.l),
          NavItem(
            icon: Icons.settings_outlined,
            label: tr('Settings'),
            selected: _settings,
            onTap: () => setState(() => _settings = true),
          ),
        ],
      ),
    );
  }

  List<DownloadItem> _visible() {
    final query = _search.text.trim().toLowerCase();
    return sortDownloads(
      [
        for (final item in _service.items)
          if (_filter.matches(item.info.phase) &&
              (query.isEmpty ||
                  item.info.filename.toLowerCase().contains(query) ||
                  item.info.url.toLowerCase().contains(query)))
            item,
      ],
      _service.settings.listSort,
      reversed: _service.settings.listReversed,
      waiting: _service.waiting,
    );
  }

  Widget _list(bool sidebar) {
    final items = _visible();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(Gap.m),
          child: _selecting ? _selectionBar() : _toolbar(sidebar),
        ),
        if (!sidebar) _filterChips(),
        Expanded(child: items.isEmpty ? _empty() : _keys(_rows(items))),
      ],
    );
  }

  Widget _toolbar(bool sidebar) {
    final canPause = _service.count((p) => p.canPause) > 0;
    final canStart = _service.count((p) => p.canStart) > 0;
    final hasCompleted = _service.count((p) => p == Phase.completed) > 0;
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _search,
            focusNode: _searchFocus,
            style: TextSizes.body,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: tr('Search by name or address'),
              fillColor: context.colors.panel,
              prefixIcon: const Icon(Icons.search, size: 18),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: tr('Clear search'),
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () => setState(_search.clear),
                    ),
            ),
          ),
        ),
        const SizedBox(width: Gap.s),
        _sortButton(),
        if (sidebar) ...[
          IconButton(
            tooltip: tr('Resume all'),
            onPressed: canStart
                ? () => guard(context, _service.startAll)
                : null,
            icon: const Icon(Icons.play_arrow),
          ),
          IconButton(
            tooltip: tr('Pause all'),
            onPressed: canPause ? _service.pauseAll : null,
            icon: const Icon(Icons.pause),
          ),
          IconButton(
            tooltip: tr('Clear completed from the list'),
            onPressed: hasCompleted
                ? () => guard(context, _service.clearCompleted)
                : null,
            icon: const Icon(Icons.playlist_remove),
          ),
        ] else
          PopupMenuButton<VoidCallback>(
            tooltip: tr('More'),
            icon: const Icon(Icons.more_vert),
            onSelected: (run) => run(),
            itemBuilder: (_) => [
              if (canStart)
                menuEntry(
                  context,
                  Icons.play_arrow,
                  tr('Resume all'),
                  () => guard(context, _service.startAll),
                ),
              if (canPause)
                menuEntry(
                  context,
                  Icons.pause,
                  tr('Pause all'),
                  _service.pauseAll,
                ),
              if (hasCompleted)
                menuEntry(
                  context,
                  Icons.playlist_remove,
                  tr('Clear completed from the list'),
                  () => guard(context, _service.clearCompleted),
                ),
              menuEntry(
                context,
                Icons.settings_outlined,
                tr('Settings'),
                () => setState(() => _settings = true),
              ),
            ],
          ),
        const SizedBox(width: Gap.s),
        FilledButton.icon(
          onPressed: _add,
          icon: const Icon(Icons.add, size: 18),
          label: Text(sidebar ? tr('New download') : tr('New')),
        ),
      ],
    );
  }

  Widget _sortButton() {
    final settings = _service.settings;
    void set(Map<String, Object?> changes) =>
        guard(context, () => _service.updateSettings(changes));
    return PopupMenuButton<VoidCallback>(
      tooltip: tr('Sort'),
      icon: const Icon(Icons.sort),
      onSelected: (run) => run(),
      itemBuilder: (_) => [
        for (final (sort, label) in [
          (ListSort.added, tr('Date added')),
          (ListSort.name, tr('Name')),
          (ListSort.size, tr('Size')),
          (ListSort.state, tr('State')),
          (ListSort.queue, tr('Queue order')),
        ])
          CheckedPopupMenuItem(
            value: () => set({'listSort': sort.name, 'listReversed': false}),
            checked: settings.listSort == sort,
            height: 38,
            child: Text(label),
          ),
        if (settings.listSort != ListSort.queue) ...[
          const PopupMenuDivider(),
          CheckedPopupMenuItem(
            value: () => set({'listReversed': !settings.listReversed}),
            checked: settings.listReversed,
            height: 38,
            child: Text(tr('Reverse order')),
          ),
        ],
      ],
    );
  }

  /// Takes the place of the toolbar while several downloads are selected.
  Widget _selectionBar() {
    final chosen = _chosen;
    return SizedBox(
      height: 40,
      child: Row(
        children: [
          IconButton(
            tooltip: tr('Clear selection'),
            icon: const Icon(Icons.close),
            onPressed: _clearSelection,
          ),
          const SizedBox(width: Gap.s),
          Expanded(
            child: Text(
              tr('{n} selected', {'n': _selected.length}),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextSizes.heading,
            ),
          ),
          IconButton(
            tooltip: tr('Select all'),
            icon: const Icon(Icons.select_all),
            onPressed: _selectAll,
          ),
          IconButton(
            tooltip: tr('Resume'),
            icon: const Icon(Icons.play_arrow),
            onPressed: chosen.any((i) => i.phase.canStart)
                ? () => _resume(chosen)
                : null,
          ),
          IconButton(
            tooltip: tr('Pause'),
            icon: const Icon(Icons.pause),
            onPressed: chosen.any((i) => i.phase.canPause)
                ? () => _each(
                    chosen.where((i) => i.phase.canPause),
                    _service.pause,
                  )
                : null,
          ),
          PopupMenuButton<VoidCallback>(
            tooltip: tr('More'),
            icon: const Icon(Icons.more_vert),
            onSelected: (run) => run(),
            itemBuilder: (_) => _groupEntries(),
          ),
        ],
      ),
    );
  }

  void _selectAll() => setState(
    () => _selected.addAll([for (final item in _visible()) item.id]),
  );

  Widget _filterChips() => SingleChildScrollView(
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
  );

  Widget _keys(Widget child) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.arrowDown): () => _moveCursor(1),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () => _moveCursor(-1),
      const SingleActivator(LogicalKeyboardKey.arrowDown, shift: true): () =>
          _moveCursor(1, extend: true),
      const SingleActivator(LogicalKeyboardKey.arrowUp, shift: true): () =>
          _moveCursor(-1, extend: true),
      const SingleActivator(LogicalKeyboardKey.keyA, control: true): _selectAll,
      const SingleActivator(LogicalKeyboardKey.escape): _clearSelection,
      const SingleActivator(LogicalKeyboardKey.enter): _openChosen,
      const SingleActivator(LogicalKeyboardKey.space): _pauseOrResume,
      const SingleActivator(LogicalKeyboardKey.delete): _removeChosen,
      const SingleActivator(LogicalKeyboardKey.delete, shift: true): () =>
          _removeChosen(deleteFiles: true),
    },
    child: Focus(focusNode: _listFocus, autofocus: true, child: child),
  );

  Widget _rows(List<DownloadItem> items) {
    const padding = EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.l);
    final waiting = _service.waiting;
    _rowKeys.removeWhere((id, _) => _service.item(id) == null);
    final byQueue =
        _service.settings.listSort == ListSort.queue && waiting.length > 1;

    Widget row(int i) {
      final item = items[i];
      final id = item.id;
      return Padding(
        key: ValueKey(id),
        padding: const EdgeInsets.only(bottom: Gap.s),
        child: DownloadRow(
          key: _rowKeys.putIfAbsent(id, GlobalKey.new),
          item: item,
          api: _service,
          selected: _selected.isEmpty ? id == _opened : _selected.contains(id),
          onTap: () => _tap(id),
          onLongPress: byQueue
              ? null
              : () {
                  _toggle(id);
                  setState(() => _picking = _selected.isNotEmpty);
                },
          onMenu: (position) => _menu(item, position),
          leading: byQueue && waiting.contains(id)
              ? ReorderableDragStartListener(
                  index: i,
                  child: Tooltip(
                    message: tr('Drag to change the order'),
                    child: Padding(
                      padding: const EdgeInsets.only(right: Gap.s),
                      child: Icon(
                        Icons.drag_indicator,
                        size: 18,
                        color: context.colors.faint,
                      ),
                    ),
                  ),
                )
              : null,
          onOpenWindow: widget.onOpenWindow == null
              ? null
              : () => widget.onOpenWindow!(id),
          onStartNext: _startNext(item.info),
        ),
      );
    }

    if (!byQueue) {
      return ListView.builder(
        controller: _scroll,
        padding: padding,
        itemCount: items.length,
        itemBuilder: (context, i) => row(i),
      );
    }
    return ReorderableListView.builder(
      scrollController: _scroll,
      padding: padding,
      buildDefaultDragHandles: false,
      itemCount: items.length,
      itemBuilder: (context, i) => row(i),
      onReorderItem: (from, to) {
        // Only what waits has a place in the queue.
        final order = [for (final item in items) item.id];
        final id = order.removeAt(from);
        order.insert(to, id);
        final position = order
            .take(to)
            .where((other) => waiting.contains(other))
            .length;
        guard(context, () async => _service.moveInQueue(id, position));
      },
    );
  }

  Widget _empty() {
    if (_search.text.trim().isNotEmpty) {
      return EmptyState(
        icon: Icons.search_off,
        title: tr('Nothing matches your search'),
      );
    }
    return EmptyState(
      icon: _filter == _Filter.all ? Icons.download_outlined : _filter.icon,
      title: _filter.emptyText,
      hint: _filter != _Filter.all
          ? null
          : widget.bridge == null
          ? tr('Share a link with dlx, or tap "New" to enter an address.')
          : tr(
              'Drag a link here, press Ctrl+N to add an address, or '
              'right-click a link in your browser and choose '
              '"Download with dlx".',
            ),
    );
  }
}

/// [items] come newest first, which also decides between equals.
List<DownloadItem> sortDownloads(
  List<DownloadItem> items,
  ListSort sort, {
  bool reversed = false,
  List<String> waiting = const [],
}) {
  int place(DownloadItem item) {
    final at = waiting.indexOf(item.id);
    if (at >= 0) return at;
    return item.info.phase.isRunning ? -1 : waiting.length;
  }

  final compare = switch (sort) {
    ListSort.added => (DownloadItem a, DownloadItem b) => 0,
    ListSort.name => (
      DownloadItem a,
      DownloadItem b,
    ) => a.info.filename.toLowerCase().compareTo(b.info.filename.toLowerCase()),
    // The largest first.
    ListSort.size => (
      DownloadItem a,
      DownloadItem b,
    ) => (b.info.totalBytes ?? -1).compareTo(a.info.totalBytes ?? -1),
    ListSort.state => (DownloadItem a, DownloadItem b) => _statePlace(
      a,
    ).compareTo(_statePlace(b)),
    ListSort.queue => (DownloadItem a, DownloadItem b) => place(
      a,
    ).compareTo(place(b)),
  };
  final result = [for (final (i, item) in items.indexed) (i, item)]
    ..sort((a, b) {
      final order = compare(a.$2, b.$2);
      return order != 0 ? order : a.$1.compareTo(b.$1);
    });
  final sorted = [for (final (_, item) in result) item];
  return reversed && sort != ListSort.queue ? sorted.reversed.toList() : sorted;
}

int _statePlace(DownloadItem item) => switch (item.info.phase) {
  Phase.downloading || Phase.connecting => 0,
  Phase.queued => 1,
  Phase.failed => 2,
  Phase.paused || Phase.idle || Phase.cancelled => 3,
  Phase.completed => 4,
};
