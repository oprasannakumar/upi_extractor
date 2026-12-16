import 'dart:collection';
import 'package:flutter/foundation.dart';

/// Sequential FIFO queue for shared UPI screenshot extractions.
/// Ensures an active extraction finishes uninterrupted while newly shared
/// images wait in order and execute one after another.
class ShareExtractionQueue {
  ShareExtractionQueue();

  static final ShareExtractionQueue instance = ShareExtractionQueue();

  final Queue<String> _pending = Queue<String>();
  bool _isProcessing = false;
  String? _activePath;

  final ValueNotifier<int> pendingCountNotifier = ValueNotifier<int>(0);

  bool get isProcessing => _isProcessing;
  int get pendingCount => _pending.length;
  String? get activePath => _activePath;

  /// Enqueues [paths] and starts draining sequentially if idle.
  /// Returns the number of items newly added to the waiting queue.
  int enqueue(
    List<String> paths,
    Future<void> Function(String path) processor,
  ) {
    final valid = paths.where((p) => p.trim().isNotEmpty).toList();
    if (valid.isEmpty) return 0;

    _pending.addAll(valid);
    pendingCountNotifier.value = _pending.length;

    if (!_isProcessing) {
      _drain(processor);
    }
    return valid.length;
  }

  Future<void> _drain(Future<void> Function(String path) processor) async {
    if (_isProcessing) return;
    _isProcessing = true;
    try {
      while (_pending.isNotEmpty) {
        final nextPath = _pending.removeFirst();
        _activePath = nextPath;
        pendingCountNotifier.value = _pending.length;
        try {
          await processor(nextPath);
        } catch (e) {
          debugPrint('ShareExtractionQueue error for $nextPath: $e');
        } finally {
          _activePath = null;
        }
      }
    } finally {
      _isProcessing = false;
      _activePath = null;
      pendingCountNotifier.value = _pending.length;
    }
  }

  @visibleForTesting
  void clear() {
    _pending.clear();
    _isProcessing = false;
    _activePath = null;
    pendingCountNotifier.value = 0;
  }
}
