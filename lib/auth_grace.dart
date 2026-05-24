class AuthGrace {
  static int _lastMs = 0;
  static const int _graceMs = 2 * 60 * 1000; // 2 minutes

  static bool get withinGrace =>
      DateTime.now().millisecondsSinceEpoch - _lastMs < _graceMs;

  static void record() {
    _lastMs = DateTime.now().millisecondsSinceEpoch;
  }
}
