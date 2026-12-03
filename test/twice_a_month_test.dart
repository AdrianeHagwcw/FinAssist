import 'package:flutter_test/flutter_test.dart';

import 'package:testapp/backend/models/bill.dart';

void main() {
  Bill twiceAMonth(
    DateTime first, {
    String id = 'b1',
    DateTime? endDate,
    DateTime? startDate,
    double? lastAmount,
    String? debtId,
  }) => Bill(
    id: id,
    name: 'Loan',
    amount: 1000,
    category: 'Bills',
    firstDueDate: first,
    recurrence: BillRecurrence.semiMonthly,
    endDate: endDate,
    startDate: startDate,
    lastAmount: lastAmount,
    debtId: debtId,
  );

  BillInstance date(
    Bill bill,
    DateTime due, {
    BillStatus status = BillStatus.unpaid,
    double amount = 1000,
    double amountPaid = 0,
    double carriedOver = 0,
    String? carriedInto,
  }) => BillInstance(
    id: billInstanceId(bill.id, due),
    billId: bill.id,
    name: bill.name,
    amount: amount,
    category: bill.category,
    dueDate: due,
    status: status,
    amountPaid: amountPaid,
    carriedOver: carriedOver,
    carriedInto: carriedInto,
  );

  group('twice a month falls once in each half of the month', () {
    test('from the 15th: the 15th and the 30th, the 28th in February', () {
      final bill = twiceAMonth(DateTime(2027, 1, 15));

      expect(bill.occurrencesIn(2027, 1), [
        DateTime(2027, 1, 15),
        DateTime(2027, 1, 30),
      ]);
      expect(bill.occurrencesIn(2027, 2), [
        DateTime(2027, 2, 15),
        DateTime(2027, 2, 28),
      ]);
    });

    test('from the 20th: the 5th and the 20th', () {
      final bill = twiceAMonth(DateTime(2027, 1, 20));

      // Nothing before the first date.
      expect(bill.occurrencesIn(2027, 1), [DateTime(2027, 1, 20)]);
      expect(bill.occurrencesIn(2027, 2), [
        DateTime(2027, 2, 5),
        DateTime(2027, 2, 20),
      ]);
    });

    test('from the 31st: the 15th and the last day, every month', () {
      final bill = twiceAMonth(DateTime(2027, 1, 31));

      expect(bill.occurrencesIn(2027, 1), [DateTime(2027, 1, 31)]);
      expect(bill.occurrencesIn(2027, 2), [
        DateTime(2027, 2, 15),
        DateTime(2027, 2, 28),
      ]);
      expect(bill.occurrencesIn(2027, 4), [
        DateTime(2027, 4, 15),
        DateTime(2027, 4, 30),
      ]);
    });

    test('from the 16th: the 1st and the 16th', () {
      final bill = twiceAMonth(DateTime(2027, 1, 16));

      expect(bill.occurrencesIn(2027, 3), [
        DateTime(2027, 3, 1),
        DateTime(2027, 3, 16),
      ]);
    });

    test('from the 14th: the 29th in a leap February', () {
      final bill = twiceAMonth(DateTime(2028, 1, 14));

      expect(bill.occurrencesIn(2028, 2), [
        DateTime(2028, 2, 14),
        DateTime(2028, 2, 29),
      ]);
    });

    test('payment numbers count the same dates', () {
      final first = DateTime(2027, 1, 20);

      expect(
        [
          for (var n = 1; n <= 5; n++)
            lastDueDateFor(first, BillRecurrence.semiMonthly, n),
        ],
        [
          DateTime(2027, 1, 20),
          DateTime(2027, 2, 5),
          DateTime(2027, 2, 20),
          DateTime(2027, 3, 5),
          DateTime(2027, 3, 20),
        ],
      );
    });
  });

  group('saved twice-a-month schedules are lined up once', () {
    final today = DateTime(2026, 12, 4);

    test('an old date still to come and untouched is taken away', () {
      final bill = twiceAMonth(DateTime(2026, 11, 20));
      final repair = twiceAMonthRepair(bill, [
        // Made the old way: the 20th and the month's last day.
        date(bill, DateTime(2026, 11, 20), status: BillStatus.paid),
        date(bill, DateTime(2026, 11, 30)),
        date(bill, DateTime(2026, 12, 20)),
        date(bill, DateTime(2026, 12, 31)),
      ], today: today);

      // Nov 30 is past: it stays owed as it was. Dec 20 is still a date.
      expect(repair.removeIds, [
        billInstanceId(bill.id, DateTime(2026, 12, 31)),
      ]);
      expect(repair.endDate, isNull);
      expect(repair.amounts, isEmpty);
    });

    test('an old date anything was done with stays as a record', () {
      final bill = twiceAMonth(DateTime(2026, 11, 20));
      final repair = twiceAMonthRepair(bill, [
        date(
          bill,
          DateTime(2026, 12, 31),
          status: BillStatus.partial,
          amountPaid: 300,
        ),
        date(bill, DateTime(2027, 1, 31), carriedOver: 200),
        date(bill, DateTime(2027, 2, 28), carriedInto: 'later'),
      ], today: today);

      expect(repair.isEmpty, isTrue);
    });

    test('a schedule from the 15th or earlier has nothing to change', () {
      final bill = twiceAMonth(DateTime(2026, 11, 15));
      final repair = twiceAMonthRepair(bill, [
        date(bill, DateTime(2026, 12, 15)),
        date(bill, DateTime(2026, 12, 30)),
      ], today: today);

      expect(repair.isEmpty, isTrue);
    });

    test('a plan gets its real last date and last amount', () {
      // A 15th/30th plan of four, saved with its last date run on into
      // March; its last payment was made asking for the usual amount.
      final bill = twiceAMonth(
        DateTime(2027, 1, 15),
        debtId: 'loan',
        endDate: DateTime(2027, 3, 2),
        lastAmount: 500,
      );
      final repair = twiceAMonthRepair(
        bill,
        [date(bill, DateTime(2027, 2, 15)), date(bill, DateTime(2027, 2, 28))],
        today: today,
        planEnd: DateTime(2027, 2, 28),
      );

      expect(repair.endDate, DateTime(2027, 2, 28));
      expect(repair.amounts, {
        billInstanceId(bill.id, DateTime(2027, 2, 28)): 500.0,
      });
      expect(repair.removeIds, isEmpty);
    });

    test('a last amount changed by hand is left alone', () {
      final bill = twiceAMonth(
        DateTime(2027, 1, 15),
        debtId: 'loan',
        endDate: DateTime(2027, 2, 28),
        lastAmount: 500,
      );
      final repair = twiceAMonthRepair(
        bill,
        [date(bill, DateTime(2027, 2, 28), amount: 750)],
        today: today,
        planEnd: DateTime(2027, 2, 28),
      );

      expect(repair.isEmpty, isTrue);
    });

    test('a date past the plan\'s real end is taken away', () {
      final bill = twiceAMonth(
        DateTime(2027, 1, 20),
        debtId: 'loan',
        endDate: DateTime(2027, 3, 7),
      );
      final repair = twiceAMonthRepair(
        bill,
        [date(bill, DateTime(2027, 3, 5)), date(bill, DateTime(2027, 3, 20))],
        today: today,
        planEnd: DateTime(2027, 3, 5),
      );

      expect(repair.endDate, DateTime(2027, 3, 5));
      expect(repair.removeIds, [
        billInstanceId(bill.id, DateTime(2027, 3, 20)),
      ]);
    });

    test('payments made before tracking move the first date', () {
      final bill = twiceAMonth(
        DateTime(2027, 1, 15),
        debtId: 'loan',
        startDate: DateTime(2027, 3, 2),
      );
      final repair = twiceAMonthRepair(
        bill,
        const [],
        today: today,
        planStart: DateTime(2027, 2, 28),
      );

      expect(repair.startDate, DateTime(2027, 2, 28));
    });

    test('every other schedule is left alone', () {
      final monthly = Bill(
        id: 'rent',
        name: 'Rent',
        amount: 1000,
        category: 'Bills',
        firstDueDate: DateTime(2026, 11, 20),
        recurrence: BillRecurrence.monthly,
      );

      expect(
        twiceAMonthRepair(
          monthly,
          [date(monthly, DateTime(2026, 12, 31))],
          today: today,
          planEnd: DateTime(2027, 1, 1),
        ).isEmpty,
        isTrue,
      );
    });
  });
}
