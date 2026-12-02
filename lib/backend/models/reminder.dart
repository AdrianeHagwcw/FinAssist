import 'app_transaction.dart';
import 'bill.dart';
import 'debt.dart';
import 'goal.dart';
import 'wallet.dart';
import 'onboarding_data.dart';
import '../utils/date_format.dart';
import '../utils/money_format.dart';
import '../utils/ph_time.dart';

/// The kinds of reminder FinAssist can send.
enum ReminderKind {
  bills,
  goals,
  dailyLog,

  /// Interest a bank or e-wallet may have paid, to check and add.
  interest;

  static ReminderKind? fromName(String? name) {
    for (final kind in ReminderKind.values) {
      if (kind.name == name) return kind;
    }
    return null;
  }
}

/// How many reminders each rank gets: #1 four, #2 three, #3 two.
/// Whatever the user puts in a place gets that many, so every rank matters.
const List<int> remindersByRank = [4, 3, 2];

/// "4 reminders" for #1, down to "2 reminders" for #3.
String reminderCountText(int rank) {
  final times = rank >= 1 && rank <= remindersByRank.length
      ? remindersByRank[rank - 1]
      : 1;
  return '$times reminder${times == 1 ? '' : 's'}';
}

/// The title for one time-deposit maturity reminder. The body carries the
/// agreed wording; the title names the deposit so several read clearly.
String _timeDepositReminderTitle(String name, int daysBefore) =>
    switch (daysBefore) {
      7 => '$name matures in 7 days',
      3 => '$name matures in 3 days',
      1 => '$name matures tomorrow',
      _ => '$name has matured',
    };

/// Which reminders are on, and how many each gets from the user's ranking.
///
/// Every reminder starts on; the ranking decides how many come. Only the
/// ones the user switched by hand are stored, so re-ranking changes the
/// counts and leaves those choices alone.
class ReminderSettings {
  const ReminderSettings({
    required this.enabled,
    required this.priorities,
    this.overrides = const {},
  });

  /// Reads the profile: the onboarding "Allow reminders" answer, the ranked
  /// priorities, and any reminder switched on or off by hand.
  factory ReminderSettings.fromProfile(Map<String, dynamic>? profile) {
    final reminders = profile?['reminders'];
    final map = reminders is Map ? reminders : const {};

    final overrides = <ReminderKind, bool>{};
    for (final kind in ReminderKind.values) {
      final value = map[kind.name];
      if (value is bool) overrides[kind] = value;
    }

    final enabled = map['enabled'];

    return ReminderSettings(
      enabled: enabled is bool
          ? enabled
          : profile?['notificationsEnabled'] == true,
      priorities: prioritiesFrom(profile),
      overrides: overrides,
    );
  }

  /// Every reminder at once. Off means no phone notifications at all.
  final bool enabled;

  /// Most important first.
  final List<FinancialPriority> priorities;

  /// Reminders the user switched on or off by hand.
  final Map<ReminderKind, bool> overrides;

  /// Where a priority sits in the user's ranking, 0 being the top.
  int rankOf(FinancialPriority priority) {
    final index = priorities.indexOf(priority);
    return index < 0 ? priorities.length : index;
  }

  /// Whether a reminder is on. Each starts on, since even #3 gets two; the
  /// user can still switch any of them off.
  bool isOn(ReminderKind kind) => overrides[kind] ?? true;

  /// How many reminders [kind] gets from its place in the ranking. Payday is
  /// not ranked: it keeps its own pattern.
  int timesFor(ReminderKind kind) {
    final priority = priorityFor(kind);
    if (priority == null) return 0;
    final rank = rankOf(priority);
    return rank < remindersByRank.length ? remindersByRank[rank] : 1;
  }

  /// The priority a reminder follows, or null for payday, which is always
  /// the same.
  static FinancialPriority? priorityFor(ReminderKind kind) {
    return switch (kind) {
      ReminderKind.interest => null,
      ReminderKind.bills => FinancialPriority.payBills,
      ReminderKind.goals => FinancialPriority.saveForGoal,
      ReminderKind.dailyLog => FinancialPriority.trackSpending,
    };
  }
}

/// Days before a bill's due date its reminders come, by how many it gets.
const Map<int, List<int>> billReminderDays = {
  4: [7, 3, 1, 0],
  3: [3, 1, 0],
  2: [1, 0],
  1: [0],
};

/// Weekdays the logging reminder comes, by how many a week it gets.
const Map<int, List<int>> logReminderWeekdays = {
  4: [DateTime.monday, DateTime.wednesday, DateTime.friday, DateTime.sunday],
  3: [DateTime.tuesday, DateTime.thursday, DateTime.sunday],
  2: [DateTime.wednesday, DateTime.sunday],
  1: [DateTime.sunday],
};

/// When a reminder comes, in plain words, for [times] reminders.
String reminderTimingText(ReminderKind kind, int times) {
  return switch (kind) {
    // Short, with the hour last: the days are what differ between ranks.
    ReminderKind.bills => switch (times) {
      4 => 'On the due day, and 1, 3 and 7 days before · 9 AM',
      3 => 'On the due day, and 1 and 3 days before · 9 AM',
      2 => 'On the due day and the day before · 9 AM',
      _ => 'On the due day · 9 AM',
    },
    // The ones after a saving day only come while it is not saved yet.
    ReminderKind.goals => switch (times) {
      4 =>
        'The day before and on each saving day, then 1 and 3 days after '
            'if not saved yet · 9 AM',
      3 =>
        'On each saving day, then 1 and 3 days after if not saved yet · 9 AM',
      2 => 'On each saving day, then 3 days after if not saved yet · 9 AM',
      _ => 'On each saving day · 9 AM',
    },
    ReminderKind.dailyLog => switch (times) {
      4 => 'Monday, Wednesday, Friday and Sunday · 8 PM',
      3 => 'Tuesday, Thursday and Sunday · 8 PM',
      2 => 'Wednesday and Sunday · 8 PM',
      _ => 'Sundays · 8 PM',
    },
    // Savings Deposits add their interest on Transfer, and time deposits
    // on claiming, so neither needs a reminder here.
    ReminderKind.interest =>
      'Banks and e-wallets: on the 1st after interest is paid, to add it '
          '· 9 AM\n'
          'Loans: every January 1, the interest they cost you last year\n'
          'Savings: added for you when you take the money out',
  };
}

/// The ranked priorities saved at onboarding, in the default order when
/// there are none. A priority missing from an older profile goes last.
List<FinancialPriority> prioritiesFrom(Map<String, dynamic>? profile) {
  final saved = profile?['priorities'];
  final ordered = <FinancialPriority>[];

  if (saved is List) {
    for (final name in saved) {
      for (final priority in FinancialPriority.values) {
        if (priority.name == name && !ordered.contains(priority)) {
          ordered.add(priority);
        }
      }
    }
  }

  for (final priority in FinancialPriority.values) {
    if (!ordered.contains(priority)) ordered.add(priority);
  }
  return ordered;
}

/// How many days before a bill is due Home should show it, based on the
/// user's bill reminder setting.
///
/// The card is an in-app safety net, not a notification preview: it looks as
/// far ahead as the furthest reminder the user chose, so two reminders mean
/// only overdue, today and tomorrow. When reminders are off it keeps a
/// [fallback]-day window instead of disappearing.
int billDueSoonDays(ReminderSettings settings, {int fallback = 3}) {
  if (!settings.enabled || !settings.isOn(ReminderKind.bills)) {
    return fallback;
  }
  final days = billReminderDays[settings.timesFor(ReminderKind.bills)];
  if (days == null || days.isEmpty) return fallback;
  return days.reduce((a, b) => a > b ? a : b);
}

/// One notification to schedule.
class PlannedReminder {
  const PlannedReminder({
    required this.kind,
    required this.key,
    required this.at,
    required this.title,
    required this.body,
    required this.payload,
  });

  final ReminderKind kind;

  /// Stable across plans, so the same reminder keeps the same id.
  final String key;
  final DateTime at;
  final String title;
  final String body;

  /// What tapping it opens: `bill:<id>`, `goal:<id>`, `income` or `log`.
  final String payload;

  /// A notification id that stays the same for the same reminder.
  int get id {
    // FNV-1a, kept within a positive 31-bit int as Android requires.
    var hash = 0x811c9dc5;
    for (final unit in key.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    // 0 and 1 are kept for the app's own notifications, like the test one.
    return hash < 2 ? hash + 2 : hash;
  }
}

/// Hours reminders go out at: bills and goals in the morning, and the logging
/// nudge once the day is mostly done.
const int morningHour = 9;
const int eveningHour = 20;

/// Android keeps a limited number of scheduled alarms per app. Well under it,
/// and more than enough between app opens.
const int maxPlannedReminders = 60;

/// Every reminder due from [now] on, soonest first.
///
/// Planned again whenever the data changes, so paying a bill or reaching a
/// goal simply leaves its reminders out of the next plan.
///
/// The payments of installments and debts ride the bill reminders too.
/// Pass the bill [schedules] and the [debts] they belong to so a morning
/// where they fall due counts them apart by the form each came from:
/// "1 bill & 1 installment due today", instead of calling every one of
/// them a bill.
/// What should reach [wallet] each time it pays interest, after the 20% tax
/// the bank withholds. Null when it pays none worth adding, or when it is a
/// Savings Deposit, whose interest is worked out on Transfer instead.
double? expectedInterest(Wallet wallet) {
  if (wallet.isSetAside && wallet.savingsType == SavingsKind.savingsDeposit) {
    return null;
  }
  final gross = wallet.interestPerPayout;
  if (gross == null) return null;
  final expected = afterTax(gross);
  return isRecordableAmount(expected) ? expected : null;
}

/// Whether interest was added to [wallet] from the week before [paidOn], the
/// 1st a reminder comes on, so there is nothing to ask about.
bool interestAddedFor(
  Wallet wallet,
  List<AppTransaction> transactions,
  DateTime paidOn,
) {
  final weekBefore = paidOn.subtract(const Duration(days: 7));
  return transactions.any(
    (t) =>
        t.type == TransactionType.income &&
        t.walletId == wallet.id &&
        t.label == interestIncomeLabel &&
        !t.date.isBefore(weekBefore),
  );
}

/// How many days from the 1st Home keeps asking about interest not added.
const interestNoticeDays = 7;

/// Accounts that likely paid interest this month that isn't added yet, each
/// with what should have come in: Home's notice, for a reminder that was
/// missed. Only in the first [interestNoticeDays] days of a month an account
/// pays in, and never for an account added after that month's 1st.
List<({Wallet wallet, double expected})> interestDue(
  Iterable<Wallet> wallets,
  List<AppTransaction> transactions,
  DateTime today,
) {
  if (today.day > interestNoticeDays) return const [];
  final paidOn = DateTime(today.year, today.month, 1);
  return [
    for (final wallet in wallets)
      if (!wallet.archived &&
          wallet.interestPayout.remindsOn(paidOn) &&
          (wallet.createdAt?.isBefore(paidOn) ?? false) &&
          !interestAddedFor(wallet, transactions, paidOn))
        if (expectedInterest(wallet) case final expected?)
          (wallet: wallet, expected: expected),
  ];
}

List<PlannedReminder> planReminders({
  required ReminderSettings settings,
  required List<BillInstance> bills,
  List<Bill> schedules = const [],
  List<Debt> debts = const [],
  Map<String, List<FixedInterestCharge>> interestCharges = const {},
  required List<Goal> goals,
  List<Wallet> wallets = const [],
  required List<AppTransaction> transactions,
  required DateTime now,
}) {
  if (!settings.enabled) return const [];

  final planned = <PlannedReminder>[];
  final today = DateTime(now.year, now.month, now.day);

  void add(PlannedReminder reminder) {
    if (reminder.at.isAfter(now)) planned.add(reminder);
  }

  DateTime at(DateTime day, int hour) =>
      DateTime(day.year, day.month, day.day, hour);

  // Bills: as many reminders as the ranking gives, the last on the due day.
  // Every bill reminded on the same morning shares one notification, however
  // many there are, so the phone never buzzes once per bill.
  if (settings.isOn(ReminderKind.bills)) {
    final daysBefore = billReminderDays[settings.timesFor(ReminderKind.bills)]!;
    final byDay = <DateTime, List<(BillInstance, int)>>{};

    // Which schedules are the payments of a debt rather than a plain bill,
    // and which of those debts are borrowed money rather than a thing
    // bought in parts. The bill knows the debt it belongs to; only the
    // debt knows which of the two forms saved it — the installment form
    // asks no interest, the debt form does.
    final debtIdBySchedule = <String, String>{};
    for (final schedule in schedules) {
      final debtId = schedule.debtId;
      if (debtId != null) debtIdBySchedule[schedule.id] = debtId;
    }
    final loanDebtIds = {
      for (final debt in debts)
        if (debt.category.isLoan) debt.id,
    };

    // "1 installment", "3 installments": for the title.
    String counted(int howMany, String one, String several) =>
        '$howMany ${howMany == 1 ? one : several}';

    for (final bill in bills) {
      if (bill.isSettled || bill.remaining <= 0) continue;
      final due = DateTime(
        bill.dueDate.year,
        bill.dueDate.month,
        bill.dueDate.day,
      );
      for (final before in daysBefore) {
        final day = due.subtract(Duration(days: before));
        if (!at(day, morningHour).isAfter(now)) continue;
        (byDay[day] ??= []).add((bill, before));
      }
    }

    for (final entry in byDay.entries) {
      final day = entry.key;
      final due = entry.value
        ..sort((a, b) {
          final byWhen = a.$2.compareTo(b.$2);
          return byWhen != 0 ? byWhen : a.$1.name.compareTo(b.$1.name);
        });

      if (due.length == 1) {
        final (bill, before) = due.single;
        add(
          PlannedReminder(
            kind: ReminderKind.bills,
            key: 'bill:${bill.id}:$before',
            at: at(day, morningHour),
            title: '${bill.name} is due ${_whenDue(before)}',
            body: '${formatPeso(bill.remaining)} to pay. Tap to pay it now.',
            payload: 'bill:${bill.id}',
          ),
        );
        continue;
      }

      final sameDay = due.every((item) => item.$2 == due.first.$2);
      final names = [
        for (final (bill, before) in due)
          sameDay
              ? '${bill.name} ${formatPeso(bill.remaining)}'
              : '${bill.name} ${formatPeso(bill.remaining)} '
                    '(${_whenDue(before)})',
      ];

      // The title counts the group under the word the user knows each by,
      // the form it came from: a bill set up in the planner, a thing bought
      // in parts (the Add Installment form), or money borrowed — "debt",
      // the Add Debt form's word. "2 bills & 1 installment due today"
      // reads better than calling the phone's payment a bill.
      var plain = 0;
      var installment = 0;
      var debt = 0;
      for (final (bill, _) in due) {
        // A fixed interest charge has no schedule, but names its loan.
        final debtId = debtIdBySchedule[bill.billId] ?? bill.debtId;
        if (debtId == null) {
          plain++;
        } else if (loanDebtIds.contains(debtId)) {
          debt++;
        } else {
          installment++;
        }
      }
      final what = [
        if (plain > 0) counted(plain, 'bill', 'bills'),
        if (installment > 0)
          counted(installment, 'installment', 'installments'),
        if (debt > 0) counted(debt, 'debt', 'debts'),
      ].join(' & ');
      add(
        PlannedReminder(
          kind: ReminderKind.bills,
          key: 'bills:${day.year}-${day.month}-${day.day}',
          at: at(day, morningHour),
          title: sameDay
              ? '$what due ${_whenDue(due.first.$2)}'
              : '$what to pay soon',
          body: '${_listNames(names)}. Tap to see them.',
          payload: 'bills',
        ),
      );
    }
  }

  // Goals: on each day of the goal's saving rhythm, for the next six weeks.
  // With a plan amount the reminder repeats it; with only a target date it
  // says what is needed each time to get there. The ranking adds, in order:
  // the saving day, 3 days after, 1 day after, and the day before. The ones
  // after only come while the cycle's amount is still missing; saving
  // silences the rest.
  if (settings.isOn(ReminderKind.goals)) {
    final until = today.add(const Duration(days: 42));
    final times = settings.timesFor(ReminderKind.goals);

    for (final goal in goals) {
      final start = goal.planStartedAt;
      if (goal.status != GoalStatus.active || goal.isReached) continue;
      if (start == null) continue;

      final perCycle =
          goal.planAmount ??
          neededPerContribution(
            remaining: goal.remaining,
            targetDate: goal.targetDate,
            frequency: goal.frequency,
            now: now,
            planStartedAt: start,
            custom: goal.customInterval,
          );
      // No amount and no date: nothing honest to remind about.
      if (perCycle == null || perCycle <= 0) continue;

      // Planned by its finish date: once that date has passed there is no
      // plan to keep, only a new date to pick, and no saving day after it
      // is asked for.
      final finish = goal.planAmount == null ? goal.targetDate : null;
      final lastDay = finish == null
          ? null
          : DateTime(finish.year, finish.month, finish.day);
      if (lastDay != null && lastDay.isBefore(today)) continue;

      // What the plan has asked for since it started, against what went in.
      // Money saved before the goal existed is not part of the plan.
      final asked = planDates(
        start,
        goal.frequency,
        from: start,
        until: today,
        custom: goal.customInterval,
      ).length;
      final saved = goal.savedAmount - goal.startingSaved;
      final behind = perCycle * asked - (saved < 0 ? 0 : saved);
      final owing = behind <= 0 ? 0.0 : (behind > perCycle ? perCycle : behind);

      // Saving days that have just passed stay in range, so one that was
      // missed can still be chased today.
      final days = [
        for (final day in planDates(
          start,
          goal.frequency,
          from: today.subtract(const Duration(days: 3)),
          until: until,
          custom: goal.customInterval,
        ))
          if (lastDay == null || !day.isAfter(lastDay)) day,
      ];
      // Due before its next saving day, so all of it by the date: that day
      // is the one to be reminded of.
      if (days.isEmpty &&
          lastDay != null &&
          !lastDay.isBefore(today) &&
          !lastDay.isAfter(until)) {
        days.add(lastDay);
      }

      for (final day in days) {
        final isCurrent = !day.isAfter(today);
        // This cycle's amount is already set aside, so say nothing.
        if (isCurrent && owing <= 0) continue;

        final due = isCurrent ? owing : perCycle;
        final key = 'goal:${goal.id}:${day.year}-${day.month}-${day.day}';

        if (times >= 4) {
          add(
            PlannedReminder(
              kind: ReminderKind.goals,
              key: '$key:before',
              at: at(day.subtract(const Duration(days: 1)), morningHour),
              title: 'Saving day tomorrow: ${goal.name}',
              body: 'Get ${formatPeso(due)} ready to set aside.',
              payload: 'goal:${goal.id}',
            ),
          );
        }

        add(
          PlannedReminder(
            kind: ReminderKind.goals,
            key: key,
            at: at(day, morningHour),
            title: 'Time to save for ${goal.name}',
            // With a plan the figure is the user's own; with only a target
            // date it is what that date asks for, so the date is named.
            body: goal.planAmount != null || goal.targetDate == null
                ? '${formatPeso(due)} ${goal.savingPer}. '
                      '${formatPeso(goal.remaining)} to go.'
                : neededText(
                    needed: due,
                    targetDate: goal.targetDate!,
                    savingDays: savingDaysLeft(
                      targetDate: goal.targetDate!,
                      frequency: goal.frequency,
                      now: now,
                      planStartedAt: start,
                      custom: goal.customInterval,
                    ),
                    per: goal.savingPer,
                  ),
            payload: 'goal:${goal.id}',
          ),
        );

        if (times >= 3) {
          add(
            PlannedReminder(
              kind: ReminderKind.goals,
              key: '$key:late',
              at: at(day.add(const Duration(days: 1)), morningHour),
              title: 'Missed: ${goal.name}',
              body: '${formatPeso(due)} is still to be set aside.',
              payload: 'goal:${goal.id}',
            ),
          );
        }
        if (times < 2) continue;

        // The last one names the date this pace now reaches, so the warning
        // is a fact rather than a scare.
        final slipsTo = reachedByPlan(
          remaining: goal.remaining,
          amount: perCycle,
          frequency: goal.frequency,
          now: day.add(const Duration(days: 3)),
          planStartedAt: start,
          custom: goal.customInterval,
        );

        add(
          PlannedReminder(
            kind: ReminderKind.goals,
            key: '$key:last',
            at: at(day.add(const Duration(days: 3)), morningHour),
            title: 'Last reminder for ${goal.name}',
            body: slipsTo == null
                ? 'Still ${formatPeso(due)} short this time.'
                : 'Still ${formatPeso(due)} short. At this pace you reach it '
                      'around ${formatShortDate(slipsTo)}.',
            payload: 'goal:${goal.id}',
          ),
        );
      }
    }
  }

  // Savings that have come due. A time deposit gets the four agreed
  // milestones; government savings keep the older day-of and one-week-later
  // nudge. FinAssist cannot see a real account, so it asks rather than moving
  // anything. Settling or renewing a record clears these reminders.
  // Money coming due isn't a saving plan's nudge, so turning Saving plans
  // off leaves these on; only turning reminders off stops them.
  {
    for (final wallet in wallets) {
      final due = wallet.maturityDate;
      if (due == null) continue;
      if (wallet.purpose != WalletPurpose.savings) continue;
      if (wallet.archived || wallet.balance <= 0) continue;

      final maturityDay = due;
      final day = DateTime(
        maturityDay.year,
        maturityDay.month,
        maturityDay.day,
      );

      if (wallet.isTimeDeposit) {
        if (wallet.timeDepositStatusAt(now) == TimeDepositStatus.closed) {
          continue;
        }
        for (final milestone in const [7, 3, 1, 0]) {
          final reminderDay = day.subtract(Duration(days: milestone));
          final reminderAt = philippineDayStart(
            reminderDay,
          ).add(const Duration(hours: morningHour));
          // A day already gone by is never sent late.
          if (!reminderAt.isAfter(now)) continue;
          add(
            PlannedReminder(
              kind: ReminderKind.goals,
              // Stable per deposit and milestone, so planning again replaces
              // the same notification instead of adding another.
              key: milestone == 0
                  ? 'savings:${wallet.id}:matured'
                  : 'savings:${wallet.id}:matured:$milestone',
              at: reminderAt,
              title: _timeDepositReminderTitle(wallet.name, milestone),
              body: switch (milestone) {
                7 =>
                  'Your Time Deposit will mature in 7 days. Get ready to '
                      'claim your money!',
                3 => 'Your Time Deposit will mature in 3 days.',
                1 => 'Your Time Deposit matures tomorrow!',
                _ =>
                  'Your Time Deposit has matured! You can now review and '
                      'claim your money.',
              },
              payload: 'savings:${wallet.id}',
            ),
          );
        }
        continue;
      }

      // Older government savings: once on the day, once a week later.
      // Older than a fortnight is the card's job now, not a notification's.
      if (day.isBefore(today.subtract(const Duration(days: 14)))) continue;
      // What it should have paid, so the user knows what to look for: the
      // interest after the 20% tax the bank withholds.
      final gross = wallet.estimatedTimeDepositInterest();
      final interest = gross == null || gross <= 0 ? null : afterTax(gross);

      add(
        PlannedReminder(
          kind: ReminderKind.goals,
          key: 'savings:${wallet.id}:matured',
          at: at(day, morningHour),
          title: '${wallet.name} matures today',
          body: interest == null
              ? '${formatPeso(wallet.balance)} is recorded. Open FinAssist to '
                    'say what you did with it.'
              : '${formatPeso(wallet.balance)} is recorded, plus about '
                    '${formatPeso(interest)} interest after tax. Open '
                    'FinAssist to say what you got back.',
          payload: 'savings:${wallet.id}',
        ),
      );

      add(
        PlannedReminder(
          kind: ReminderKind.goals,
          key: 'savings:${wallet.id}:matured:late',
          at: at(day.add(const Duration(days: 7)), morningHour),
          title: '${wallet.name} matured a week ago',
          body: 'Still waiting on you to say where the money went.',
          payload: 'savings:${wallet.id}',
        ),
      );
    }
  }

  // Interest: on the 1st after each time an account pays it, a nudge to
  // check the account and add what came in. FinAssist cannot see the bank,
  // so it never adds interest by itself, and an amount already added in the
  // week before means there is nothing to ask.
  if (settings.isOn(ReminderKind.interest)) {
    for (final wallet in wallets) {
      final expected = expectedInterest(wallet);
      if (expected == null) continue;

      final payout = wallet.interestPayout;
      // The next two months' reminders, or for a longer schedule at least
      // the next one, up to a year away.
      var planned = 0;
      for (var ahead = 0; ahead <= 12; ahead++) {
        final day = DateTime(today.year, today.month + ahead, 1);
        if (!payout.remindsOn(day) || !at(day, morningHour).isAfter(now)) {
          continue;
        }
        if (ahead > 2 && planned > 0) break;
        planned++;
        if (interestAddedFor(wallet, transactions, day)) continue;

        add(
          PlannedReminder(
            kind: ReminderKind.interest,
            key: 'interest:${wallet.id}:${day.year}-${day.month}',
            at: at(day, morningHour),
            title: 'Interest from ${wallet.name} may be in',
            // Paid daily, it is the month's total that is added.
            body: payout.isDaily
                ? 'About ${formatPeso(expected)} this month after tax. Check your '
                      "app and add the month's total."
                : 'About ${formatPeso(expected)} after tax. Check your app and add '
                      'what it paid.',
            payload: 'interest:${wallet.id}',
          ),
        );
      }
    }
  }

  // Loans: on January 1, what borrowing cost in interest over the year, the
  // yearly figure an accountant would give. Interest counts when it is
  // charged, paid yet or not, and every peso only once: the interest inside
  // each payment made, each fixed charge dated in the year, and of an early
  // payoff only what it paid beyond those charges, which it settled.
  // Recording a payment or a charge plans this again, so the figure is the
  // year's own by the time it comes. Installments carry no interest.
  if (settings.isOn(ReminderKind.interest)) {
    final year = today.year;
    final cost = loanInterestForYear(
      year,
      debts: debts,
      transactions: transactions,
      interestCharges: interestCharges,
    );
    final total = cost.byLoan.values.fold<double>(0, (sum, v) => sum + v);

    if (isRecordableAmount(total)) {
      final largest = cost.byLoan.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final unpaid = isRecordableAmount(cost.unpaid)
          ? ' ${formatPeso(cost.unpaid)} of it is still unpaid.'
          : '';
      add(
        PlannedReminder(
          kind: ReminderKind.interest,
          key: 'installment-interest:$year',
          at: at(DateTime(year + 1, 1, 1), morningHour),
          title: 'Interest on your loans in $year',
          body: largest.length == 1
              ? 'Your ${largest.first.key} cost ${formatPeso(total)} in '
                    'interest.$unpaid'
              : 'Your loans cost ${formatPeso(total)} in interest: '
                    '${[for (final e in largest.take(3)) '${e.key} ${formatPeso(e.value)}'].join(', ')}.'
                    '$unpaid',
          payload: 'debts',
        ),
      );
    }
  }

  // Logging: on the ranking's weekdays this week, skipping today once
  // something is in.
  if (settings.isOn(ReminderKind.dailyLog)) {
    final weekdays =
        logReminderWeekdays[settings.timesFor(ReminderKind.dailyLog)]!;
    final loggedToday = transactions.any(
      (t) =>
          !t.isLegacy &&
          t.date.year == today.year &&
          t.date.month == today.month &&
          t.date.day == today.day,
    );

    for (var offset = loggedToday ? 1 : 0; offset < 7; offset++) {
      final day = today.add(Duration(days: offset));
      if (!weekdays.contains(day.weekday)) continue;
      add(
        PlannedReminder(
          kind: ReminderKind.dailyLog,
          key: 'log:${day.year}-${day.month}-${day.day}',
          at: at(day, eveningHour),
          title: 'Time to log your spending',
          body:
              "Add anything you've spent since you last logged, so Safe to "
              'Spend stays right.',
          payload: 'log',
        ),
      );
    }
  }

  planned.sort((a, b) => a.at.compareTo(b.at));
  return planned.take(maxPlannedReminders).toList();
}

/// "today", "tomorrow" or "in 3 days", for a bill due [before] days on.
String _whenDue(int before) => switch (before) {
  0 => 'today',
  1 => 'tomorrow',
  _ => 'in $before days',
};

/// "A", "A and B", "A, B and C", or the first three "and 2 more", so a
/// notification naming many bills still fits on the screen.
String _listNames(List<String> names) {
  if (names.length > 3) {
    return '${names.take(3).join(', ')} and ${names.length - 3} more';
  }
  if (names.length < 2) return names.join();
  return '${names.sublist(0, names.length - 1).join(', ')} and '
      '${names.last}';
}

/// Bills worth a notice on Home: unpaid, and overdue or due within [days].
List<BillInstance> billsDueSoon(
  Iterable<BillInstance> bills, {
  required DateTime now,
  int days = 3,
}) {
  final today = DateTime(now.year, now.month, now.day);
  final horizon = today.add(Duration(days: days));

  return bills
      .where(
        (bill) =>
            !bill.isSettled &&
            bill.remaining > 0 &&
            !DateTime(
              bill.dueDate.year,
              bill.dueDate.month,
              bill.dueDate.day,
            ).isAfter(horizon),
      )
      .toList()
    ..sort((a, b) => a.dueDate.compareTo(b.dueDate));
}

/// What borrowing cost in interest in [year], by loan, and how much of the
/// fixed charges dated in it is still owed.
///
/// Interest counts when it is charged, the way an accountant reports the
/// cost of a loan, and each peso once:
/// - the interest inside each payment made in the year;
/// - each fixed interest charge the lender made in the year, by its own
///   date, paid yet or not;
/// - of an early payoff in the year, only what it paid beyond the money
///   still owed and the charges still unpaid, since it settled them.
///
/// Paying a fixed charge is not counted again. What is unpaid is the
/// newest of the charges, since a payment covers the oldest first.
///
/// Payments of a debt no longer listed keep the name they were saved with.
({Map<String, double> byLoan, double unpaid}) loanInterestForYear(
  int year, {
  required List<Debt> debts,
  required List<AppTransaction> transactions,
  Map<String, List<FixedInterestCharge>> interestCharges = const {},
}) {
  final byLoan = <String, double>{};
  void count(String name, double amount) {
    if (amount > 0) byLoan[name] = (byLoan[name] ?? 0) + amount;
  }

  // What each loan's fixed interest charges have had paid on them, in any
  // year. Paying one is not counted again: it counted when it was charged.
  final chargesPaid = <Debt, double>{};
  Debt? chargeOf(AppTransaction t) {
    final id = t.billInstanceId;
    if (id == null) return null;
    for (final debt in debts) {
      final billId = debt.billId;
      if (billId != null && id.startsWith('${fixedInterestBillId(billId)}_')) {
        return debt;
      }
    }
    return null;
  }

  for (final t in transactions) {
    if (t.type != TransactionType.expense) continue;
    final debt = chargeOf(t);
    if (debt != null) chargesPaid[debt] = (chargesPaid[debt] ?? 0) + t.amount;
  }

  Debt? debtOf(AppTransaction t) {
    final id = t.billInstanceId;
    if (id == null) return null;
    for (final debt in debts) {
      final billId = debt.billId;
      if (billId != null && id.startsWith('${billId}_')) return debt;
    }
    return null;
  }

  // Early payoffs' interest, held back until the charges they settled are
  // known.
  final payoffInterest = <Debt, double>{};
  for (final t in transactions) {
    if (t.type != TransactionType.expense || t.interest <= 0) continue;
    if (t.date.year != year) continue;
    if (chargeOf(t) != null) continue;
    final debt = debtOf(t);
    if (debt == null) {
      count(t.note ?? 'Loan', t.interest);
    } else if (t.billInstanceId == payoffInstanceIdFor(debt.billId!)) {
      payoffInterest[debt] = (payoffInterest[debt] ?? 0) + t.interest;
    } else {
      count(debt.name, t.interest);
    }
  }

  var unpaid = 0.0;
  for (final debt in debts) {
    final charges = interestCharges[debt.id] ?? const <FixedInterestCharge>[];
    final inYear = charges
        .where((c) => c.periodDueDate.year == year)
        .fold<double>(0, (sum, c) => sum + c.amount);
    count(debt.name, inYear);
    // Paying covers the oldest charges first, so what is still owed is the
    // newest: this year's, up to what is owed in all.
    final allCharges = charges.fold<double>(0, (sum, c) => sum + c.amount);
    final owed = allCharges - (chargesPaid[debt] ?? 0);
    if (debt.status == DebtStatus.active && !debt.paidOffEarly && owed > 0) {
      unpaid += owed < inYear ? owed : inYear;
    }

    // A payoff settled what was still owed of the charges.
    final paidOff = payoffInterest[debt];
    if (paidOff != null) count(debt.name, paidOff - (owed > 0 ? owed : 0));
  }

  return (byLoan: byLoan, unpaid: unpaid);
}
