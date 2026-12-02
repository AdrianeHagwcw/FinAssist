import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:testapp/backend/services/firestore_write.dart';
import 'package:testapp/backend/services/sync_status.dart';
import 'package:testapp/frontend/theme/app_theme.dart';
import 'package:testapp/frontend/widgets/sync_status_line.dart';

Future<void> pumpLine(WidgetTester tester) => tester.pumpWidget(
  MaterialApp(
    theme: AppTheme.light,
    home: const Scaffold(body: SyncStatusLine()),
  ),
);

void main() {
  tearDown(SyncStatus.stop);

  testWidgets('changes that upload at once are never mentioned', (
    tester,
  ) async {
    await pumpLine(tester);
    SyncStatus.start(online: Stream.value(true), waitForUploads: () async {});
    SyncStatus.changed();
    await tester.pump(const Duration(seconds: 2));

    expect(SyncStatus.state.value, SyncState.quiet);
    expect(find.byKey(const Key('sync-status')), findsNothing);
  });

  testWidgets('offline, then back online: uploading, all saved, then quiet', (
    tester,
  ) async {
    final connection = StreamController<bool>();
    addTearDown(connection.close);
    final uploads = Completer<void>();
    await pumpLine(tester);
    SyncStatus.start(
      online: connection.stream,
      waitForUploads: () => uploads.future,
    );

    connection.add(false);
    await tester.pump(const Duration(seconds: 2));
    expect(SyncStatus.state.value, SyncState.offline);
    expect(find.textContaining("You're offline."), findsOneWidget);

    connection.add(true);
    await tester.pump();
    await tester.pump(); // the line redraws on the frame after the news
    expect(SyncStatus.state.value, SyncState.uploading);
    expect(find.textContaining('Uploading'), findsOneWidget);

    uploads.complete();
    await tester.pump();
    await tester.pump();
    expect(SyncStatus.state.value, SyncState.uploaded);
    expect(find.text('All changes are saved to your account.'), findsOneWidget);

    await tester.pump(SyncStatus.doneFor);
    expect(SyncStatus.state.value, SyncState.quiet);
    expect(find.byKey(const Key('sync-status')), findsNothing);
  });

  testWidgets('a refused change shows until the next change', (tester) async {
    await pumpLine(tester);
    SyncStatus.start(online: Stream.value(true), waitForUploads: () async {});
    await tester.pump();

    SyncStatus.refused();
    await tester.pump();
    expect(SyncStatus.state.value, SyncState.failed);
    expect(find.textContaining("couldn't be saved"), findsOneWidget);

    SyncStatus.changed();
    await tester.pump(const Duration(seconds: 2));
    expect(SyncStatus.state.value, SyncState.quiet);
  });

  testWidgets('a later change waits for everything, earlier ones included', (
    tester,
  ) async {
    final first = Completer<void>();
    final second = Completer<void>();
    final waits = [first, second];
    SyncStatus.start(
      online: Stream.value(true),
      waitForUploads: () => waits.removeAt(0).future,
    );
    await tester.pump(const Duration(seconds: 2));
    expect(SyncStatus.state.value, SyncState.uploading);

    SyncStatus.changed();
    first.complete();
    await tester.pump();
    expect(
      SyncStatus.state.value,
      SyncState.uploading,
      reason: 'the newer change has not reached the account yet',
    );

    second.complete();
    await tester.pump();
    expect(SyncStatus.state.value, SyncState.uploaded);
    await tester.pump(SyncStatus.doneFor);
  });

  test('an old screen closing late leaves the new watch running', () {
    final oldShell = Object();
    final newShell = Object();
    SyncStatus.start(
      owner: oldShell,
      online: Stream.value(true),
      waitForUploads: () async {},
    );
    SyncStatus.start(
      owner: newShell,
      online: Stream.value(true),
      waitForUploads: () async {},
    );
    SyncStatus.stop(owner: oldShell);

    SyncStatus.refused();
    expect(SyncStatus.state.value, SyncState.failed);
  });

  testWidgets('only a refusal says a change was undone, not being offline', (
    tester,
  ) async {
    SyncStatus.start(online: Stream.value(true), waitForUploads: () async {});
    FirebaseException failure(String code) =>
        FirebaseException(plugin: 'cloud_firestore', code: code);

    commitFirestoreWrite(Future.error(failure('unavailable')), 'offline');
    await tester.pump(const Duration(seconds: 2));
    expect(SyncStatus.state.value, isNot(SyncState.failed));

    commitFirestoreWrite(Future.error(failure('permission-denied')), 'refused');
    await tester.pump();
    expect(SyncStatus.state.value, SyncState.failed);
  });

  test('signed out, nothing is watched', () {
    SyncStatus.changed();
    SyncStatus.refused();
    expect(SyncStatus.state.value, SyncState.quiet);
  });
}
