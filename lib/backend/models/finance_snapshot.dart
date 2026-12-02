import 'app_transaction.dart';
import 'account_audit_log.dart';
import 'bill.dart';
import 'debt.dart';
import 'goal.dart';
import 'safe_to_spend.dart';
import 'wallet.dart';
import '../utils/ph_time.dart';

/// The user's own records, as the phone has them: what the assistant answers
/// from. Because it is read from the saved copy, answers work offline too.
class FinanceSnapshot {
  const FinanceSnapshot({
    required this.now,
    this.wallets = const [],
    this.transactions = const [],
    this.bills = const [],
    this.goals = const [],
    this.debts = const [],
    this.auditLogs = const [],
    this.incomeFrequency,
    this.usualIncome,
    this.lastIncomeAt,
    this.periodBudget,
  });

  final DateTime now;
  final List<Wallet> wallets;
  final List<AppTransaction> transactions;

  /// Bills not yet settled, this month and next.
  final List<BillInstance> bills;
  final List<Goal> goals;
  final List<Debt> debts;
  final List<AccountAuditLog> auditLogs;

  /// Legacy fields retained so older callers still deserialize safely. They
  /// are not used by current calculations.
  final String? incomeFrequency;
  final double? usualIncome;

  /// Legacy field retained for older callers. Current periods use calendar
  /// months and do not read this value.
  final DateTime? lastIncomeAt;

  final double? periodBudget;

  DateTime get today => DateTime(now.year, now.month, now.day);

  /// The same records, looked at from [moment], such as when a question is
  /// asked long after they were read.
  FinanceSnapshot at(DateTime moment) => FinanceSnapshot(
    now: moment,
    wallets: wallets,
    transactions: transactions,
    bills: bills,
    goals: goals,
    debts: debts,
    auditLogs: auditLogs,
    incomeFrequency: incomeFrequency,
    usualIncome: usualIncome,
    lastIncomeAt: lastIncomeAt,
    periodBudget: periodBudget,
  );

  /// The calendar month today falls in. Saved pay schedules no longer drive
  /// spending forecasts or Safe to Spend calculations.
  PayPeriod get period => payPeriodFor(null, now: now);

  double get walletBalance => totalWalletBalance(wallets);

  double get goalSavings => totalSetAside(goals);

  double get goalSavingsInSpendingWallets =>
      totalSetAsideInSpendingWallets(goals, wallets);

  /// Today's Safe to Spend, worked out exactly as the Home card does.
  SafeToSpend get safeToSpend {
    final period = this.period;
    return SafeToSpend(
      walletBalance: walletBalance,
      billsDue: billsDueBefore(bills, period.end),
      goalSavings: goalSavingsInSpendingWallets,
      spentToday: spentToday,
      daysLeft: period.daysLeft(now),
      periodBudget: periodBudget,
      periodSpent: discretionarySpending(
        transactions,
        from: period.start,
        until: _todayStarted.add(const Duration(days: 1)),
      ),
      periodLengthDays: period.end.difference(period.start).inDays,
    );
  }

  /// The moment today began in the Philippines, as Home counts it, whatever
  /// time zone the phone is set to. [now] reads as a Philippine clock.
  DateTime get _todayStarted => philippineDayStart(now);

  /// Spent today, not counting bill payments or money lent.
  double get spentToday => discretionarySpending(
    transactions,
    from: _todayStarted,
    until: _todayStarted.add(const Duration(days: 1)),
  );

  /// What the user usually spends in a day, by choice: the last 30 days, or
  /// fewer for a newer account. Bill payments and money lent are left out.
  double get usualDailySpending {
    DateTime? first;
    for (final transaction in transactions) {
      if (transaction.type != TransactionType.expense) continue;
      if (first == null || transaction.date.isBefore(first)) {
        first = transaction.date;
      }
    }
    if (first == null) return 0;

    final monthAgo = today.subtract(const Duration(days: 30));
    final firstDay = DateTime(first.year, first.month, first.day);
    final from = firstDay.isAfter(monthAgo) ? firstDay : monthAgo;
    final days = today.difference(from).inDays + 1;
    final spent = discretionarySpending(
      transactions,
      from: from,
      until: today.add(const Duration(days: 1)),
    );
    return spent / (days < 1 ? 1 : days);
  }
}
