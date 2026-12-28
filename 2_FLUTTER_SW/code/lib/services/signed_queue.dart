import 'dart:typed_data';

/// One signed line from the device, waiting for the backend.
class QueuedLine {
  const QueuedLine({required this.id, required this.line});

  final int id;
  final Uint8List line;
}

/// Signed lines saved on the phone until the backend has them.
abstract interface class SignedQueue {
  Future<void> cleanUp();
  Future<QueuedLine?> nextQueued();
  Future<void> markSent(int id, String result);
  Future<void> markRejected(int id, String result);
  Future<void> recordFailure(int id, String result);
}

/// What a queue did with a signed line.
enum EnqueueResult {
  /// Saved as a new line.
  stored,

  /// The same line (same device, ID and bytes) is already saved, or was
  /// already finished.
  duplicate,

  /// A line that is still queued has the same device and ID but different
  /// bytes. The new line is NOT saved.
  conflict,
}
