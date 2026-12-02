import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:testapp/backend/models/app_transaction.dart';

AppTransaction saved(DateTime date, {DateTime? createdAt}) =>
    AppTransaction.fromMap('t', {
      'type': 'income',
      'amount': 20,
      'label': 'Interest',
      'date': Timestamp.fromDate(date),
      if (createdAt != null) 'createdAt': Timestamp.fromDate(createdAt),
    });

void main() {
  test('a midnight entry made that day lists at the time it was saved', () {
    expect(
      saved(DateTime(2026, 12, 3), createdAt: DateTime(2026, 12, 3, 8, 7)).date,
      DateTime(2026, 12, 3, 8, 7),
    );
  });

  test('a back-dated entry stays on its own day', () {
    expect(
      saved(
        DateTime(2026, 11, 30),
        createdAt: DateTime(2026, 12, 3, 8, 7),
      ).date,
      DateTime(2026, 11, 30),
    );
  });

  test('an entry with its own time keeps it', () {
    expect(
      saved(
        DateTime(2026, 12, 3, 7, 30),
        createdAt: DateTime(2026, 12, 3, 8, 7),
      ).date,
      DateTime(2026, 12, 3, 7, 30),
    );
  });

  test('one still waiting to upload has no saved time yet, so it stays', () {
    expect(saved(DateTime(2026, 12, 3)).date, DateTime(2026, 12, 3));
  });
}
