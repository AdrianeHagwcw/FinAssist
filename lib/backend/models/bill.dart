import 'package:cloud_firestore/cloud_firestore.dart';

import '../utils/ph_time.dart';

/// How often a bill comes back.
enum BillRecurrence {
  once('One time', 'Happens once, on the due date.'),
  daily('Every day', 'Falls due every day.'),
  weekly('Every week', 'Falls due on the same weekday each week.'),
  fortnightly(
    'Every 2 weeks',
    'Falls due every second week, on the same '
        'weekday. Buy now pay later usually works this way.',
  ),
  semiMonthly(
    'Twice a month',
    'Falls due twice each month, fifteen days '
        'apart. Pay deducted on the 15th and the 30th works this way.',
  ),
  monthly('Every month', 'Falls due on the same date each month.'),
  quarterly('Every 3 months', 'Falls due every third month.'),
  semiAnnual('Every 6 months', 'Falls due every sixth month.'),
  yearly('Every year', 'Falls due once a year, on the same date.');

  const BillRecurrence(this.label, this.explanation);

  final String label;
  final String explanation;

  static BillRecurrence fromName(String? name) {
    return BillRecurrence.values.firstWhere(
      (recurrence) => recurrence.name == name,
      orElse: () => BillRecurrence.monthly,
    );
  }
}

/// What the user has decided about one due bill.
///
/// "Overdue" is deliberately not here: it is not a decision, it is just what
/// [unpaid] looks like once the date has passed. See [BillUrgency].
enum BillStatus {
  unpaid('Unpaid'),
  partial('Partly paid'),
  paid('Paid'),
  skipped('Skipped');

  const BillStatus(this.label);

  final String label;

  static BillStatus fromName(String? name) {
    return BillStatus.values.firstWhere(
      (status) => status.name == name,
      orElse: () => BillStatus.unpaid,
    );
  }
}

/// How a bill should read on the calendar, which is status plus how close the
/// due date is. [moved] is a bill whose unpaid part was carried into its next
/// occurrence, where it is paid instead.
enum BillUrgency { paid, skipped, moved, overdue, dueToday, dueSoon, upcoming }

/// A bill the user owes, and the schedule it repeats on. One of these is the
/// template; each time it falls due produces a [BillInstance].
class Bill {
  const Bill({
    required this.id,
    required this.name,
    required this.amount,
    required this.category,
    required this.firstDueDate,
    required this.recurrence,
    this.walletId,
    this.archived = false,
    this.endDate,
    this.debtId,
    this.isLoan = false,
    this.lastAmount,
    this.startDate,
    this.interestShare = 0,
  });

  factory Bill.fromMap(String id, Map<String, dynamic>? data) {
    final map = data ?? const <String, dynamic>{};
    final name = _asString(map['name'])?.trim();

    return Bill(
      id: id,
      name: name == null || name.isEmpty ? 'Bill' : name,
      amount: _asDouble(map['amount']).abs(),
      category: _asString(map['category']) ?? 'Bills',
      firstDueDate: _asDate(map['firstDueDate']) ?? DateTime.now(),
      recurrence: BillRecurrence.fromName(_asString(map['recurrence'])),
      walletId: _asString(map['walletId']),
      archived: map['archived'] == true,
      endDate: _asDate(map['endDate']),
      debtId: _asString(map['debtId']),
      isLoan: map['isLoan'] == true,
      lastAmount: map['lastAmount'] is num && (map['lastAmount'] as num) > 0
          ? (map['lastAmount'] as num).toDouble()
          : null,
      startDate: _asDate(map['startDate']),
      interestShare: _shareOf(map['interestShare']),
    );
  }

  final String id;
  final String name;
  final double amount;
  final String category;

  /// The first time this bill falls due. Later due dates are worked out from
  /// here rather than stored, so changing the schedule fixes every future
  /// occurrence at once.
  final DateTime firstDueDate;
  final BillRecurrence recurrence;

  /// The wallet the user usually pays this from. Only a suggestion; the
  /// wallet is confirmed at payment time.
  final String? walletId;
  final bool archived;

  /// The last day this bill can fall due. Null means it repeats with no end;
  /// an installment has one, so its twelfth payment is its last.
  final DateTime? endDate;

  /// Set when this schedule is the payments of an installment or loan.
  final String? debtId;

  /// Set when the plan behind [debtId] is borrowed money — a debt or loan —
  /// rather than something bought on installment. It follows every occurrence
  /// and every payment of it, so their rows read "Debt Payment".
  final bool isLoan;

  /// What the occurrence on [endDate] asks for when the contract's last
  /// payment differs from the others.
  final double? lastAmount;

  /// The first due date still to pay, for an installment some of whose
  /// payments were made before the user tracked it. Earlier dates are left
  /// out; the schedule itself still counts from [firstDueDate], so the dates
  /// after it never drift.
  final DateTime? startDate;

  /// For an installment, the part of every peso paid that is interest:
  /// ₱4,000 of the ₱24,000 paid back on ₱20,000 borrowed, about 0.17. Zero
  /// for an ordinary bill.
  final double interestShare;

  /// What the occurrence due on [dueDate] asks for.
  double amountOn(DateTime dueDate) {
    final last = lastAmount;
    final end = endDate;
    if (last == null || end == null) return amount;
    return _dateOnly(dueDate) == _dateOnly(end) ? last : amount;
  }

  /// Every date this bill falls due inside the given month.
  ///
  /// Nothing is stored until the user opens that month, so a bill set up
  /// years ago doesn't fill the database with rows nobody has looked at.
  List<DateTime> occurrencesIn(int year, int month) {
    final end = endDate == null ? null : _dateOnly(endDate!);
    final start = startDate == null ? null : _dateOnly(startDate!);
    return _occurrencesIn(year, month)
        .where(
          (date) =>
              (end == null || !date.isAfter(end)) &&
              (start == null || !date.isBefore(start)),
        )
        .toList();
  }

  List<DateTime> _occurrencesIn(int year, int month) {
    final first = _dateOnly(firstDueDate);
    final monthStart = DateTime(year, month);
    final monthEnd = DateTime(year, month + 1);

    switch (recurrence) {
      case BillRecurrence.once:
        return first.year == year && first.month == month ? [first] : const [];

      case BillRecurrence.daily:
        return _everyNDays(first, monthStart, monthEnd, 1);

      case BillRecurrence.weekly:
        return _everyNDays(first, monthStart, monthEnd, 7);

      case BillRecurrence.fortnightly:
        return _everyNDays(first, monthStart, monthEnd, 14);

      case BillRecurrence.semiMonthly:
        return _twiceAMonth(first, year, month);

      case BillRecurrence.monthly:
        return _repeatEveryMonths(first, year, month, 1);

      case BillRecurrence.quarterly:
        return _repeatEveryMonths(first, year, month, 3);

      case BillRecurrence.semiAnnual:
        return _repeatEveryMonths(first, year, month, 6);

      case BillRecurrence.yearly:
        return _repeatEveryMonths(first, year, month, 12);
    }
  }

  static List<DateTime> _everyNDays(
    DateTime first,
    DateTime monthStart,
    DateTime monthEnd,
    int step,
  ) {
    if (!first.isBefore(monthEnd)) return const [];

    // Jumps straight to the first occurrence in the month instead of stepping
    // along from a start date that may be years back.
    final daysUntilMonth = monthStart.difference(first).inDays;
    final toSkip = daysUntilMonth <= 0
        ? 0
        : (daysUntilMonth + step - 1) ~/ step;

    final dates = <DateTime>[];
    var date = first.add(Duration(days: step * toSkip));

    while (date.isBefore(monthEnd)) {
      dates.add(date);
      date = date.add(Duration(days: step));
    }

    return dates;
  }

  /// Twice a month: once in each half of the month, fifteen days apart
  /// where the month allows. Started on the 15th, it falls on the 15th and
  /// the 30th (the 28th in February), the way a deduction from pay works.
  /// Started on the 20th, on the 5th and the 20th; on the 30th or 31st, on
  /// the 15th and the month's last day.
  static List<DateTime> _twiceAMonth(DateTime first, int year, int month) {
    if (year < first.year || (year == first.year && month < first.month)) {
      return const [];
    }

    final day = first.day;
    final firstHalf = day <= 15 ? day : (day - 15 < 15 ? day - 15 : 15);
    final secondHalf = day <= 15 ? day + 15 : day;
    // The first is never past the 15th and the second never before the
    // 16th, so the two never fall on the same date.
    return [
      for (final date in [
        _clampDay(year, month, firstHalf),
        _clampDay(year, month, secondHalf),
      ])
        if (!date.isBefore(first)) date,
    ];
  }

  static List<DateTime> _repeatEveryMonths(
    DateTime first,
    int year,
    int month,
    int step,
  ) {
    final monthsApart = (year - first.year) * 12 + (month - first.month);

    if (monthsApart < 0 || monthsApart % step != 0) return const [];

    return [_clampDay(year, month, first.day)];
  }

  /// A bill due on the 31st still falls due in February, on the 28th or 29th.
  static DateTime _clampDay(int year, int month, int day) {
    final lastDayOfMonth = DateTime(year, month + 1, 0).day;
    return DateTime(year, month, day < lastDayOfMonth ? day : lastDayOfMonth);
  }

  static String? _asString(Object? value) => value is String ? value : null;

  static double _asDouble(Object? value) => value is num ? value.toDouble() : 0;

  static DateTime? _asDate(Object? value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }
}

/// One occurrence of a bill: this month's rent, this week's load.
///
/// Each occurrence is its own record so the user can change just one of them
/// — a higher electricity bill this month — without touching the schedule.
class BillInstance {
  const BillInstance({
    required this.id,
    required this.billId,
    required this.name,
    required this.amount,
    required this.category,
    required this.dueDate,
    required this.status,
    this.amountPaid = 0,
    this.carriedOver = 0,
    this.paymentIds = const [],
    this.walletId,
    this.carriedInto,
    this.debtId,
    this.isLoan = false,
    this.interestShare = 0,
  });

  factory BillInstance.fromMap(String id, Map<String, dynamic>? data) {
    final map = data ?? const <String, dynamic>{};
    final name = _asString(map['name'])?.trim();

    return BillInstance(
      id: id,
      billId: _asString(map['billId']) ?? '',
      name: name == null || name.isEmpty ? 'Bill' : name,
      amount: _asDouble(map['amount']).abs(),
      category: _asString(map['category']) ?? 'Bills',
      dueDate: _asDate(map['dueDate']) ?? DateTime.now(),
      status: BillStatus.fromName(_asString(map['status'])),
      amountPaid: _asDouble(map['amountPaid']).abs(),
      carriedOver: _asDouble(map['carriedOver']).abs(),
      paymentIds: _asStringList(map['paymentIds']),
      walletId: _asString(map['walletId']),
      carriedInto: _asString(map['carriedInto']),
      debtId: _asString(map['debtId']),
      isLoan: map['isLoan'] == true,
      interestShare: _shareOf(map['interestShare']),
    );
  }

  final String id;
  final String billId;
  final String name;

  /// What is owed this cycle, including anything [carriedOver].
  final double amount;
  final String category;
  final DateTime dueDate;
  final BillStatus status;
  final double amountPaid;

  /// Left unpaid from the previous cycle and rolled into this one.
  final double carriedOver;

  /// Ids of the transactions that paid this, so a payment can be undone and
  /// the wallet put back.
  final List<String> paymentIds;

  /// The wallet the payment came from, once paid.
  final String? walletId;

  /// The occurrence this one's unpaid part was carried into. The money is
  /// then owed there, not here, so it is never counted twice.
  final String? carriedInto;

  /// Copied from the [Bill.debtId] of the schedule this came from: the loan
  /// or installment plan it is a payment of, or null for a bill of its own.
  ///
  /// What a payment of this is called follows from it, so every payment of
  /// one plan reads the same way wherever it is recorded.
  final String? debtId;

  /// Copied from the [Bill.isLoan] of the schedule this came from: whether
  /// the plan is borrowed money rather than an installment. What a payment of
  /// this is called follows from it.
  final bool isLoan;

  /// Copied from the installment's [Bill.interestShare]: how much of a
  /// payment on this is interest.
  final double interestShare;

  /// The part of a payment of [paid] that is interest, to the centavo.
  double interestIn(double paid) => interestPartOf(paid, interestShare);

  /// Whether the unpaid part moved to the next occurrence.
  bool get isCarriedForward =>
      carriedInto != null &&
      (status == BillStatus.unpaid || status == BillStatus.partial);

  /// What moved to the next occurrence.
  double get movedAmount {
    if (!isCarriedForward) return 0;
    final left = amount - amountPaid;
    return left > 0 ? left : 0;
  }

  /// Still owed this cycle. Never negative, even if the user overpaid, and
  /// nothing once the rest was carried forward.
  double get remaining {
    if (isCarriedForward) return 0;
    final left = amount - amountPaid;
    return left > 0 ? left : 0;
  }

  bool get isSettled =>
      status == BillStatus.paid ||
      status == BillStatus.skipped ||
      isCarriedForward;

  /// How this should read on the calendar. [dueSoonDays] is how many days
  /// ahead still counts as "due soon".
  BillUrgency urgency({DateTime? now, int dueSoonDays = 3}) {
    if (status == BillStatus.paid) return BillUrgency.paid;
    if (status == BillStatus.skipped) return BillUrgency.skipped;
    if (isCarriedForward) return BillUrgency.moved;

    final today = _dateOnly(now ?? philippineNow());
    final due = _dateOnly(dueDate);

    if (due.isBefore(today)) return BillUrgency.overdue;
    if (due.isAtSameMomentAs(today)) return BillUrgency.dueToday;

    return due.difference(today).inDays <= dueSoonDays
        ? BillUrgency.dueSoon
        : BillUrgency.upcoming;
  }

  /// The status implied by paying [paid] of [amount].
  static BillStatus statusForPayment(double paid, double amount) {
    if (paid <= 0) return BillStatus.unpaid;
    return paid + 0.005 >= amount ? BillStatus.paid : BillStatus.partial;
  }

  static String? _asString(Object? value) => value is String ? value : null;

  static double _asDouble(Object? value) => value is num ? value.toDouble() : 0;

  static DateTime? _asDate(Object? value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }

  static List<String> _asStringList(Object? value) {
    if (value is! List) return const [];
    return value.whereType<String>().toList(growable: false);
  }
}

/// The due date of payment number [count] for a schedule starting on
/// [firstDueDate]: the last payment of an installment, or a lender's interest
/// date. Always a date the Bill Planner gives the same schedule. Monthly
/// dates keep the original day where the month allows, so the 31st lands on
/// the 28th in February without every later payment moving earlier too.
DateTime lastDueDateFor(
  DateTime firstDueDate,
  BillRecurrence recurrence,
  int count,
) {
  final first = _dateOnly(firstDueDate);
  final steps = count < 1 ? 0 : count - 1;

  switch (recurrence) {
    case BillRecurrence.once:
      return first;
    case BillRecurrence.daily:
      return DateTime(first.year, first.month, first.day + steps);
    case BillRecurrence.weekly:
      return DateTime(first.year, first.month, first.day + 7 * steps);
    case BillRecurrence.fortnightly:
      return DateTime(first.year, first.month, first.day + 14 * steps);
    case BillRecurrence.semiMonthly:
      // Counted along the Planner's own dates, one in each half of the
      // month. Every month from the first holds at least one, so this ends
      // within [count] months.
      var left = steps + 1;
      for (var month = 0; ; month++) {
        final at = DateTime(first.year, first.month + month);
        for (final date in Bill._twiceAMonth(first, at.year, at.month)) {
          if (--left == 0) return date;
        }
      }
    case BillRecurrence.monthly:
      return _addMonths(first, steps);
    case BillRecurrence.quarterly:
      return _addMonths(first, 3 * steps);
    case BillRecurrence.semiAnnual:
      return _addMonths(first, 6 * steps);
    case BillRecurrence.yearly:
      return _addMonths(first, 12 * steps);
  }
}

/// What a twice-a-month schedule saved before its dates were fixed needs
/// changed to follow them. Empty when nothing does.
class TwiceAMonthRepair {
  const TwiceAMonthRepair({
    this.endDate,
    this.startDate,
    this.removeIds = const [],
    this.amounts = const {},
  });

  /// The schedule's new last date, when it moved.
  final DateTime? endDate;

  /// The schedule's new first date, when it moved.
  final DateTime? startDate;

  /// Dates the schedule no longer has, still to come and never touched.
  final List<String> removeIds;

  /// Untouched dates that should ask for a different amount, by id: a
  /// plan's last payment when it differs from the others.
  final Map<String, double> amounts;

  bool get isEmpty =>
      endDate == null &&
      startDate == null &&
      removeIds.isEmpty &&
      amounts.isEmpty;
}

/// Lines [bill], paid twice a month, up with the dates it falls due on now.
///
/// For a plan's schedule, [planEnd] and [planStart] are where its payments
/// run, worked out from the plan; an older schedule may hold dates worked
/// out the old way. A date the schedule no longer has is taken away only
/// when it is still to come (from [today]) and nothing was done with it:
/// unpaid, nothing carried in or out. Anything else stays as a record.
TwiceAMonthRepair twiceAMonthRepair(
  Bill bill,
  Iterable<BillInstance> instances, {
  required DateTime today,
  DateTime? planEnd,
  DateTime? planStart,
}) {
  if (bill.recurrence != BillRecurrence.semiMonthly) {
    return const TwiceAMonthRepair();
  }

  DateTime? moved(DateTime? wanted, DateTime? stored) {
    if (wanted == null) return null;
    final day = _dateOnly(wanted);
    return stored != null && _dateOnly(stored) == day ? null : day;
  }

  final endDate = moved(planEnd, bill.endDate);
  final startDate = moved(planStart, bill.startDate);
  final end =
      endDate ?? (bill.endDate == null ? null : _dateOnly(bill.endDate!));
  final start =
      startDate ?? (bill.startDate == null ? null : _dateOnly(bill.startDate!));

  bool onSchedule(DateTime date) =>
      (end == null || !date.isAfter(end)) &&
      (start == null || !date.isBefore(start)) &&
      bill._occurrencesIn(date.year, date.month).contains(date);

  final todayOnly = _dateOnly(today);
  final removeIds = <String>[];
  final amounts = <String, double>{};
  for (final instance in instances) {
    final untouched =
        instance.status == BillStatus.unpaid &&
        instance.amountPaid <= 0 &&
        instance.paymentIds.isEmpty &&
        instance.carriedOver <= 0 &&
        instance.carriedInto == null;
    if (!untouched) continue;

    // The date it was made for is in its id; the date shown may have been
    // moved by hand.
    final madeFor = _scheduledDateOf(instance.id, bill.id);
    if (madeFor == null) continue;

    if (!onSchedule(madeFor)) {
      if (!_dateOnly(instance.dueDate).isBefore(todayOnly)) {
        removeIds.add(instance.id);
      }
      continue;
    }

    // The last payment was made asking for the usual amount when the stored
    // last date was off. Only fixed while it still asks for exactly that, so
    // an amount changed by hand is left alone.
    final last = bill.lastAmount;
    if (last != null &&
        madeFor == end &&
        (instance.amount - bill.amount).abs() <= 0.005 &&
        (instance.amount - last).abs() > 0.005) {
      amounts[instance.id] = last;
    }
  }

  return TwiceAMonthRepair(
    endDate: endDate,
    startDate: startDate,
    removeIds: removeIds,
    amounts: amounts,
  );
}

/// The date [billInstanceId] built [id] from, or null when [id] is not one
/// of [billId]'s dates (a payoff or a lender's interest charge, say).
DateTime? _scheduledDateOf(String id, String billId) {
  final prefix = '${billId}_';
  if (!id.startsWith(prefix)) return null;
  final digits = id.substring(prefix.length);
  if (!RegExp(r'^\d{8}$').hasMatch(digits)) return null;
  return DateTime(
    int.parse(digits.substring(0, 4)),
    int.parse(digits.substring(4, 6)),
    int.parse(digits.substring(6)),
  );
}

DateTime _addMonths(DateTime date, int months) {
  final lastDay = DateTime(date.year, date.month + months + 1, 0).day;
  return DateTime(
    date.year,
    date.month + months,
    date.day < lastDay ? date.day : lastDay,
  );
}

/// The id an occurrence is stored under.
///
/// Built from the bill and the date rather than generated, so opening the
/// same month twice can never produce two copies of the same bill.
String billInstanceId(String billId, DateTime dueDate) {
  final date = _dateOnly(dueDate);
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');

  return '${billId}_${date.year}$month$day';
}

/// The id of the occurrence that records paying [billId]'s schedule off
/// early.
String payoffInstanceIdFor(String billId) => '${billId}_payoff';

/// The schedule id a loan's fixed interest charges are kept under. Their own,
/// so an unpaid charge is never carried into one of the loan's payments.
String fixedInterestBillId(String billId) => '$billId-interest';

/// Whether [instance] is a lender's fixed interest charge rather than one of
/// a schedule's own dates.
bool isFixedInterestCharge(BillInstance instance) =>
    instance.billId.endsWith('-interest');

/// What an unpaid occurrence should roll into the next cycle.
///
/// Only bills whose date has passed carry over; a bill due later this month
/// is not late yet. Skipped bills carry nothing, because skipping is the user
/// deciding not to pay it at all.
double carryOverFrom(BillInstance? previous, {DateTime? now}) {
  if (previous == null) return 0;
  if (previous.status == BillStatus.skipped) return 0;
  // Already moved once; it is owed in the occurrence it moved to.
  if (previous.carriedInto != null) return 0;
  final today = _dateOnly(now ?? philippineNow());
  if (!_dateOnly(previous.dueDate).isBefore(today)) return 0;

  return previous.remaining;
}

/// The latest occurrence of [billId] among [instances].
BillInstance? latestOccurrence(
  Iterable<BillInstance> instances,
  String billId,
) {
  BillInstance? latest;
  for (final instance in instances) {
    if (instance.billId != billId) continue;
    if (latest == null || instance.dueDate.isAfter(latest.dueDate)) {
      latest = instance;
    }
  }
  return latest;
}

/// An occurrence a month is missing, and what it carries over from the
/// month before.
class NewOccurrence {
  const NewOccurrence({
    required this.bill,
    required this.dueDate,
    this.carried = 0,
    this.from,
  });

  final Bill bill;
  final DateTime dueDate;

  /// Left unpaid last time, added to this occurrence's amount.
  final double carried;

  /// The occurrence it was carried from, which is then closed.
  final BillInstance? from;

  /// What it asks for: its own amount, plus anything carried over.
  double get amount => bill.amountOn(dueDate) + carried;

  String get id => billInstanceId(bill.id, dueDate);
}

/// The occurrences of [bills] that [year]/[month] is missing.
///
/// What an overdue bill left unpaid moves once, into that bill's first new
/// occurrence, and the old one is closed. Every later occurrence in the month,
/// such as the other weeks of a weekly bill, starts from its own amount.
List<NewOccurrence> newOccurrences({
  required Iterable<Bill> bills,
  required int year,
  required int month,
  required Set<String> existingIds,
  required Iterable<BillInstance> previousMonth,
  DateTime? now,
}) {
  final result = <NewOccurrence>[];
  for (final bill in bills) {
    final last = latestOccurrence(previousMonth, bill.id);
    var carried = carryOverFrom(last, now: now);

    for (final dueDate in bill.occurrencesIn(year, month)) {
      if (existingIds.contains(billInstanceId(bill.id, dueDate))) continue;
      result.add(
        NewOccurrence(
          bill: bill,
          dueDate: dueDate,
          carried: carried,
          from: carried > 0 ? last : null,
        ),
      );
      carried = 0;
    }
  }
  return result;
}

/// Occurrences whose unpaid part was carried into [monthInstances] but that
/// were never closed, as (from, into) ids.
///
/// Carrying over used to leave the earlier occurrence open as well, so the
/// same money was owed twice. Only the first carried occurrence of a bill in
/// the month counts as where it went.
List<({String from, String into})> unclosedCarries(
  Iterable<BillInstance> monthInstances,
  Iterable<BillInstance> previousMonth,
) {
  final carriedIn = monthInstances.where((i) => i.carriedOver > 0).toList()
    ..sort((a, b) => a.dueDate.compareTo(b.dueDate));
  final seen = <String>{};
  final pairs = <({String from, String into})>[];

  for (final instance in carriedIn) {
    if (!seen.add(instance.billId)) continue;
    final from = latestOccurrence(previousMonth, instance.billId);
    if (from == null || from.carriedInto != null) continue;
    if (from.status == BillStatus.paid || from.status == BillStatus.skipped) {
      continue;
    }
    pairs.add((from: from.id, into: instance.id));
  }
  return pairs;
}

DateTime _dateOnly(DateTime date) => DateTime(date.year, date.month, date.day);

/// The part of [paid] that is interest at [share], to the centavo.
double interestPartOf(double paid, double share) =>
    share <= 0 ? 0 : (paid * share * 100).roundToDouble() / 100;

/// A stored share between 0 and 1, or 0 when missing or out of range.
double _shareOf(Object? value) =>
    value is num && value > 0 && value <= 1 ? value.toDouble() : 0;
