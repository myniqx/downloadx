import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';
import 'package:nativeapi/nativeapi.dart';

/// Links and text dragged onto the main window.
class LinkDrop {
  /// Whether something is being dragged over the window.
  final ValueNotifier<bool> hovering = ValueNotifier(false);

  /// Gets the text that was dropped.
  void Function(String text)? onDrop;

  // The native target lives as long as its Dart side.
  final List<Object> _keep = [];

  void start() {
    if (Platform.isLinux) {
      // In our own runner: nativeapi drops links that aren't files there.
      const MethodChannel('dlx/drop').setMethodCallHandler((call) async {
        hovering.value = call.method == 'over';
        if (call.method == 'drop') onDrop?.call(call.arguments as String);
      });
      return;
    }
    final window = WindowManager.instance.getCurrent();
    if (window == null || !DropTarget.isSupported()) return;
    final target = DropTarget.create(window);
    if (target == null) return;
    _keep.add(target);
    target.addListener((event) {
      switch (event) {
        case DropTargetEnteredEvent() || DropTargetMovedEvent():
          hovering.value = true;
        case DropTargetDroppedEvent(:final text):
          hovering.value = false;
          if (text != null && text.isNotEmpty) onDrop?.call(text);
        case DropTargetExitedEvent() || DropTargetFailedEvent():
          hovering.value = false;
        default:
          break;
      }
    });
  }
}
