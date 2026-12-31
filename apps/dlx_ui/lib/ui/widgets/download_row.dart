import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../models/download_info.dart';
import '../../models/download_item.dart';
import '../../services/downloads_api.dart';
import '../../util/errors.dart';
import '../../util/format.dart';
import '../theme.dart';
import 'basics.dart';
import 'charts.dart';
import 'download_view.dart';

/// One line of the list.
class DownloadRow extends StatelessWidget {
  const DownloadRow({
    super.key,
    required this.item,
    required this.api,
    required this.selected,
    required this.onTap,
    this.onOpenWindow,
    this.onLongPress,
    this.onMenu,
    this.leading,
    this.onStartNext,
  });

  final DownloadItem item;
  final DownloadsApi api;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onOpenWindow;
  final VoidCallback? onLongPress;
  final VoidCallback? onStartNext;

  /// Asked for a menu at this position on the screen.
  final ValueChanged<Offset>? onMenu;

  /// Shown before the icon, for example a handle to drag the row.
  final Widget? leading;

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
        onLongPress: onLongPress,
        onSecondaryTapUp: (details) => onMenu?.call(details.globalPosition),
        // The list takes the keys, so they work on all selected rows.
        canRequestFocus: false,
        // Lighter than the track of the progress bar.
        hoverColor: colors.raised.withValues(alpha: 0.4),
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
      _ when playlist => tr('Choose a quality'),
      Phase.downloading => [
        formatSpeed(info.speed),
        if (info.etaMs != null)
          tr('{time} left', {'time': formatDuration(info.etaMs!)}),
      ].join(' · '),
      Phase.failed => failureText(info),
      Phase.queued when info.startsAt != null => tr('Starts at {time}', {
        'time': info.startsAt,
      }),
      _ => phase.label,
    };
    return Row(
      children: [
        ?leading,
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
            tooltip: tr('Pause'),
            icon: const Icon(Icons.pause),
            onPressed: () => guard(context, () => api.pause(info.id)),
          )
        else if (!done)
          IconButton(
            tooltip: phase == Phase.failed ? tr('Try again') : tr('Resume'),
            icon: const Icon(Icons.play_arrow),
            onPressed: () => guard(context, () => api.start(info.id)),
          )
        else if (!playlist)
          IconButton(
            tooltip: tr('Show in folder'),
            icon: const Icon(Icons.folder_open),
            onPressed: () => guard(context, () => api.showInFolder(info.id)),
          ),
        DownloadMenu(
          info: info,
          api: api,
          onOpenWindow: onOpenWindow,
          onStartNext: onStartNext,
        ),
      ],
    );
  }
}
