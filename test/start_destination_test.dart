import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:testapp/frontend/screens/splash_screen.dart';

class _Session extends Fake implements FirebaseAuth {
  User? user;

  @override
  User? get currentUser => user;

  @override
  Stream<User?> authStateChanges() => Stream.value(user);
}

class _User extends Fake implements User {
  _User(this.refresh);

  final Future<void> Function() refresh;

  @override
  Future<void> reload() => refresh();

  // Unverified, so a test that gets past the refresh stops before the
  // profile, which needs Firestore.
  @override
  bool get emailVerified => false;
}

void main() {
  test('a session cleared during failed refresh opens login', () async {
    final session = _Session();
    session.user = _User(() async {
      session.user = null;
      throw FirebaseAuthException(code: 'user-token-expired');
    });

    expect(
      await resolveStartDestination(auth: session),
      StartDestination.signedOut,
    );
  });

  test('offline, the session saved on the phone opens the app', () async {
    final session = _Session();
    session.user = _User(
      () async => throw FirebaseAuthException(code: 'network-request-failed'),
    );

    // Past the refresh: the saved copy says the email still needs checking.
    expect(
      await resolveStartDestination(auth: session),
      StartDestination.verifyEmail,
    );
  });

  testWidgets('a refresh that never answers does not hold the app', (
    tester,
  ) async {
    final session = _Session();
    session.user = _User(() => Completer<void>().future);

    StartDestination? destination;
    resolveStartDestination(auth: session).then((d) => destination = d);
    await tester.pump(sessionRefreshLimit - const Duration(seconds: 1));
    expect(destination, isNull);
    await tester.pump(const Duration(seconds: 1));
    expect(destination, StartDestination.verifyEmail);
  });

  test(
    'any other refresh error with a retained session offers retry',
    () async {
      final session = _Session();
      final error = FirebaseAuthException(code: 'internal-error');
      session.user = _User(() async => throw error);

      await expectLater(
        resolveStartDestination(auth: session),
        throwsA(same(error)),
      );
    },
  );

  test('a session cleared during successful refresh opens login', () async {
    final session = _Session();
    session.user = _User(() async => session.user = null);

    expect(
      await resolveStartDestination(auth: session),
      StartDestination.signedOut,
    );
  });
}
