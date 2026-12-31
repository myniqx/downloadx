import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../services/bridge_server.dart';
import '../../services/download_service.dart';
import '../../services/system_links.dart';
import '../theme.dart';
import 'basics.dart';

/// Settings that both the settings and the introduction offer.

class LanguagePicker extends StatelessWidget {
  const LanguagePicker({super.key, required this.service});
  final DownloadService service;

  @override
  Widget build(BuildContext context) => SettingLine(
    label: tr('Language'),
    control: DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: languages.containsKey(service.settings.language)
            ? service.settings.language
            : '',
        style: TextSizes.body.copyWith(
          color: context.colors.text,
          fontFamily: 'Inter',
        ),
        items: [
          DropdownMenuItem(value: '', child: Text(tr('Same as the system'))),
          for (final MapEntry(key: code, value: language) in languages.entries)
            DropdownMenuItem(value: code, child: Text(language.name)),
        ],
        onChanged: (code) =>
            guard(context, () => service.updateSettings({'language': code})),
      ),
    ),
  );
}

/// The system keeps this one, not our settings.
class StartAtLoginLine extends StatefulWidget {
  const StartAtLoginLine({super.key, required this.startAtLogin});
  final StartAtLogin startAtLogin;

  @override
  State<StartAtLoginLine> createState() => _StartAtLoginLineState();
}

class _StartAtLoginLineState extends State<StartAtLoginLine> {
  late bool _on = widget.startAtLogin.isOn;

  @override
  Widget build(BuildContext context) => SettingLine(
    label: tr('Start when you log in'),
    help: tr('Without showing the window'),
    control: Switch(
      value: _on,
      onChanged: (on) => guard(context, () async {
        widget.startAtLogin.set(on);
        setState(() => _on = widget.startAtLogin.isOn);
      }),
    ),
  );
}

/// Whether a browser is connected, and how to connect one.
class ExtensionStatus extends StatelessWidget {
  const ExtensionStatus({super.key, required this.bridge});
  final BridgeServer bridge;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    if (!bridge.reachableByExtension) {
      return Text(
        tr(
          "The extension can't connect: another program uses port {port}. "
          'Close it and start dlx again.',
          {'port': extensionPort},
        ),
        style: TextSizes.small.copyWith(color: colors.bad),
      );
    }
    return ValueListenableBuilder(
      valueListenable: bridge.browsers,
      builder: (context, count, _) => Row(
        children: [
          Icon(
            count > 0 ? Icons.check_circle : Icons.circle_outlined,
            size: 16,
            color: count > 0 ? colors.good : colors.faint,
          ),
          const SizedBox(width: Gap.s),
          Expanded(
            child: Text(
              count > 0
                  ? tr('Connected to your browser')
                  : tr('No browser is connected'),
              style: TextSizes.small.copyWith(
                color: count > 0 ? colors.good : colors.muted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
