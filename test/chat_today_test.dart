import 'package:flutter_test/flutter_test.dart';
import 'package:testapp/backend/models/app_transaction.dart';
import 'package:testapp/backend/models/finance_snapshot.dart';
import 'package:testapp/backend/models/safe_to_spend.dart';

AppTransaction spent(String id, double amount, DateTime at) => AppTransaction(
  id: id,
  type: TransactionType.expense,
  amount: amount,
  label: 'Food',
  date: at,
  walletId: 'cash',
);

void main() {
  test('the chat counts today from midnight in the Philippines, as Home', () {
    // Philippine midnight starting Dec 3 is 16:00 UTC on Dec 2.
    final transactions = [
      spent('late', 45, DateTime.utc(2026, 12, 2, 15, 59)),
      spent('today', 30, DateTime.utc(2026, 12, 2, 16, 1)),
    ];
    // 9 AM on Dec 3, read off a Philippine clock.
    final now = DateTime(2026, 12, 3, 9);

    final chat = FinanceSnapshot(now: now, transactions: transactions);
    final home = safeToSpendFrom(
      wallets: const [],
      transactions: transactions,
      bills: const [],
      goals: const [],
      now: now,
    );

    expect(chat.spentToday, 30);
    expect(chat.safeToSpend.spentToday, home.spentToday);
  });
}
