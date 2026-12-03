import 'package:cloud_firestore/cloud_firestore.dart';

import '../utils/ph_time.dart';
import 'app_transaction.dart';

/// Kind of money holder. Decides the wallet's icon and default name.
enum WalletType {
  cash('Cash', 'assets/icons/icons8-banknotes-96.png'),
  gcash('GCash', 'assets/icons/icons8-mobile-payment-96.png'),
  maya('Maya', 'assets/icons/icons8-wallet-96.png'),
  bank('Bank', 'assets/icons/bank-96.png'),
  ewallet('E-Wallet', 'assets/icons/icons8-wallet-96.png'),
  other('Other', 'assets/icons/icons8-money-box-96.png');

  const WalletType(this.label, this.iconAsset);

  final String label;

  /// Colored icon file for this wallet type.
  final String iconAsset;

  /// Reads a stored type name, falling back to [other] for unknown values.
  static WalletType fromName(String? name) {
    return WalletType.values.firstWhere(
      (type) => type.name == name,
      orElse: () => WalletType.other,
    );
  }
}

/// How often an account pays its interest. Banks differ, so besides the
/// usual ones the user can set any number of months, or every day, as
/// e-wallet savings such as GSave and Maya Savings pay.
class InterestPayout {
  const InterestPayout._(this.months);

  /// Every [months] months, from 1 to 12.
  const InterestPayout.everyMonths(int months) : this._(months);

  static const daily = InterestPayout._(0);
  static const monthly = InterestPayout._(1);
  static const quarterly = InterestPayout._(3);
  static const semiAnnual = InterestPayout._(6);
  static const yearly = InterestPayout._(12);

  /// The choices offered first; anything else is set under Custom.
  static const presets = [daily, monthly, quarterly, semiAnnual, yearly];

  /// Months between payments; 0 for every day.
  final int months;

  bool get isDaily => months == 0;
  bool get isPreset => presets.contains(this);
  bool get isValid => months >= 0 && months <= 12;

  /// Months between reminders. Interest paid daily is a few centavos at a
  /// time, so it is added once a month, as a bank statement shows it.
  int get remindEvery => isDaily ? 1 : months;

  /// "Every day", "Every month", "Every 6 months".
  String get label => switch (months) {
    0 => 'Every day',
    1 => 'Every month',
    12 => 'Every year',
    _ => 'Every $months months',
  };

  /// A short stable name, for keys and older saved records.
  String get id => switch (months) {
    0 => 'daily',
    1 => 'monthly',
    3 => 'quarterly',
    6 => 'semiAnnual',
    12 => 'yearly',
    _ => 'every$months',
  };

  /// Whether the reminder to add it comes on [day], the 1st of a month:
  /// every month, or every few months counted from January, so every 3
  /// months is January, April, July and October.
  bool remindsOn(DateTime day) =>
      day.day == 1 && (day.year * 12 + day.month - 1) % remindEvery == 0;

  /// Reads a saved record: the number of months, or the name an older
  /// version saved. Anything else starts on monthly, as most banks pay.
  static InterestPayout fromStored({Object? months, Object? name}) {
    if (months is num) {
      final payout = InterestPayout._(months.toInt());
      if (payout.isValid) return payout;
    }
    for (final preset in presets) {
      if (preset.id == name) return preset;
    }
    return monthly;
  }

  @override
  bool operator ==(Object other) =>
      other is InterestPayout && other.months == months;

  @override
  int get hashCode => months.hashCode;
}

/// The label every interest income is recorded under, wherever it is added.
const String interestIncomeLabel = 'Interest';

/// What a wallet is for.
///
/// Savings sit in their own records, so the balance the user sees is only
/// what is theirs to spend: savings are left out of the Available Balance
/// and out of Safe to Spend. [bills] is only read from wallets made before
/// bills were paid straight from cash and banks; it is spent like any other.
enum WalletPurpose {
  spending,
  bills('Bills', 'assets/icons/icons8-receipt-96.png'),
  savings('Savings', 'assets/icons/icons8-money-box-96.png');

  const WalletPurpose([this.defaultName, this.iconAsset]);

  /// The name given to the wallet the app creates for this purpose.
  final String? defaultName;

  /// Icon shown instead of the wallet type's own.
  final String? iconAsset;

  static WalletPurpose fromName(String? name) {
    return WalletPurpose.values.firstWhere(
      (purpose) => purpose.name == name,
      orElse: () => WalletPurpose.spending,
    );
  }
}

/// A wallet the user is adding during onboarding, before it is saved.
/// What a savings record is: where the money is kept, not what it is for.
/// A goal says what it is for, and claims part of a record through its own
/// saved amount.
enum SavingsKind {
  savingsDeposit(
    'Savings Deposit',
    "Earns interest. Taking money out follows your bank's rules.",
  ),
  demandDeposit('Demand Deposit', 'No interest. You can withdraw anytime.'),
  timeDeposit(
    'Time Deposit',
    'Earns interest, but stays locked until an end date. Taking it out '
        'early may cost you.',
  );

  const SavingsKind(this.label, this.hint);

  final String label;

  /// One line under the choice, so the difference is plain.
  final String hint;

  /// Money that cannot simply be withdrawn today. It is still savings, but
  /// it should never read as cash the user could spend this week.
  bool get isLockedAway => this == SavingsKind.timeDeposit;

  bool get isInterestBearing =>
      this == SavingsKind.timeDeposit || this == SavingsKind.savingsDeposit;

  /// Reads a stored name. Kinds from before these three are read as the
  /// closest one: government savings is locked like a time deposit, and
  /// anything else is a savings deposit.
  static SavingsKind fromName(String? name) {
    switch (name) {
      case 'demandDeposit':
        return SavingsKind.demandDeposit;
      case 'timeDeposit':
      case 'government':
        return SavingsKind.timeDeposit;
      default:
        return SavingsKind.savingsDeposit;
    }
  }
}

const maximumAnnualInterestRatePercent = 100.0;

bool isValidAnnualInterestRatePercent(double? rate) =>
    rate != null &&
    rate.isFinite &&
    rate >= 0 &&
    rate <= maximumAnnualInterestRatePercent;

/// The final tax banks withhold from interest earned on deposits: 20% on
/// savings and time deposits and on bank and e-wallet accounts, since
/// RA 12214 (CMEPA). Interest the user pays on a loan is not taxed so.
const double interestTaxRate = 0.20;

/// [amount] to the centavo.
double roundToCentavo(double amount) => (amount * 100).roundToDouble() / 100;

/// The tax withheld from [gross] interest, to the centavo.
double interestTax(double gross) =>
    roundToCentavo(roundToCentavo(gross) * interestTaxRate);

/// What reaches the account of [gross] interest once the tax is withheld:
/// the interest less the tax, so the two always add back to it.
double afterTax(double gross) =>
    roundToCentavo(roundToCentavo(gross) - interestTax(gross));

/// The tax withheld from interest when only what came in is known, as when
/// the user types what their bank paid: what came in is 80% of the
/// interest, so the tax is the rest.
double taxWithheldOn(double received) =>
    roundToCentavo(received / (1 - interestTaxRate) - received);

/// Where the money in [savings] goes back to when it is deleted, [total]
/// pesos in all. Each wallet gets what it put in, less what already came
/// back to it, the earliest first. Anything more, such as interest or money
/// that was there from the start, goes to the wallet that put in the most.
/// Only everyday wallets still in use get money back. Empty when none of
/// them ever put money in, so the user has to say where it goes.
Map<String, double> savingsReturns({
  required Wallet savings,
  required double total,
  required Iterable<AppTransaction> transactions,
  required Iterable<Wallet> wallets,
}) {
  final live = {
    for (final wallet in wallets)
      if (!wallet.archived && !wallet.isSetAside) wallet.id,
  };
  final moves =
      transactions
          .where((t) => t.type == TransactionType.transfer && !t.isLegacy)
          .toList()
        ..sort((a, b) => a.date.compareTo(b.date));
  final given = <String, double>{};
  for (final t in moves) {
    if (t.toWalletId == savings.id && t.walletId != null) {
      given[t.walletId!] = (given[t.walletId!] ?? 0) + t.amount;
    } else if (t.walletId == savings.id && t.toWalletId != null) {
      given[t.toWalletId!] = (given[t.toWalletId!] ?? 0) - t.amount;
    }
  }
  final givers = [
    for (final entry in given.entries)
      if (live.contains(entry.key) && entry.value > 0.005) entry,
  ];
  var left = roundToCentavo(total);
  if (givers.isEmpty || left <= 0.005) return const {};

  final back = <String, double>{};
  for (final giver in givers) {
    if (left <= 0.005) break;
    final share = roundToCentavo(giver.value < left ? giver.value : left);
    back[giver.key] = share;
    left = roundToCentavo(left - share);
  }
  if (left > 0.005) {
    final most = givers.reduce((a, b) => b.value > a.value ? b : a).key;
    back[most] = roundToCentavo((back[most] ?? 0) + left);
  }
  return back;
}

/// Whether money ever moved between [savings] and a wallet, either way. A
/// record whose money never touched a wallet may be one entered by mistake;
/// any other holds real money that came from or went to a wallet.
bool savingsTouchedWallets(
  Wallet savings,
  Iterable<AppTransaction> transactions,
) => transactions.any(
  (t) =>
      t.type == TransactionType.transfer &&
      !t.isLegacy &&
      ((t.walletId == savings.id && t.toWalletId != null) ||
          (t.toWalletId == savings.id && t.walletId != null)),
);

bool isEWalletType(WalletType type) =>
    type == WalletType.gcash ||
    type == WalletType.maya ||
    type == WalletType.ewallet;

bool isBankOrEWalletType(WalletType type) =>
    type == WalletType.bank || isEWalletType(type);

/// Estimates simple annual interest for one account. Returns null when the
/// balance or rate is unavailable or outside the supported range.
double? calculateAnnualInterestEstimate({
  required double? balance,
  required double? annualInterestRatePercent,
}) {
  final rate = annualInterestRatePercent;
  if (balance == null ||
      !balance.isFinite ||
      balance < 0 ||
      !isValidAnnualInterestRatePercent(rate)) {
    return null;
  }
  return balance * rate! / 100;
}

class WalletDraft {
  const WalletDraft({
    required this.type,
    required this.name,
    required this.startingBalance,
    this.id,
    this.receivesIncome = false,
    this.balanceRecorded = true,
    this.annualInterestRatePercent,
    this.interestPayout = InterestPayout.monthly,
    this.purpose = WalletPurpose.spending,
    this.savingsKind,
  });

  final WalletType type;
  final String? id;

  /// Custom name such as "BPI Savings"; defaults to the type label.
  final String name;
  final double startingBalance;

  /// Whether the user's main income is paid into this wallet.
  final bool receivesIncome;
  final bool balanceRecorded;
  final double? annualInterestRatePercent;

  /// How often the account pays its interest, which sets its reminders.
  final InterestPayout interestPayout;
  final WalletPurpose purpose;
  final String? savingsKind;

  double? get estimatedAnnualInterestIncome {
    if (!isBankOrEWalletType(type)) return null;
    return calculateAnnualInterestEstimate(
      balance: balanceRecorded ? startingBalance : null,
      annualInterestRatePercent: annualInterestRatePercent,
    );
  }

  WalletDraft copyWith({
    bool? receivesIncome,
    bool? balanceRecorded,
    double? annualInterestRatePercent,
    bool clearAnnualInterestRate = false,
    String? name,
    String? id,
  }) {
    return WalletDraft(
      id: id ?? this.id,
      type: type,
      name: name ?? this.name,
      startingBalance: startingBalance,
      receivesIncome: receivesIncome ?? this.receivesIncome,
      balanceRecorded: balanceRecorded ?? this.balanceRecorded,
      annualInterestRatePercent: clearAnnualInterestRate
          ? null
          : annualInterestRatePercent ?? this.annualInterestRatePercent,
      interestPayout: interestPayout,
      purpose: purpose,
      savingsKind: savingsKind,
    );
  }
}

/// Where a time deposit stands, worked out from its stored dates and status.
enum TimeDepositStatus {
  /// Not a time deposit at all.
  notTimeDeposit,

  /// Still inside its term. Money cannot be added or taken out.
  active,

  /// The maturity day has arrived; the money waits to be claimed or renewed.
  matured,

  /// Already claimed or renewed. The record stays for its history.
  closed,
}

/// A saved wallet, as stored in `users/{uid}/wallets`.
class Wallet {
  const Wallet({
    required this.id,
    required this.name,
    required this.type,
    required this.balance,
    required this.startingBalance,
    required this.receivesIncome,
    required this.archived,
    required this.sortOrder,
    this.hasRecordedBalance = true,
    this.annualInterestRatePercent,
    this.purpose = WalletPurpose.spending,
    this.savingsKind,
    this.maturityDate,
    this.depositStartDate,
    this.createdAt,
    this.interestPayout = InterestPayout.monthly,
    this.serviceCharge,
    this.principal,
    this.closedAt,
    this.renewedIntoId,
    this.maturityInterestRecorded = false,
  });

  /// Reads a stored wallet document.
  ///
  /// Every field falls back to a safe value, so one malformed record written
  /// by an older build can't break the whole wallet list.
  factory Wallet.fromMap(String id, Map<String, dynamic>? data) {
    final map = data ?? const <String, dynamic>{};
    final type = WalletType.fromName(_asString(map['type']));
    final name = _asString(map['name'])?.trim();
    final purpose = WalletPurpose.fromName(_asString(map['purpose']));
    final savingsKind = _asString(map['savingsKind']);
    final isTimeDeposit =
        purpose == WalletPurpose.savings &&
        SavingsKind.fromName(savingsKind) == SavingsKind.timeDeposit;

    return Wallet(
      id: id,
      name: name == null || name.isEmpty ? type.label : name,
      type: type,
      balance: _asDouble(map['balance']),
      hasRecordedBalance: map['balanceRecorded'] is bool
          ? map['balanceRecorded'] as bool
          : map['balance'] is num &&
                (map['balance'] as num).toDouble().isFinite,
      startingBalance: _asDouble(map['startingBalance']),
      receivesIncome: map['receivesIncome'] == true,
      archived: map['archived'] == true,
      sortOrder: _asDouble(map['sortOrder']).toInt(),
      annualInterestRatePercent: _asValidInterestRate(
        map['annualInterestRatePercent'],
      ),
      purpose: purpose,
      savingsKind: savingsKind,
      maturityDate: isTimeDeposit
          ? _asPhilippineCalendarDate(map['maturityDate'])
          : _asDate(map['maturityDate']),
      depositStartDate: isTimeDeposit
          ? _asPhilippineCalendarDate(map['depositStartDate'])
          : _asDate(map['depositStartDate']),
      createdAt: _asDate(map['createdAt']),
      interestPayout: InterestPayout.fromStored(
        months: map['interestPayoutMonths'],
        name: map['interestPayout'],
      ),
      serviceCharge:
          map['serviceCharge'] is num &&
              (map['serviceCharge'] as num).toDouble().isFinite &&
              (map['serviceCharge'] as num) > 0
          ? (map['serviceCharge'] as num).toDouble()
          : null,
      principal: _asNullablePositive(map['principal']),
      closedAt: _asDate(map['closedAt']),
      renewedIntoId: _asString(map['renewedIntoId']),
      maturityInterestRecorded: map['maturityInterestRecorded'] == true,
    );
  }

  final String id;
  final String name;
  final WalletType type;

  /// Current money in this wallet, kept in step with its transactions.
  final double balance;
  final bool hasRecordedBalance;

  /// What the wallet held when it was first added.
  final double startingBalance;

  /// Whether the user's main income is paid into this wallet.
  final bool receivesIncome;

  /// Archived wallets stay in Firestore so old transactions keep their name,
  /// but they are hidden from the wallet list and the total balance.
  final bool archived;

  /// Position in the wallet list, lowest first.
  final int sortOrder;
  final double? annualInterestRatePercent;

  /// What the wallet holds money for. Bills and savings wallets are money the
  /// user has already committed, so they are shown apart from spending money.
  final WalletPurpose purpose;
  final String? savingsKind;

  /// When an interest-bearing deposit started earning interest.
  final DateTime? depositStartDate;

  /// When the wallet record was created, when available.
  final DateTime? createdAt;

  /// When a time deposit or legacy government savings comes due.
  final DateTime? maturityDate;

  /// How often this account pays its interest.
  final InterestPayout interestPayout;

  /// The service charge last paid from this wallet to send money or pay a
  /// bill. A bank's or e-wallet's fee is the same each time, so it is filled
  /// in when the user adds one again. Null until one is used.
  final double? serviceCharge;

  /// The money placed when a time deposit was opened, kept apart from any
  /// interest. Null on older records, where the starting balance is used.
  final double? principal;

  /// When a time deposit was claimed or renewed. Null while it is open.
  final DateTime? closedAt;

  /// The time deposit this one was renewed into, when it was rolled over.
  final String? renewedIntoId;

  /// True once the interest earned at maturity has been written down, so a
  /// second app load never counts the same interest again.
  final bool maturityInterestRecorded;

  bool get isTimeDeposit =>
      purpose == WalletPurpose.savings &&
      savingsType == SavingsKind.timeDeposit;

  /// The original money placed. Older records only have [startingBalance].
  double get timeDepositPrincipal {
    final placed = principal;
    return placed != null && placed.isFinite && placed >= 0
        ? placed
        : startingBalance;
  }

  /// Whether this time deposit has been claimed or renewed already.
  bool get isClosedTimeDeposit =>
      isTimeDeposit && (closedAt != null || renewedIntoId != null);

  /// True while the term is running and the money cannot be touched.
  bool get isActiveTimeDeposit =>
      timeDepositStatusAt(DateTime.now()) == TimeDepositStatus.active;

  /// Where this record stands now. The stored dates win over any stale status
  /// field, so a record matures even if the app was never opened that day.
  TimeDepositStatus timeDepositStatusAt(DateTime now) {
    if (!isTimeDeposit) return TimeDepositStatus.notTimeDeposit;
    if (closedAt != null || renewedIntoId != null) {
      return TimeDepositStatus.closed;
    }
    final due = maturityDate;
    if (due == null) return TimeDepositStatus.active;
    final day = _dateOnly(due);
    final today = _dateOnly(philippineTime(now));
    return day.isAfter(today)
        ? TimeDepositStatus.active
        : TimeDepositStatus.matured;
  }

  /// The interest this deposit pays at maturity: the simple interest, less
  /// the 20% tax the bank withholds. Zero when the record has no usable rate
  /// or dates.
  double get timeDepositMaturityInterest =>
      afterTax(estimatedTimeDepositInterest() ?? 0);

  /// What the deposit is worth at maturity: original money plus the interest
  /// after tax.
  double get timeDepositMaturityValue =>
      timeDepositPrincipal + timeDepositMaturityInterest;

  /// Whether this account pays interest now and then, for the user to add as
  /// income when it comes: a bank or e-wallet with a rate, or a savings
  /// deposit. A time deposit pays at its end date instead, and cash and
  /// demand deposits earn nothing.
  bool get paysRegularInterest {
    final rate = annualInterestRatePercent;
    if (archived || earnsNoInterest || rate == null || rate <= 0) {
      return false;
    }
    return purpose == WalletPurpose.savings
        ? savingsType == SavingsKind.savingsDeposit
        : isBankOrEWallet;
  }

  /// About what one interest payment earns, at today's balance: the simple
  /// interest before the 20% tax. [afterTax] gives what reaches the account.
  /// Null when this account does not pay interest regularly.
  double? get interestPerPayout {
    if (!paysRegularInterest || balance <= 0) return null;
    final yearly = balance * annualInterestRatePercent! / 100;
    // One payment, or a month of daily ones: what comes between reminders.
    return yearly * interestPayout.remindEvery / 12;
  }

  /// True once that day has arrived and the money is still recorded here.
  /// The user still has to say what they did with it; nothing moves on its
  /// own, because FinAssist cannot see a real account.
  bool maturedBy(DateTime now) {
    final due = maturityDate;
    if (due == null || balance <= 0 || archived) return false;
    // A record already claimed or renewed is history, not a new maturity.
    if (closedAt != null || renewedIntoId != null) return false;
    final day = _dateOnly(due);
    final today = _dateOnly(philippineTime(now));
    return !day.isAfter(today);
  }

  /// The day this savings can be taken out, while that day is still ahead:
  /// a time deposit before its end date. Null for money that can be taken
  /// out now, or whose date is not recorded.
  DateTime? readyOn(DateTime now) {
    final due = maturityDate;
    if (!isLockedSavings || due == null) return null;
    final day = _dateOnly(due);
    if (!day.isAfter(_dateOnly(philippineTime(now)))) return null;
    // The recorded calendar day, kept in the phone's own midnight so it
    // reads back exactly as it was entered.
    return DateTime(due.year, due.month, due.day);
  }

  /// True for savings, whose money is kept rather than spent.
  bool get isSetAside => purpose == WalletPurpose.savings;

  bool get isDemandDeposit =>
      isSetAside && savingsType == SavingsKind.demandDeposit;

  /// Demand and savings deposits are separate records, not Cash in Bank
  /// choices. The user moves money between them and ordinary wallets.
  bool get isCashInBank =>
      isDemandDeposit || (!isSetAside && type != WalletType.cash);

  /// Savings the user cannot simply take out: a time deposit before its date,
  /// or money with SSS, GSIS or Pag-IBIG. Counting it with ordinary savings
  /// would promise money that is years away.
  bool get isLockedSavings =>
      purpose == WalletPurpose.savings &&
      SavingsKind.fromName(savingsKind).isLockedAway;

  SavingsKind get savingsType => SavingsKind.fromName(savingsKind);

  /// Cash and demand deposits earn nothing, whatever rate a record carries.
  bool get earnsNoInterest =>
      type == WalletType.cash ||
      (purpose == WalletPurpose.savings &&
          savingsType == SavingsKind.demandDeposit);

  bool get isMaturedTimeDeposit =>
      timeDepositStatusAt(DateTime.now()) == TimeDepositStatus.matured;

  double? estimatedTimeDepositInterest() {
    // A deposit filled by transfers from the user's wallets starts at zero
    // and holds its principal as its balance. The recorded principal wins.
    final principal = timeDepositPrincipal > 0 ? timeDepositPrincipal : balance;
    final rate = annualInterestRatePercent;
    final start = depositStartDate;
    final maturity = maturityDate;
    if (purpose != WalletPurpose.savings ||
        savingsType != SavingsKind.timeDeposit ||
        !hasRecordedBalance ||
        !balance.isFinite ||
        balance < 0 ||
        principal < 0 ||
        !principal.isFinite ||
        !isValidAnnualInterestRatePercent(rate) ||
        start == null ||
        maturity == null ||
        !_dateOnly(maturity).isAfter(_dateOnly(start))) {
      return null;
    }
    return calculateSimpleInterest(
      principal: principal,
      annualInterestRatePercent: rate!,
      days: calendarDaysBetween(start, maturity),
    );
  }

  /// The original money plus the interest after the 20% tax.
  double? estimatedMaturityValue() {
    final interest = estimatedTimeDepositInterest();
    return interest == null ? null : timeDepositPrincipal + afterTax(interest);
  }

  double? estimatedSavingsDepositInterest({
    required Iterable<AppTransaction> transactions,
    DateTime? asOf,
  }) {
    final start = depositStartDate;
    final rate = annualInterestRatePercent;
    if (purpose != WalletPurpose.savings ||
        savingsType != SavingsKind.savingsDeposit ||
        !hasRecordedBalance ||
        !balance.isFinite ||
        balance < 0 ||
        !isValidAnnualInterestRatePercent(rate) ||
        start == null) {
      return null;
    }

    final now = _dateOnly(asOf ?? DateTime.now());
    final enteredStart = _dateOnly(start);
    if (!enteredStart.isBefore(now)) return 0;
    final created = createdAt == null ? enteredStart : _dateOnly(createdAt!);
    final earningStart = enteredStart.isAfter(created) ? enteredStart : created;
    if (!earningStart.isBefore(now)) return 0;

    final ordered =
        transactions
            .where(
              (transaction) =>
                  transaction.involvesWallet(id) &&
                  !_dateOnly(transaction.date).isBefore(created) &&
                  !_dateOnly(transaction.date).isAfter(now),
            )
            .toList()
          ..sort((a, b) => a.date.compareTo(b.date));

    var runningBalance = startingBalance;
    var previousDate = created;
    var weightedBalanceDays = 0.0;
    for (final transaction in ordered) {
      final transactionDate = _dateOnly(transaction.date);
      if (transactionDate.isBefore(previousDate)) continue;
      if (transactionDate.isAfter(earningStart) && previousDate.isBefore(now)) {
        final intervalStart = previousDate.isAfter(earningStart)
            ? previousDate
            : earningStart;
        final intervalEnd = transactionDate.isBefore(now)
            ? transactionDate
            : now;
        if (intervalEnd.isAfter(intervalStart)) {
          weightedBalanceDays +=
              (runningBalance > 0 ? runningBalance : 0) *
              calendarDaysBetween(intervalStart, intervalEnd);
        }
      }
      runningBalance += transaction.balanceDeltaFor(id);
      if (!runningBalance.isFinite) return null;
      previousDate = transactionDate;
    }

    final intervalStart = previousDate.isAfter(earningStart)
        ? previousDate
        : earningStart;
    if (now.isAfter(intervalStart)) {
      weightedBalanceDays +=
          (runningBalance > 0 ? runningBalance : 0) *
          calendarDaysBetween(intervalStart, now);
    }
    if (!weightedBalanceDays.isFinite) return null;
    return calculateSimpleInterest(
      principal: weightedBalanceDays,
      annualInterestRatePercent: rate!,
      days: 1,
    );
  }

  /// The part of [estimatedSavingsDepositInterest] that has not been recorded
  /// as income yet: everything earned after the last recorded interest.
  ///
  /// Interest is added to the recorded balance only when it is written down,
  /// so an estimate that keeps returning the whole amount would show money
  /// that is already in the balance. Taking the estimate as of the last
  /// recorded interest leaves only the days since then.
  double? estimatedUnrecordedSavingsDepositInterest({
    required Iterable<AppTransaction> transactions,
    DateTime? asOf,
  }) {
    final total = estimatedSavingsDepositInterest(
      transactions: transactions,
      asOf: asOf,
    );
    if (total == null) return null;

    final now = _dateOnly(asOf ?? DateTime.now());
    DateTime? lastRecorded;
    for (final transaction in transactions) {
      if (!transaction.involvesWallet(id) ||
          transaction.type != TransactionType.income ||
          transaction.label != interestIncomeLabel) {
        continue;
      }
      final date = _dateOnly(transaction.date);
      if (date.isAfter(now)) continue;
      if (lastRecorded == null || date.isAfter(lastRecorded)) {
        lastRecorded = date;
      }
    }
    if (lastRecorded == null) return total;

    final alreadyRecorded = estimatedSavingsDepositInterest(
      transactions: transactions,
      asOf: lastRecorded,
    );
    if (alreadyRecorded == null) return total;
    final unrecorded = total - alreadyRecorded;
    return unrecorded > 0 ? unrecorded : 0.0;
  }

  /// The interest earned since it was last written down, as it reaches the
  /// account: after the bank's 20% tax. What a transfer or closing adds to
  /// a savings deposit. Zero when there is none.
  double unrecordedInterestAfterTax({
    required Iterable<AppTransaction> transactions,
    DateTime? asOf,
  }) {
    final unrecorded = estimatedUnrecordedSavingsDepositInterest(
      transactions: transactions,
      asOf: asOf,
    );
    if (unrecorded == null || !unrecorded.isFinite || unrecorded <= 0) {
      return 0;
    }
    return afterTax(unrecorded);
  }

  String get iconAsset => purpose.iconAsset ?? type.iconAsset;

  bool get isEWallet => isEWalletType(type);

  bool get isBankOrEWallet => isBankOrEWalletType(type);

  double? get estimatedAnnualInterestIncome {
    if (!isBankOrEWallet || !hasRecordedBalance) return null;
    return calculateAnnualInterestEstimate(
      balance: balance,
      annualInterestRatePercent: annualInterestRatePercent,
    );
  }

  static String? _asString(Object? value) => value is String ? value : null;

  static double _asDouble(Object? value) =>
      value is num && value.toDouble().isFinite ? value.toDouble() : 0;

  static double? _asValidInterestRate(Object? value) {
    if (value is! num) return null;
    final rate = value.toDouble();
    return isValidAnnualInterestRatePercent(rate) ? rate : null;
  }

  static double? _asNullablePositive(Object? value) {
    if (value is! num) return null;
    final amount = value.toDouble();
    return amount.isFinite && amount >= 0 ? amount : null;
  }

  /// Reads a Firestore timestamp, a DateTime, or nothing at all.
  static DateTime? _asDate(Object? value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }

  static DateTime? _asPhilippineCalendarDate(Object? value) {
    final date = _asDate(value);
    if (date == null) return null;
    if (value is Timestamp) {
      final philippine = philippineTime(date);
      return DateTime(philippine.year, philippine.month, philippine.day);
    }
    return DateTime(date.year, date.month, date.day);
  }
}

DateTime _dateOnly(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day);

int calendarDaysBetween(DateTime start, DateTime end) =>
    _dateOnly(end).difference(_dateOnly(start)).inDays;

double calculateSimpleInterest({
  required double principal,
  required double annualInterestRatePercent,
  required int days,
}) {
  if (!principal.isFinite ||
      principal < 0 ||
      !isValidAnnualInterestRatePercent(annualInterestRatePercent) ||
      days < 0) {
    throw ArgumentError(
      'Simple-interest inputs must be valid and nonnegative.',
    );
  }
  return principal * annualInterestRatePercent / 100 * (days / 365);
}

/// Orders wallets the way they are shown: by [Wallet.sortOrder], then by name
/// so wallets saved without an order still come out in a stable sequence.
void sortWallets(List<Wallet> wallets) {
  wallets.sort((a, b) {
    final byOrder = a.sortOrder.compareTo(b.sortOrder);
    return byOrder != 0
        ? byOrder
        : a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
}

/// The money the user still has to spend: every wallet that isn't archived,
/// leaving out savings, which is kept rather than spent.
double totalWalletBalance(Iterable<Wallet> wallets) {
  return wallets
      .where((wallet) => !wallet.archived && !wallet.isSetAside)
      .fold<double>(0, (total, wallet) => total + wallet.balance);
}

/// What is held in savings, shown apart from the total balance so the user
/// can still see it is there.
double setAsideWalletBalance(Iterable<Wallet> wallets) {
  return wallets
      .where((wallet) => !wallet.archived && wallet.isSetAside)
      .fold<double>(0, (total, wallet) => total + wallet.balance);
}

/// The balance of the wallet kept for [purpose], or zero when the user has
/// none yet.
double walletBalanceFor(Iterable<Wallet> wallets, WalletPurpose purpose) {
  return wallets
      .where((wallet) => !wallet.archived && wallet.purpose == purpose)
      .fold<double>(0, (total, wallet) => total + wallet.balance);
}

/// Savings held somewhere the user cannot draw on yet, shown on its own so
/// the figure above it stays true.
double lockedSavingsBalance(Iterable<Wallet> wallets) {
  return wallets
      .where((wallet) => !wallet.archived && wallet.isLockedSavings)
      .fold<double>(0, (total, wallet) => total + wallet.balance);
}

/// The [Wallet.sortOrder] a newly added wallet should take.
int nextWalletSortOrder(Iterable<Wallet> wallets) {
  var highest = -1;
  for (final wallet in wallets) {
    if (wallet.sortOrder > highest) highest = wallet.sortOrder;
  }
  return highest + 1;
}

/// Which wallets need their `receivesIncome` flag changed so that only
/// [selectedId] receives income. Wallets already correct are left out, so the
/// resulting write touches as few documents as possible.
Map<String, bool> incomeWalletUpdates(
  Iterable<Wallet> wallets,
  String selectedId,
) {
  final updates = <String, bool>{};
  for (final wallet in wallets) {
    final shouldReceive = wallet.id == selectedId;
    if (wallet.receivesIncome != shouldReceive) {
      updates[wallet.id] = shouldReceive;
    }
  }
  return updates;
}
