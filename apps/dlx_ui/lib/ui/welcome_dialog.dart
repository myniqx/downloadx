import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/bridge_server.dart';
import '../services/download_service.dart';
import '../services/system_links.dart';
import 'theme.dart';
import 'widgets/app_options.dart';
import 'widgets/basics.dart';
import 'widgets/fields.dart';

/// The few things worth deciding before the first download.
Future<void> showWelcomeDialog(
  BuildContext context,
  DownloadService service, {
  BridgeServer? bridge,
  StartAtLogin? startAtLogin,
}) => showDialog<void>(
  context: context,
  builder: (dialog) => Dialog(
    clipBehavior: Clip.antiAlias,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520, maxHeight: 640),
      // Shows a new language right away.
      child: ListenableBuilder(
        listenable: service,
        builder: (context, _) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(Gap.l),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(tr('Welcome to dlx'), style: TextSizes.title),
                    const SizedBox(height: Gap.xs),
                    Text(
                      tr('You can change all of this later in the settings.'),
                      style: TextSizes.small.copyWith(
                        color: context.colors.muted,
                      ),
                    ),
                    const SizedBox(height: Gap.m),
                    LanguagePicker(service: service),
                    const SizedBox(height: Gap.s),
                    Text(tr('Where finished files go'), style: TextSizes.body),
                    const SizedBox(height: Gap.s),
                    FolderField(
                      label: tr('Folder'),
                      value: service.settings.targetPath,
                      onChanged: (v) => guard(
                        context,
                        () => service.updateSettings({'targetPath': v}),
                      ),
                    ),
                    if (startAtLogin?.isSupported ?? false) ...[
                      const SizedBox(height: Gap.s),
                      StartAtLoginLine(startAtLogin: startAtLogin!),
                    ],
                    if (bridge != null) ...[
                      const SizedBox(height: Gap.m),
                      _Extension(bridge: bridge),
                    ],
                  ],
                ),
              ),
            ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.all(Gap.m),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(tr('Done')),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  ),
);

class _Extension extends StatelessWidget {
  const _Extension({required this.bridge});
  final BridgeServer bridge;

  static const _address = 'chrome://extensions';

  @override
  Widget build(BuildContext context) {
    final steps = [
      tr('Open {address} in Chrome, Edge or Brave.', {'address': _address}),
      tr('Turn on "Developer mode".'),
      tr(
        'Choose "Load unpacked" and the folder "{folder}" of the dlx source.',
        {'folder': 'apps/dlx_extension'},
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(tr('Browser extension'), style: TextSizes.heading),
        const SizedBox(height: Gap.xs),
        Text(
          tr('It hands the downloads you click in the browser to dlx.'),
          style: TextSizes.small.copyWith(color: context.colors.muted),
        ),
        const SizedBox(height: Gap.s),
        for (final (i, step) in steps.indexed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 22,
                  child: Text('${i + 1}.', style: TextSizes.body),
                ),
                Expanded(child: Text(step, style: TextSizes.body)),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            // Browsers don't let other programs open this page.
            onPressed: () {
              Clipboard.setData(const ClipboardData(text: _address));
              notify(context, tr('Address copied'));
            },
            icon: const Icon(Icons.copy, size: 16),
            label: Text(tr('Copy address')),
          ),
        ),
        const SizedBox(height: Gap.xs),
        ExtensionStatus(bridge: bridge),
      ],
    );
  }
}
