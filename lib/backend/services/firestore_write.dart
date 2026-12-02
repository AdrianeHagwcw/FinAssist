import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'sync_status.dart';

/// Starts a Firestore write without waiting for the server to confirm it.
///
/// Firestore applies the change to its local cache immediately (so streams
/// update right away) and queues it for the server. Awaiting the returned
/// future would hang while offline, so callers should not wait on it.
void commitFirestoreWrite(Future<void> write, String description) {
  SyncStatus.changed();
  write.catchError((Object error) {
    debugPrint('Firestore write failed ($description): $error');
    // A server transaction fails offline instead of waiting; it is tried
    // again later, so nothing was refused or undone.
    if (!isOfflineFirestoreError(error)) SyncStatus.refused();
  });
}

/// Whether [error] only means the server could not be reached.
bool isOfflineFirestoreError(Object error) =>
    error is FirebaseException &&
    const {
      'unavailable',
      'deadline-exceeded',
      'network-request-failed',
    }.contains(error.code);
