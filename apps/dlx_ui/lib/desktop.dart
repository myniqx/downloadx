import 'dart:io';

import 'package:flutter/widgets.dart' show Offset, Size;
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'l10n/l10n.dart';

final bool isDesktop = Platform.isLinux || Platform.isWindows;

/// This process's window. Only used on desktop systems.
class DesktopWindow {
  DesktopWindow({
    required String title,
    required Size size,
    required Size minimum,
  }) : _window = WindowManager.instance.getCurrent() {
    _window
      ?..title = title
      ..minimumSize = minimum.toNative()
      ..setSize(size.toNative(), false);
    // Window managers on Linux place windows themselves, next to each other.
    // On Windows the runner always starts in the same corner.
    if (Platform.isWindows) {
      final step = 32.0 * (pid ~/ 4 % 8);
      _window?.center();
      final at = _window?.position;
      if (at != null) {
        _window?.position = Offset(at.x + step, at.y + step).toNative();
      }
    }
  }

  final Window? _window;

  set title(String value) => _window?.title = value;

  void show() {
    if (_window?.isMinimized ?? false) _window?.restore();
    _window
      ?..show()
      ..focus();
  }

  void hide() => _window?.hide();

  /// Whether the user is working in this window.
  bool get isFocused =>
      (_window?.isVisible ?? false) && (_window?.isFocused ?? false);

  /// [onClose] runs instead of closing the window.
  void interceptClose(void Function() onClose) {
    _window?.addListener((event) {
      if (event is! WindowCloseRequestedEvent) return;
      event.request.cancel();
      onClose();
    });
  }
}

/// The icon in the system tray, where the system has one.
class AppTray {
  TrayIcon? _icon;
  // Native objects live as long as their Dart side.
  final List<Object> _keep = [];
  final List<(MenuItem, String)> _entries = [];

  void create({
    required void Function() onShow,
    required void Function() onAdd,
    required void Function() onPauseAll,
    required void Function() onResumeAll,
    required void Function() onQuit,
  }) {
    if (!TrayManager.instance.isSupported()) return;
    final icon = _icon = TrayIcon.create();
    final menu = Menu.create();
    if (icon == null || menu == null) return;
    void entry(String label, void Function() run) {
      final item = MenuItem.createWithLabelAndType(
        tr(label),
        MenuItemType.normal,
      );
      if (item == null) return;
      _entries.add((item, label));
      item.addListener((event) {
        if (event is MenuItemClickedEvent) run();
      });
      menu.addItem(item);
      _keep.add(item);
    }

    entry('Show dlx', onShow);
    entry('New download', onAdd);
    menu.addSeparator();
    entry('Resume all', onResumeAll);
    entry('Pause all', onPauseAll);
    menu.addSeparator();
    entry('Quit', onQuit);
    _keep.add(menu);

    icon
      ..icon = ImageAsset.fromAsset('assets/tray.png')
      ..setTooltip('dlx')
      ..setContextMenu(menu)
      ..setContextMenuTrigger(ContextMenuTrigger.rightClicked)
      ..addListener((event) {
        if (event is TrayIconClickedEvent) onShow();
      })
      ..setVisible(true);
  }

  /// Shows the menu in the current language.
  void translate() {
    for (final (item, label) in _entries) {
      item.label = tr(label);
    }
  }

  void remove() => _icon?.setVisible(false);
}
