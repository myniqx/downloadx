import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../services/download_service.dart';
import '../../util/format.dart';
import '../theme.dart';
import 'basics.dart';

class NavItem extends StatelessWidget {
  const NavItem({
    super.key,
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

class SpeedLimitButton extends StatelessWidget {
  const SpeedLimitButton({super.key, required this.service});
  final DownloadService service;

  static const _choices = [0, 512 << 10, 1 << 20, 2 << 20, 5 << 20, 10 << 20];

  @override
  Widget build(BuildContext context) {
    final limit = service.settings.speedLimit;
    // Lower than chosen during the slow hours.
    final now = service.speedLimit;
    String label(int v) => v == 0 ? tr('No limit') : '${editBytes(v)}/s';
    return PopupMenuButton<int>(
      tooltip: tr('Limit the total speed'),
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
                now == 0
                    ? tr('No speed limit')
                    : tr('Limit {speed}', {'speed': label(now)}),
                style: TextSizes.small.copyWith(
                  color: now == 0 ? context.colors.muted : context.colors.warn,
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
