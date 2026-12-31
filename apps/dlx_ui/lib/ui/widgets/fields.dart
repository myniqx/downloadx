import 'dart:io';

import 'package:downloadx/downloadx.dart' show ChunkMode;
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../models/day_range.dart';
import '../../services/file_actions.dart';
import '../../util/format.dart';
import '../theme.dart';
import 'basics.dart';

enum FieldKind { path, size, duration, integer, number, toggle, chunkMode, map }

/// Every field, for the tests of the translations.
List<FieldSpec> get allFields => [
  ...saveFields,
  ...speedFields,
  ...networkFields,
];

/// How one engine setting is presented. The same list drives the global
/// settings, the options of a new download and those of a running one.
class FieldSpec {
  const FieldSpec(
    this.key,
    this.label,
    this.kind,
    this.help, {
    this.min = 0,
    this.global = true,
    this.perDownload = true,
  });

  final String key;

  /// In English; shown through [tr].
  final String label;
  final FieldKind kind;
  final String help;
  final int min;
  final bool global;
  final bool perDownload;
}

final saveFields = [
  FieldSpec(
    'targetPath',
    'Folder',
    FieldKind.path,
    Platform.isAndroid
        ? 'Where finished files go. Android allows folders inside Download '
              'and Documents'
        : 'Where finished files go',
  ),
];

const speedFields = [
  FieldSpec(
    'speedLimit',
    'Speed limit',
    FieldKind.size,
    'For example 2 MB. 0 means no limit',
  ),
  FieldSpec(
    'maxParallel',
    'Simultaneous downloads',
    FieldKind.integer,
    'The rest wait in the queue',
    min: 1,
    perDownload: false,
  ),
  FieldSpec(
    'targetChunkCount',
    'Connections per download',
    FieldKind.integer,
    'More can be faster, some servers refuse many',
    min: 1,
  ),
  FieldSpec(
    'chunkMode',
    'Connection mode',
    FieldKind.chunkMode,
    'Use a single connection for servers that dislike parallel ones',
  ),
  FieldSpec(
    'minChunkSize',
    'Smallest part',
    FieldKind.size,
    'Parts below this size are not split further',
    min: 1,
  ),
];

const networkFields = [
  FieldSpec(
    'maxRetries',
    'Retries',
    FieldKind.integer,
    'Failed attempts in a row before giving up',
  ),
  FieldSpec(
    'retryDelay',
    'Wait before retrying',
    FieldKind.duration,
    'For example 1 s or 500 ms',
  ),
  FieldSpec(
    'retryBackoff',
    'Wait multiplier',
    FieldKind.number,
    'Every further wait is this many times longer',
    min: 1,
  ),
  FieldSpec(
    'requestTimeout',
    'Silence timeout',
    FieldKind.duration,
    'Reconnect when no data arrives for this long',
    min: 1,
    perDownload: false,
  ),
  FieldSpec(
    'headers',
    'HTTP headers',
    FieldKind.map,
    'Sent with every request, for example Referer or Authorization',
  ),
  FieldSpec(
    'journal',
    'Diagnostic file',
    FieldKind.toggle,
    'Record every event in a file next to the partial download',
  ),
];

/// A label with its control, plus a way back to the inherited value.
class SettingField extends StatelessWidget {
  const SettingField({
    super.key,
    required this.spec,
    required this.value,
    required this.onChanged,
    this.overridden = false,
    this.inherits = false,
  });

  final FieldSpec spec;
  final Object? value;

  /// Gets null when the user wants the global value back.
  final ValueChanged<Object?> onChanged;
  final bool overridden;

  /// The field belongs to a download and has a global value to go back to.
  final bool inherits;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final wide = spec.kind == FieldKind.map || spec.kind == FieldKind.path;
    final label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(tr(spec.label), style: TextSizes.body)),
            if (inherits && overridden && spec.kind != FieldKind.map)
              Padding(
                padding: const EdgeInsets.only(left: Gap.xs),
                child: Tooltip(
                  message: tr('Use the global setting'),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(4),
                    onTap: () => onChanged(null),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(Icons.undo, size: 15, color: colors.accent),
                    ),
                  ),
                ),
              ),
          ],
        ),
        Text(
          tr(spec.help),
          style: TextSizes.small.copyWith(color: colors.muted),
        ),
      ],
    );
    final control = _control();
    return Labeled(label: label, control: control, below: wide);
  }

  Widget _control() {
    T fallback<T>(T other) => value is T ? value as T : other;
    Widget text(
      String shown,
      Object? Function(String) parse,
      String expected,
    ) => SizedBox(
      width: 130,
      child: CommitField(
        label: tr(spec.label),
        value: shown,
        textAlign: TextAlign.end,
        parse: parse,
        expected: expected,
        onCommit: onChanged,
      ),
    );
    int? atLeast(int? v) => v != null && v >= spec.min ? v : null;

    return switch (spec.kind) {
      FieldKind.path => FolderField(
        value: fallback(''),
        onChanged: onChanged,
        label: tr(spec.label),
      ),
      FieldKind.size => text(
        spec.key == 'speedLimit' && value == 0
            ? tr('No limit')
            : editBytes(fallback(0)),
        (s) => s.trim() == tr('No limit') || s.trim().isEmpty
            ? atLeast(0)
            : atLeast(parseBytes(s)),
        tr('A size, for example 2 MB'),
      ),
      FieldKind.duration => text(
        editDuration(fallback(0)),
        (s) => atLeast(parseDuration(s)),
        tr('A time, for example 30 s'),
      ),
      FieldKind.integer => _Stepper(
        label: tr(spec.label),
        value: fallback(0),
        min: spec.min,
        onChanged: onChanged,
      ),
      FieldKind.number => text(
        '${fallback<num>(0)}'.replaceFirst(RegExp(r'\.0$'), ''),
        (s) {
          final v = num.tryParse(s.trim().replaceAll(',', '.'));
          return v != null && v >= spec.min ? v : null;
        },
        tr('A number of at least {n}', {'n': spec.min}),
      ),
      FieldKind.toggle => Switch(value: fallback(false), onChanged: onChanged),
      FieldKind.chunkMode => SegmentedButton<bool>(
        showSelectedIcon: false,
        segments: [
          ButtonSegment(value: false, label: Text(tr('Automatic'))),
          ButtonSegment(value: true, label: Text(tr('Single'))),
        ],
        selected: {value == ChunkMode.single.name},
        onSelectionChanged: (s) =>
            onChanged((s.single ? ChunkMode.single : ChunkMode.auto).name),
      ),
      FieldKind.map => MapField(
        values: (value as Map? ?? const {}).cast(),
        onChanged: onChanged,
      ),
    };
  }
}

/// A text field that reports its value once the user is done with it (Enter or
/// leaving the field) and shows what it expects instead of accepting nonsense.
class CommitField extends StatefulWidget {
  const CommitField({
    super.key,
    required this.value,
    required this.parse,
    required this.onCommit,
    required this.label,
    this.expected = '',
    this.hint,
    this.textAlign = TextAlign.start,
    this.enabled = true,
    this.maxLines = 1,
  });

  final String value;

  /// Null means the text can't be used.
  final Object? Function(String) parse;
  final ValueChanged<Object?> onCommit;
  final String label;
  final String expected;
  final String? hint;
  final TextAlign textAlign;
  final bool enabled;
  final int maxLines;

  @override
  State<CommitField> createState() => _CommitFieldState();
}

class _CommitFieldState extends State<CommitField> {
  late final _text = TextEditingController(text: widget.value);
  late final _focus = FocusNode()..addListener(_onFocus);
  String? _error;

  @override
  void didUpdateWidget(CommitField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && _error == null && _text.text != widget.value) {
      _text.text = widget.value;
    }
  }

  @override
  void dispose() {
    // Closing the page counts as leaving the field.
    if (_focus.hasFocus) _commit(last: true);
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _onFocus() {
    if (!_focus.hasFocus) _commit();
  }

  void _commit({bool last = false}) {
    if (_text.text == widget.value) {
      if (!last && _error != null) setState(() => _error = null);
      return;
    }
    final parsed = widget.parse(_text.text);
    if (parsed != null) widget.onCommit(parsed);
    if (!last) setState(() => _error = parsed == null ? widget.expected : null);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: widget.label,
    child: TextField(
      controller: _text,
      focusNode: _focus,
      enabled: widget.enabled,
      textAlign: widget.textAlign,
      minLines: 1,
      maxLines: widget.maxLines,
      style: TextSizes.body,
      decoration: InputDecoration(hintText: widget.hint, errorText: _error),
      onSubmitted: (_) => _commit(),
    ),
  );
}

/// A time of the day.
class ClockField extends StatelessWidget {
  const ClockField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;

  /// Minutes since midnight.
  final int value;
  final ValueChanged<Object?> onChanged;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 76,
    child: CommitField(
      label: label,
      value: formatClock(value),
      textAlign: TextAlign.center,
      parse: parseClock,
      expected: '09:30',
      onCommit: onChanged,
    ),
  );
}

class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.label,
    required this.value,
    required this.min,
    required this.onChanged,
  });

  final String label;
  final int value;
  final int min;
  final ValueChanged<Object?> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton(
        tooltip: tr('Less'),
        onPressed: value > min ? () => onChanged(value - 1) : null,
        icon: const Icon(Icons.remove),
      ),
      SizedBox(
        width: 52,
        child: CommitField(
          label: label,
          value: '$value',
          textAlign: TextAlign.center,
          parse: (s) {
            final v = int.tryParse(s.trim());
            return v != null && v >= min ? v : null;
          },
          expected: '≥ $min',
          onCommit: onChanged,
        ),
      ),
      IconButton(
        tooltip: tr('More'),
        onPressed: () => onChanged(value + 1),
        icon: const Icon(Icons.add),
      ),
    ],
  );
}

class FolderField extends StatelessWidget {
  const FolderField({
    super.key,
    required this.value,
    required this.onChanged,
    required this.label,
    this.enabled = true,
  });

  final String value;
  final ValueChanged<Object?> onChanged;
  final String label;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: CommitField(
          label: label,
          value: value,
          enabled: enabled,
          parse: (s) => s.trim().isEmpty ? null : s.trim(),
          expected: tr('Enter a folder'),
          onCommit: onChanged,
        ),
      ),
      if (canPickFolders) ...[
        const SizedBox(width: Gap.s),
        OutlinedButton(
          onPressed: enabled ? _browse : null,
          child: Text(tr('Browse')),
        ),
      ],
    ],
  );

  Future<void> _browse() async {
    final picked = await getDirectoryPath(initialDirectory: value);
    if (picked != null) onChanged(picked);
  }
}

/// Name/value pairs, one row each.
class MapField extends StatefulWidget {
  const MapField({super.key, required this.values, required this.onChanged});

  final Map<String, String> values;
  final ValueChanged<Object?> onChanged;

  @override
  State<MapField> createState() => _MapFieldState();
}

class _MapFieldState extends State<MapField> {
  late List<(TextEditingController, TextEditingController)> _rows = [
    for (final e in widget.values.entries) _row(e.key, e.value),
  ];
  late String _sent = '${widget.values}';

  static (TextEditingController, TextEditingController) _row(
    String k,
    String v,
  ) => (TextEditingController(text: k), TextEditingController(text: v));

  @override
  void didUpdateWidget(MapField old) {
    super.didUpdateWidget(old);
    // Rebuild the rows only for a change that did not come from here.
    if ('${widget.values}' != _sent && '${widget.values}' != '${old.values}') {
      _disposeRows();
      _rows = [for (final e in widget.values.entries) _row(e.key, e.value)];
      _sent = '${widget.values}';
    }
  }

  void _disposeRows() {
    for (final (k, v) in _rows) {
      k.dispose();
      v.dispose();
    }
  }

  @override
  void dispose() {
    _disposeRows();
    super.dispose();
  }

  void _changed() {
    final values = {
      for (final (k, v) in _rows)
        if (k.text.trim().isNotEmpty) k.text.trim(): v.text.trim(),
    };
    if ('$values' == _sent) return;
    _sent = '$values';
    widget.onChanged(values);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final (i, row) in _rows.indexed)
        Padding(
          key: ObjectKey(row),
          padding: const EdgeInsets.only(bottom: Gap.s),
          // Report once the row is left, not on every letter.
          child: Focus(
            skipTraversal: true,
            canRequestFocus: false,
            onFocusChange: (inside) {
              if (!inside) _changed();
            },
            child: Row(
              children: [
                Expanded(flex: 2, child: _field(row.$1, tr('Name'))),
                const SizedBox(width: Gap.s),
                Expanded(flex: 3, child: _field(row.$2, tr('Value'))),
                IconButton(
                  tooltip: tr('Remove'),
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    setState(() => _rows.removeAt(i));
                    _changed();
                  },
                ),
              ],
            ),
          ),
        ),
      TextButton.icon(
        onPressed: () => setState(() => _rows.add(_row('', ''))),
        icon: const Icon(Icons.add, size: 17),
        label: Text(tr('Add')),
      ),
    ],
  );

  Widget _field(TextEditingController controller, String hint) => TextField(
    controller: controller,
    style: TextSizes.body,
    decoration: InputDecoration(hintText: hint),
    onSubmitted: (_) => _changed(),
  );
}
