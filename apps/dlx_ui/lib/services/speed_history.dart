/// The most recent speeds, one frame per tick. A frame maps a series (a chunk
/// or a download) to its bytes per second.
class SpeedHistory {
  SpeedHistory({this.capacity = 90});

  final int capacity;
  final List<Map<String, double>> frames = [];

  /// Changes with every frame, so painters know when to repaint.
  int revision = 0;

  bool get isFlat => frames.every((frame) => frame.isEmpty);

  void push(Map<String, double> frame) {
    frames.add(frame);
    if (frames.length > capacity) frames.removeAt(0);
    revision++;
  }
}
