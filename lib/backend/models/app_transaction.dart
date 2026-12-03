import 'package:cloud_firestore/cloud_firestore.dart';

import '../utils/categories.dart';
import '../utils/ph_time.dart';

/// What a transaction does to the money in a wallet.
enum TransactionType {
  expense('Expense'),
  income('Income'),
  transfer('Transfer'),

  /// Money claimed for a goal, or released from one. The money never moves:
  /// it stays in the wallet it was in, so nothing is earned, spent, or
  /// transferred. The row exists so Transactions can say what happened.
  goal('Goal'),

  /// Savings recorded as already at the bank, or removed as a mistake. No
  /// money moves between wallets and nothing is earned or spent. The row
  /// exists so Transactions shows what happened to the savings.
  savings('Savings');

  const TransactionType(this.label);

  final String label;

  /// The word transaction history uses for this kind. A transfer's row goes
  /// further and names its direction, but this is the fallback when the two
  /// wallets are not known.
  String get flowLabel => switch (this) {
    TransactionType.income => 'Inflow',
    TransactionType.expense => 'Outflow',
    TransactionType.transfer => 'Transfer',
    TransactionType.goal => 'Goal',
    TransactionType.savings => 'Savings',
  };

  /// Reads a stored type name, falling back to [expense] for unknown values.
  static TransactionType fromName(String? name) {
    return TransactionType.values.firstWhere(
      (type) => type.name == name,
      orElse: () => TransactionType.expense,
    );
  }
}

/// A payment made ahead: money out dated on a later due date than today, by
/// the Philippine calendar. Lists fold these away so a run of them never sits
/// above what really happened today.
bool isPaidAhead(AppTransaction transaction, {DateTime? now}) {
  if (transaction.type != TransactionType.expense) return false;
  final today = philippineTime(now ?? DateTime.now());
  return !transaction.date.isBefore(
    philippineDayStart(DateTime(today.year, today.month, today.day + 1)),
  );
}

/// What a payment of an installment plan reads as in a list of transactions,
/// instead of the bill category it is counted under.
const String installmentPaymentLabel = 'Installment Payment';

/// What a payment of borrowed money — a debt or loan — reads as in a list of
/// transactions, instead of the bill category it is counted under.
const String debtPaymentLabel = 'Debt Payment';

/// What putting money into a goal reads as in a list of transactions. The
/// money stays in its wallet and only becomes claimed by the goal.
const String goalDepositLabel = 'Goal Deposit';

/// What taking money back out of a goal reads as, including when the goal is
/// cancelled and everything it held is released.
const String goalWithdrawalLabel = 'Goal Withdrawal';

/// What savings recorded as already at the bank read as: no wallet gave it.
const String savingsAddedLabel = 'Savings Added';

/// What savings deleted as a mistake read as: its money went to no wallet.
const String savingsRemovedLabel = 'Savings Removed';

/// One entry in `users/{uid}/transactions`: an expense, an income, or a
/// transfer between two wallets.
///
/// [amount] is always positive; the direction comes from [type]. Use
/// [balanceDeltaFor] rather than the raw amount when touching a balance.
class AppTransaction {
  const AppTransaction({
    required this.id,
    required this.type,
    required this.amount,
    required this.label,
    required this.date,
    this.walletId,
    this.toWalletId,
    this.note,
    this.isLegacy = false,
    this.billInstanceId,
    this.debtId,
    this.goalId,
    this.interest = 0,
    this.taxWithheld = 0,
    this.installmentPayment = false,
    this.loanPayment = false,
    this.internalTransfer,
  });

  /// Reads a stored transaction document.
  ///
  /// [label] also accepts the older `category` and `source` field names so
  /// records copied over from `expenses` and `dailyIncomeTransactions` are
  /// readable without being rewritten.
  factory AppTransaction.fromMap(String id, Map<String, dynamic>? data) {
    final map = data ?? const <String, dynamic>{};
    final type = TransactionType.fromName(_asString(map['type']));
    final label =
        _asString(map['label']) ??
        _asString(map['category']) ??
        _asString(map['source']) ??
        type.label;

    return AppTransaction(
      id: id,
      type: type,
      amount: _asDouble(map['amount']).abs(),
      label: label,
      date: _listedAt(_asDate(map['date']), _asDate(map['createdAt'])),
      walletId: _asString(map['walletId']),
      toWalletId: _asString(map['toWalletId']),
      note: _asString(map['note']),
      isLegacy: map['legacy'] == true,
      billInstanceId: _asString(map['billInstanceId']),
      debtId: _asString(map['debtId']),
      goalId: _asString(map['goalId']),
      interest: _asDouble(map['interest']).abs(),
      taxWithheld: _asDouble(map['taxWithheld']).abs(),
      installmentPayment: map['installmentPayment'] == true,
      loanPayment: map['loanPayment'] == true,
      internalTransfer: map['isInternalTransfer'] is bool
          ? map['isInternalTransfer'] as bool
          : null,
    );
  }

  /// When a record is listed. A date picked from a calendar was saved at
  /// midnight; when it was entered on that same day, the moment it was saved
  /// is used instead, so it lists with that day's entries in the order they
  /// were made rather than below them. Nothing stored changes.
  static DateTime _listedAt(DateTime? stored, DateTime? created) {
    if (stored == null) return created ?? DateTime.now();
    final midnight = stored == DateTime(stored.year, stored.month, stored.day);
    final sameDay =
        created != null &&
        created.year == stored.year &&
        created.month == stored.month &&
        created.day == stored.day;
    return midnight && sameDay ? created : stored;
  }

  final String id;
  final TransactionType type;

  /// Always positive. See [balanceDeltaFor] for the signed effect.
  final double amount;

  /// Category for an expense, source for an income, "Transfer" otherwise.
  /// A goal movement keeps its own words here: "Goal Deposit" or
  /// "Goal Withdrawal".
  final String label;
  final DateTime date;

  /// Wallet the money leaves (expense, transfer) or lands in (income).
  ///
  /// Null for records brought over from the old collections, which have no
  /// wallet and so must not change any balance.
  final String? walletId;

  /// Wallet the money lands in. Transfers only.
  final String? toWalletId;
  final String? note;

  /// True for records copied from the pre-wallet collections during the
  /// one-time migration. They are shown in history but never counted into a
  /// wallet balance, so nothing is double counted.
  final bool isLegacy;

  /// Set when this expense is a bill payment, naming the bill occurrence it
  /// paid. Bill payments are planned spending, so they are kept out of what
  /// the user spent "today", and undoing one has to update the bill too.
  final String? billInstanceId;

  bool get isBillPayment => billInstanceId != null;

  /// Set when money moved because of a loan: borrowed money arriving, money
  /// lent out, or a repayment coming back. That money is neither earnings nor
  /// everyday spending, so it is left out of both.
  final String? debtId;

  bool get isDebtMovement => debtId != null;

  /// Set when this entry records money becoming claimed by a goal, or
  /// released from one, naming the goal. Nothing moves: the money stays in
  /// its wallet, so the row is a record of the claim, not of a transfer.
  final String? goalId;

  bool get isGoalMovement => type == TransactionType.goal;

  /// Savings added as already there, or removed: a record, not a movement.
  bool get isSavingsRecord => type == TransactionType.savings;

  /// Money let go from a goal, rather than set aside for it.
  bool get isGoalWithdrawal => isGoalMovement && label == goalWithdrawalLabel;

  /// The part of an installment payment that is interest: what borrowing
  /// costs on top of the amount borrowed. It is still spending, only in its
  /// own category, the way an accountant splits a loan payment into the
  /// amount paid back and the interest. Zero for everything else.
  final double interest;

  /// The 20% tax the bank withheld from interest income, on top of
  /// [amount], which is what came in. Zero for everything else, and for
  /// interest recorded before the tax was counted.
  final double taxWithheld;

  /// True when this expense paid one scheduled payment of a loan or an
  /// installment plan.
  ///
  /// The money leaves the same wallet for the same amount either way, and
  /// Reports still counts it under its [label]; only what a list calls it
  /// changes, because "Bills" says nothing about which bill was paid.
  final bool installmentPayment;

  bool get isInstallmentPayment => installmentPayment;

  /// True when the plan behind [installmentPayment] is borrowed money — a
  /// debt or loan — rather than something bought on installment. The row then
  /// reads "Debt Payment".
  final bool loanPayment;

  /// True when this entry only touched the user's own money: a move between
  /// wallets, or a goal claiming or releasing what a wallet already held.
  ///
  /// It is kept apart from [type] so a row can say "Deposit", "Withdrawal" or
  /// "Goal Deposit" while accounting still treats it as an internal move,
  /// never income or spending. Older records have no stored flag; a transfer
  /// was always one.
  final bool? internalTransfer;

  bool get isInternalTransfer =>
      internalTransfer ??
      (type == TransactionType.transfer ||
          type == TransactionType.goal ||
          type == TransactionType.savings);

  /// What a list calls this transaction: what it paid, rather than the
  /// category it is grouped under.
  String get title => loanPayment
      ? debtPaymentLabel
      : installmentPayment
      ? installmentPaymentLabel
      : label;

  /// Where this expense's money went, by category: the payment under its
  /// own label, and any interest in it under Interest. Together they add up
  /// to [amount], so a split payment is never counted twice.
  List<MapEntry<String, double>> get spendingParts {
    final share = interest.clamp(0.0, amount).toDouble();
    return [
      if (amount - share > 0.005) MapEntry(label, amount - share),
      if (share > 0.005) MapEntry(interestCategory, share),
    ];
  }

  /// How this transaction changes the balance of [walletId].
  double get sourceDelta {
    if (walletId == null) return 0;
    return switch (type) {
      TransactionType.income => amount,
      // A goal claims or releases money already in the wallet, and a savings
      // row only records what was there. No peso arrives or leaves.
      TransactionType.goal || TransactionType.savings => 0,
      _ => -amount,
    };
  }

  /// How this transaction changes the balance of [toWalletId].
  double get destinationDelta {
    if (toWalletId == null || type != TransactionType.transfer) return 0;
    return amount;
  }

  /// How this transaction changes the balance of the wallet [id].
  ///
  /// A transfer touches two wallets, so both sides are added: moving money to
  /// and from the same wallet nets out to zero.
  double balanceDeltaFor(String id) {
    var delta = 0.0;
    if (walletId == id) delta += sourceDelta;
    if (toWalletId == id) delta += destinationDelta;
    return delta;
  }

  /// Whether this transaction belongs in the history of the wallet [id].
  bool involvesWallet(String id) => walletId == id || toWalletId == id;

  static String? _asString(Object? value) {
    if (value is! String) return null;
    return value.isEmpty ? null : value;
  }

  static double _asDouble(Object? value) => value is num ? value.toDouble() : 0;

  static DateTime? _asDate(Object? value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }
}
