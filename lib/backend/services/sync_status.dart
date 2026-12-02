import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'connection_status.dart';

/// How far the user's changes have got.
enum SyncState {
  /// Nothing to say: online, and every change has reached the account.
  quiet,

  /// No connection. What shows is what is saved on this phone.
  offline,

  /// Saved on this phone, still on its way to the account.
  uploading,

  /// The changes that were waiting have all reached the account.
  uploaded,

  /// The account refused a change, so it was undone.
  failed,
}

/// Watches whether changes have reached the user's account.
///
/// Firestore saves every change on the phone first, keeps it through restarts
/// and uploads it by itself once it can, each record under its own id, so
/// nothing is sent twice. This only reports how far that has got; it moves
/// nothing itself.
class SyncStatus {
  SyncStatus._();

  static final state = ValueNotifier<SyncState>(SyncState.quiet);

  /// Changes that reach the account within this time are never mentioned.
  static const quietFor = Duration(seconds: 1);

  /// How long "all saved" stays before the line goes away.
  static const doneFor = Duration(seconds: 4);

  static StreamSubscription<bool>? _connection;
  static Object? _owner;
  static Future<void> Function() _waitForUploads = _firestoreUploads;
  static bool _online = true;
  static bool _waiting = false;
  static bool _done = false;
  static bool _failed = false;
  static int _round = 0;
  static Timer? _reveal;
  static Timer? _fade;

  static Future<void> _firestoreUploads() =>
      FirebaseFirestore.instance.waitForPendingWrites();

  /// Starts watching for the signed-in account, for [owner]. Tests give
  /// their own connection and uploads.
  static void start({
    Object? owner,
    Stream<bool>? online,
    Future<void> Function()? waitForUploads,
  }) {
    stop();
    _owner = owner;
    _waitForUploads = waitForUploads ?? _firestoreUploads;
    _connection = (online ?? deviceOnlineStatus()).listen((value) {
      _online = value;
      _show();
    }, onError: (Object _) {});
    // Changes saved before now, even before the app was last closed, may
    // still be waiting.
    changed();
  }

  /// Stops watching, as when the account signs out. With [owner], only the
  /// watch that owner started: the screen of an account just left can close
  /// after the next account's screen has started its own.
  static void stop({Object? owner}) {
    if (owner != null && owner != _owner) return;
    _owner = null;
    _connection?.cancel();
    _connection = null;
    _round++;
    _reveal?.cancel();
    _fade?.cancel();
    _online = true;
    _waiting = false;
    _done = false;
    _failed = false;
    state.value = SyncState.quiet;
  }

  /// A change was just saved on the phone.
  static void changed() {
    if (_connection == null) return;
    final round = ++_round;
    _failed = false;
    _done = false;
    _fade?.cancel();
    _reveal?.cancel();
    _reveal = Timer(quietFor, () {
      _waiting = true;
      _show();
    });
    Future.sync(
      _waitForUploads,
    ).then((_) => true, onError: (Object _) => false).then((reached) {
      // A later change started its own wait, which covers this one too.
      if (round != _round) return;
      _reveal?.cancel();
      final shown = _waiting;
      _waiting = false;
      if (shown && reached) {
        _done = true;
        _fade = Timer(doneFor, () {
          _done = false;
          _show();
        });
      }
      _show();
    });
    _show();
  }

  /// The account refused a change, and Firestore undid it on the phone.
  static void refused() {
    if (_connection == null) return;
    _failed = true;
    _show();
  }

  static void _show() {
    state.value = _failed
        ? SyncState.failed
        : !_online
        ? SyncState.offline
        : _waiting
        ? SyncState.uploading
        : _done
        ? SyncState.uploaded
        : SyncState.quiet;
  }
}
