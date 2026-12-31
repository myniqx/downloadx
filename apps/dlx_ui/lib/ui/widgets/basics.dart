import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../services/download_service.dart';
import '../theme.dart';

/// Runs [action] and tells the user when it fails.
Future<void> guard(BuildContext context, Future<void> Function() action) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await action();
  } catch (err) {
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(tr(describeError(err)))));
  }
}

void notify(BuildContext context, String message) =>
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));

Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) async {
  final colors = context.colors;
  final yes = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SizedBox(width: 360, child: Text(message)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          style: ButtonStyle(
            backgroundColor: WidgetStatePropertyAll(colors.bad),
            foregroundColor: WidgetStatePropertyAll(colors.panel),
          ),
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return yes ?? false;
}

class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.child,
    this.title,
    this.padding = const EdgeInsets.all(Gap.l),
  });

  final Widget child;
  final String? title;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.panel,
        borderRadius: BorderRadius.circular(cornerRadius),
        border: Border.all(color: colors.line),
      ),
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title != null) ...[
              Text(title!, style: TextSizes.heading),
              const SizedBox(height: Gap.m),
            ],
            child,
          ],
        ),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.hint,
  });

  final IconData icon;
  final String title;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Gap.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 36, color: colors.faint),
            const SizedBox(height: Gap.m),
            Text(title, style: TextSizes.heading, textAlign: TextAlign.center),
            if (hint != null) ...[
              const SizedBox(height: Gap.xs),
              Text(
                hint!,
                textAlign: TextAlign.center,
                style: TextSizes.body.copyWith(color: colors.muted),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// An entry of a menu whose values are what to run.
PopupMenuItem<VoidCallback> menuEntry(
  BuildContext context,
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

/// A setting: what it is, a word about it, and its control.
class SettingLine extends StatelessWidget {
  const SettingLine({
    super.key,
    required this.label,
    required this.control,
    this.help,
  });
  final String label;
  final String? help;
  final Widget control;

  @override
  Widget build(BuildContext context) {
    return Labeled(
      label: Column(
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
      control: control,
    );
  }
}

/// Puts a control next to its label, or below it when there is no room or it
/// needs the whole width.
class Labeled extends StatelessWidget {
  const Labeled({
    super.key,
    required this.label,
    required this.control,
    this.below = false,
  });

  final Widget label;
  final Widget control;
  final bool below;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Gap.s),
    child: LayoutBuilder(
      builder: (context, space) {
        // On a phone, only a switch fits next to the text.
        final narrow = space.maxWidth < 380 && control is! Switch;
        return below || narrow
            ? Column(
                crossAxisAlignment: below
                    ? CrossAxisAlignment.stretch
                    : CrossAxisAlignment.start,
                children: [
                  label,
                  const SizedBox(height: Gap.s),
                  control,
                ],
              )
            : Row(
                children: [
                  Expanded(child: label),
                  const SizedBox(width: Gap.l),
                  control,
                ],
              );
      },
    ),
  );
}
