import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../models/settings.dart';
import '../../services/download_service.dart';
import '../../services/downloads_api.dart';
import '../../util/format.dart';
import '../theme.dart';
import 'basics.dart';
import 'fields.dart';

/// The form for a new download: address, name and folder up front, everything
/// else one click away. Shown as a dialog and in download windows.
class AddDownloadForm extends StatefulWidget {
  const AddDownloadForm({
    super.key,
    required this.api,
    required this.settings,
    required this.onAdded,
    required this.onAddedMany,
    required this.onCancel,
    this.prefill,
  });

  final DownloadsApi api;

  /// The global values, shown where the user doesn't choose others.
  final Settings settings;
  final AddRequest? prefill;
  final void Function(String id, {required bool existed}) onAdded;

  /// A list of addresses was added; the number leaves out known ones.
  final ValueChanged<int> onAddedMany;
  final VoidCallback onCancel;

  @override
  State<AddDownloadForm> createState() => _AddDownloadFormState();
}

class _AddDownloadFormState extends State<AddDownloadForm> {
  late final _url = TextEditingController(text: widget.prefill?.url);
  late final _name = TextEditingController(
    text: widget.prefill?.settings['filename'] as String?,
  );
  late final Map<String, Object?> _own = {...?widget.prefill?.settings}
    ..remove('filename');

  Timer? _debounce;
  ProbeSummary? _found;
  String? _probeError;
  bool _probing = false;
  int _probeRun = 0;

  /// Free space in the folder, once the size of the file is known.
  int? _free;

  bool _showMore = false;
  bool _busy = false;
  String? _error;

  /// The addresses when there are several, otherwise empty.
  List<String> get _many {
    final found = findAddresses(_url.text);
    return found.length > 1 ? found : const [];
  }

  String get _folder =>
      _own['targetPath'] as String? ??
      widget.settings.folderFor(
        _name.text.trim().isNotEmpty
            ? _name.text.trim()
            : _found?.filename ?? '',
      );

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
    _url.addListener(_urlChanged);
    if (widget.prefill != null) {
      _probe();
    } else {
      _pasteAddress();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _url.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _pasteAddress() async {
    final text =
        (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    if (!mounted || _url.text.isNotEmpty) return;
    if (RegExp(r'^https?://\S+$').hasMatch(text)) {
      _url.text = text;
      _url.selection = TextSelection(baseOffset: 0, extentOffset: text.length);
    }
  }

  String _lastUrl = '';
  void _urlChanged() {
    if (_url.text == _lastUrl) return; // only the cursor moved
    _lastUrl = _url.text;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), _probe);
    setState(() {
      _found = null;
      _error = null;
      _probeError = null;
    });
  }

  /// Looks the address up, so the user sees name and size before starting.
  Future<void> _probe() async {
    _lastUrl = _url.text;
    final run = ++_probeRun;
    try {
      checkUrl(_url.text);
    } on RequestError {
      return;
    }
    if (_many.isNotEmpty) return;
    setState(() => _probing = true);
    ProbeSummary? found;
    String? error;
    try {
      found = await widget.api.probe(
        _url.text,
        (_own['headers'] as Map? ?? const {}).cast(),
      );
    } catch (err) {
      error = tr(describeError(err));
    }
    if (!mounted || run != _probeRun) return;
    setState(() {
      _probing = false;
      _found = found;
      _probeError = error;
    });
    await _checkSpace();
  }

  Future<void> _checkSpace() async {
    if (_found?.totalBytes == null) return;
    final folder = _folder;
    int? free;
    try {
      free = await widget.api.freeSpace(folder);
    } catch (_) {
      // Only good for a warning.
    }
    if (mounted && folder == _folder) setState(() => _free = free);
  }

  Future<void> _submit({required bool start}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final many = _many;
      if (many.isNotEmpty) return await _addMany(many, start: start);
      final name = _name.text.trim();
      final added = await widget.api.add(
        AddRequest(
          url: _url.text,
          autoStart: start,
          settings: {..._own, if (name.isNotEmpty) 'filename': name},
        ),
      );
      widget.onAdded(added.id, existed: added.existed);
    } catch (err) {
      if (mounted) setState(() => _error = tr(describeError(err)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addMany(List<String> urls, {required bool start}) async {
    // In a window, the first of them already replaces this form.
    final AddDownloadForm(:api, :onAddedMany) = widget;
    var added = 0;
    for (final url in urls) {
      final result = await api.add(
        AddRequest(url: url, autoStart: start, settings: {..._own}),
      );
      if (!result.existed) added++;
    }
    onAddedMany(added);
  }

  /// Continues the unfinished download of this file instead of adding one.
  Future<void> _continue(String id) async {
    setState(() => _busy = true);
    try {
      await widget.api.changeAddress(
        id,
        _url.text,
        headers: (_own['headers'] as Map?)?.cast(),
      );
      widget.onAdded(id, existed: false);
    } catch (err) {
      if (mounted) setState(() => _error = tr(describeError(err)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _set(String key, Object? value) => setState(() {
    value == null ? _own.remove(key) : _own[key] = value;
    if (key == 'headers') _probe();
    if (key == 'targetPath') _checkSpace();
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final many = _many;
    final globals = widget.settings.toJson();
    Object? valueOf(String key) =>
        _own[key] ??
        (key == 'headers' ? const <String, String>{} : globals[key]);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.onCancel,
      },
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(Gap.l),
              children: [
                _label(many.isEmpty ? tr('Address') : tr('Addresses')),
                TextField(
                  controller: _url,
                  autofocus: true,
                  style: TextSizes.body,
                  keyboardType: TextInputType.url,
                  // Enter still submits; more lines only come from pasting.
                  minLines: 1,
                  maxLines: 6,
                  decoration: InputDecoration(
                    hintText: 'https://example.com/file.zip',
                    errorText: _error,
                  ),
                  onSubmitted: (_) => _submit(start: true),
                ),
                const SizedBox(height: Gap.s),
                if (many.isNotEmpty)
                  Text(
                    tr('{n} downloads with the same options', {
                      'n': many.length,
                    }),
                    style: TextSizes.small.copyWith(color: colors.muted),
                  )
                else
                  _lookup(colors),
                ..._hints(colors),
                const SizedBox(height: Gap.m),
                if (many.isEmpty) ...[
                  _label(tr('File name')),
                  TextField(
                    controller: _name,
                    style: TextSizes.body,
                    decoration: InputDecoration(
                      hintText: _found?.filename ?? tr('Chosen by the server'),
                    ),
                    onSubmitted: (_) => _submit(start: true),
                  ),
                  const SizedBox(height: Gap.m),
                ],
                _label(tr('Folder')),
                FolderField(
                  label: tr('Folder'),
                  value: _folder,
                  onChanged: (v) => _set('targetPath', v),
                ),
                const SizedBox(height: Gap.s),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => setState(() => _showMore = !_showMore),
                    icon: Icon(
                      _showMore ? Icons.expand_less : Icons.expand_more,
                      size: 18,
                    ),
                    label: Text(
                      _showMore ? tr('Fewer options') : tr('More options'),
                    ),
                  ),
                ),
                if (_showMore) ...[
                  for (final spec in [...speedFields, ...networkFields])
                    if (spec.perDownload)
                      SettingField(
                        key: ValueKey(spec.key),
                        spec: spec,
                        value: valueOf(spec.key),
                        inherits: true,
                        overridden: _own.containsKey(spec.key),
                        onChanged: (v) => _set(spec.key, v),
                      ),
                  const SizedBox(height: Gap.s),
                  _label(tr('Note')),
                  CommitField(
                    label: tr('Note'),
                    value: _own['description'] as String? ?? '',
                    maxLines: 3,
                    parse: (s) => s,
                    onCommit: (v) => _set(
                      'description',
                      '$v'.trim().isEmpty ? null : '$v'.trim(),
                    ),
                  ),
                  const SizedBox(height: Gap.l),
                  _label(tr('Your own data')),
                  MapField(
                    values: (_own['metadata'] as Map? ?? const {}).cast(),
                    onChanged: (v) => _set('metadata', v),
                  ),
                ],
              ],
            ),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.all(Gap.m),
            child: Row(
              children: [
                TextButton(
                  onPressed: widget.onCancel,
                  child: Text(tr('Cancel')),
                ),
                const Spacer(),
                OutlinedButton(
                  onPressed: _busy ? null : () => _submit(start: false),
                  child: Text(tr('Add paused')),
                ),
                const SizedBox(width: Gap.s),
                FilledButton(
                  onPressed: _busy ? null : () => _submit(start: true),
                  child: Text(
                    many.isEmpty
                        ? tr('Download')
                        : tr('Download {n}', {'n': many.length}),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(text, style: TextSizes.body),
  );

  List<Widget> _hints(DlxColors colors) {
    final found = _found;
    final size = found?.totalBytes;
    final free = _free;
    return [
      if (size != null && free != null && size > free) ...[
        const SizedBox(height: Gap.s),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber, size: 16, color: colors.warn),
            const SizedBox(width: Gap.s),
            Expanded(
              child: Text(
                tr('Not enough space: {size} needed, {free} free.', {
                  'size': formatBytes(size),
                  'free': formatBytes(free),
                }),
                style: TextSizes.small.copyWith(color: colors.warn),
              ),
            ),
          ],
        ),
      ],
      if (found?.continues case final id?) ...[
        const SizedBox(height: Gap.s),
        Text(
          tr('An unfinished download of this file is in your list.'),
          style: TextSizes.small,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: _busy ? null : () => _continue(id),
            child: Text(tr('Continue it with this address')),
          ),
        ),
      ],
    ];
  }

  Widget _lookup(DlxColors colors) {
    final found = _found;
    final (text, color) = found != null
        ? (
            [
              found.isHls
                  ? tr('Video stream (HLS)')
                  : found.totalBytes == null
                  ? tr('Unknown size')
                  : formatBytes(found.totalBytes!),
              if (!found.isHls)
                found.acceptsRanges
                    ? tr('can be resumed')
                    : tr("can't be resumed"),
              ?found.contentType,
            ].join(' · '),
            colors.muted,
          )
        : _probeError != null
        ? ('$_probeError', colors.warn)
        : _probing
        ? (tr('Looking it up…'), colors.muted)
        : ('', colors.muted);
    return Text(text, style: TextSizes.small.copyWith(color: color));
  }
}

/// Opens the form as a dialog.
Future<void> showAddDialog(
  BuildContext context,
  DownloadService service, {
  AddRequest? prefill,
  required void Function(String id) onAdded,
}) => showDialog<void>(
  context: context,
  builder: (dialog) => Dialog(
    clipBehavior: Clip.antiAlias,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520, maxHeight: 560),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, 0),
            child: Text(tr('New download'), style: TextSizes.title),
          ),
          Expanded(
            child: AddDownloadForm(
              api: service,
              settings: service.settings,
              prefill: prefill,
              onCancel: () => Navigator.pop(dialog),
              onAddedMany: (n) {
                Navigator.pop(dialog);
                notify(context, tr('{n} downloads added', {'n': n}));
              },
              onAdded: (id, {required existed}) {
                Navigator.pop(dialog);
                onAdded(id);
                if (existed) {
                  notify(context, tr('This address is already in your list'));
                }
              },
            ),
          ),
        ],
      ),
    ),
  ),
);
