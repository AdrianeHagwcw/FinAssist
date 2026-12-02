import 'package:material_ui/material_ui.dart';

import '../../backend/models/goal.dart';
import '../../backend/models/transfer_direction.dart';
import '../../backend/models/wallet.dart';
import '../../backend/services/goal_service.dart';
import '../../backend/services/wallet_service.dart';
import '../theme/app_buttons.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../../backend/utils/date_format.dart';
import '../../backend/utils/money_format.dart';
import '../widgets/goal_funding_picker.dart';
import '../widgets/goal_progress.dart';
import '../widgets/goal_sheets.dart';
import '../widgets/money_text.dart';
import '../widgets/dialog_kit.dart';
import '../widgets/transfer_sheet.dart';

/// One goal: how far along it is, when it will be reached at this pace, and
/// every amount set aside for it.
class GoalDetailScreen extends StatefulWidget {
  const GoalDetailScreen({
    required this.goal,
    this.liveGoal,
    this.contributions,
    this.wallets,
    this.today,
    super.key,
  });

  /// The goal as it was when the screen opened.
  final Goal goal;

  /// Replace the live data. Used by tests.
  final Stream<Goal?>? liveGoal;
  final Stream<List<GoalContribution>>? contributions;
  final Stream<List<Wallet>>? wallets;
  final DateTime? today;

  @override
  State<GoalDetailScreen> createState() => _GoalDetailScreenState();
}

class _GoalDetailScreenState extends State<GoalDetailScreen> {
  late final Stream<Goal?> _goal =
      widget.liveGoal ?? GoalService.watchGoal(widget.goal.id);
  late final Stream<List<GoalContribution>> _contributions =
      widget.contributions ?? GoalService.watchContributions(widget.goal.id);
  late final Stream<List<Wallet>> _wallets =
      widget.wallets ?? WalletService.watchWallets(includeArchived: true);

  /// The latest wallets, for naming the delete's rows by where the money is.
  List<Wallet> _walletList = const [];

  /// What deleting [goal] does, with the rows it adds named as Transactions
  /// shows them: out of a goal into cash on hand is a Withdrawal, into a
  /// bank or e-wallet a Transfer.
  String _deleteMessage(Goal goal) {
    if (goal.setAside <= 0) return 'Its history is removed.';
    final name = goal.name;
    final cash = goalMoneyOnHandAndInBank([goal], _walletList).cash;
    // Anything not in a cash wallet reads as a Transfer, as its row does.
    final bank = goal.setAside - cash;
    final shows = cash > 0.005 && bank > 0.005
        ? 'In Transactions it shows as a Withdrawal from $name for the '
              '${formatPeso(cash)} in Cash on Hand, and a Transfer from '
              '$name for the ${formatPeso(bank)} in Cash in Bank.'
        : 'In Transactions it shows as a '
              '${cash > 0.005 ? 'Withdrawal' : 'Transfer'} from $name.';
    return 'Its history is removed and the ${formatPeso(goal.setAside)} set '
        'aside becomes spendable again. $shows No wallet balance changes, '
        'because that money never left your wallets.';
  }

  Future<void> _delete(Goal goal) async {
    final confirmed = await confirmDestructive(
      context,
      title: 'Delete ${goal.name}?',
      message: _deleteMessage(goal),
    );

    if (!confirmed) return;

    await GoalService.deleteGoal(goal);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _markUsed(Goal goal) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Mark this money as used?'),
        content: Text(
          'Record the ${formatPeso(goal.shownSaved)} as spent on '
          '${goal.name}. It stops being set aside, and the goal stays in '
          'Completed as something you achieved.\n\nRemember to log what you '
          'bought as an expense, so your wallet balance goes down.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            style: cancelTextStyle(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: confirmTextStyle(context),
            child: const Text('Mark as used'),
          ),
        ],
      ),
    );

    if (confirmed == true) GoalService.markUsed(goal);
  }

  /// Moves the goal's money between wallets. It stays set aside for it.
  void _transfer(Goal goal) {
    final open = _walletList.where((wallet) => !wallet.archived).toList();
    showTransferSheet(
      context,
      goal: goal,
      wallets: widget.wallets == null
          ? WalletService.watchWallets()
          : Stream.value(open),
      initialWallets: open,
      // A goal's money never comes out of a savings record here, so no
      // interest needs working out.
      initialTransactions: const [],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;

    return StreamBuilder<Goal?>(
      stream: _goal,
      builder: (context, goalSnapshot) {
        final goal = goalSnapshot.data ?? widget.goal;

        return Scaffold(
          backgroundColor: colors.pageBackground,
          appBar: AppBar(
            title: Text(
              goal.name,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            backgroundColor: appPrimaryBlue,
            foregroundColor: Colors.white,
            elevation: 0,
            actions: [
              PopupMenuButton<String>(
                tooltip: 'Goal options',
                onSelected: (value) {
                  if (value == 'edit') {
                    showGoalFormSheet(context, existing: goal);
                  }
                  if (value == 'delete') _delete(goal);
                },
                itemBuilder: (context) => [
                  menuItem(
                    value: 'edit',
                    label: 'Edit goal',
                    icon: Icons.edit_outlined,
                    color: appPrimaryBlue,
                  ),
                  menuItem(
                    value: 'delete',
                    label: 'Delete goal',
                    icon: Icons.delete_outline,
                    color: dangerColorOn(context),
                  ),
                ],
              ),
            ],
          ),
          body: StreamBuilder<List<GoalContribution>>(
            stream: _contributions,
            builder: (context, snapshot) {
              final contributions = snapshot.data ?? const <GoalContribution>[];

              return ListView(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
                children: [
                  _ProgressHeader(
                    goal: goal,
                    contributions: contributions,
                    now: widget.today ?? DateTime.now(),
                  ),
                  const SizedBox(height: 16),
                  if (goal.status == GoalStatus.completed) ...[
                    _CompletedCard(
                      goal: goal,
                      onNewGoal: () => showGoalFormSheet(context),
                      onUsed: () => _markUsed(goal),
                    ),
                    const SizedBox(height: 10),
                  ],
                  // Both ways to move the goal's money, side by side, so
                  // the card below reads as what the goal holds, not as
                  // something between two buttons.
                  Row(
                    children: [
                      if (goal.status != GoalStatus.used && goal.shownSaved > 0)
                        Expanded(
                          child: ElevatedButton(
                            onPressed: () => showContributionSheet(
                              context,
                              goal,
                              takeOut: true,
                            ),
                            style: dangerButtonStyle(),
                            child: const Text(
                              'Take money out',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      if (goal.status == GoalStatus.active &&
                          goal.shownSaved > 0)
                        const SizedBox(width: 10),
                      if (goal.status == GoalStatus.active)
                        Expanded(
                          child: ElevatedButton(
                            onPressed: () =>
                                showContributionSheet(context, goal),
                            style: confirmButtonStyle(),
                            child: const Text(
                              'Goal Deposit',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  StreamBuilder<List<Wallet>>(
                    stream: _wallets,
                    builder: (context, walletSnapshot) {
                      _walletList = walletSnapshot.data ?? _walletList;
                      // Whenever the goal holds money, however it got there.
                      if (goalHeldByWallet(goal).isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: _GoalFundingCard(
                          goal: goal,
                          wallets: walletSnapshot.data ?? const [],
                          onTransfer: () => _transfer(goal),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'History',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  StreamBuilder<List<Wallet>>(
                    stream: _wallets,
                    builder: (context, walletSnapshot) => _History(
                      contributions: contributions,
                      wallets: walletSnapshot.data ?? const [],
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}

class _GoalFundingCard extends StatelessWidget {
  const _GoalFundingCard({
    required this.goal,
    required this.wallets,
    required this.onTransfer,
  });

  final Goal goal;
  final List<Wallet> wallets;
  final VoidCallback onTransfer;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final byId = {for (final wallet in wallets) wallet.id: wallet};
    final amounts = goalHeldByWallet(goal);
    final sources = [
      for (final entry in amounts.entries)
        if (byId[entry.key] case final wallet?) (wallet, entry.value),
    ];
    // Cash wallets first, the way Home lists money.
    sources.sort(
      (a, b) => (a.$1.type == WalletType.cash ? 0 : 1).compareTo(
        b.$1.type == WalletType.cash ? 0 : 1,
      ),
    );
    final split = goalMoneyOnHandAndInBank([goal], wallets);
    // Only once the wallets have loaded, so nothing flashes as missing.
    final missing = wallets.isEmpty
        ? 0.0
        : amounts.entries
              .where((entry) => !byId.containsKey(entry.key))
              .fold<double>(0, (total, entry) => total + entry.value);
    final note = TextStyle(fontSize: 12, color: colors.textBody);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The summary: how much, and on which side, like Home's boxes.
          Row(
            children: [
              Expanded(
                child: Text(
                  'Where the money is',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: colors.textPrimary,
                  ),
                ),
              ),
              MoneyText(
                split.cash + split.bank,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  color: colors.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _PlaceTile(
                label: 'Cash on Hand',
                iconAsset: WalletType.cash.iconAsset,
                amount: split.cash,
              ),
              const SizedBox(width: 8),
              _PlaceTile(
                label: 'Cash in Bank',
                iconAsset: WalletType.bank.iconAsset,
                amount: split.bank,
              ),
            ],
          ),
          // The detail: each wallet the money sits in.
          const SizedBox(height: 14),
          Text(
            'In these wallets',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: colors.textMuted,
            ),
          ),
          const SizedBox(height: 2),
          GoalFundingList(sources: sources),
          if (missing > 0.005)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${formatPeso(missing)} in an account that is no longer '
                'listed.',
                style: note,
              ),
            ),
          // The money moves between the everyday wallets already holding it,
          // so it takes two of them.
          if (sources
                  .where(
                    (source) =>
                        !source.$1.isSetAside && canBeTransferSource(source.$1),
                  )
                  .length >
              1) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                key: const Key('goal-transfer'),
                onPressed: onTransfer,
                style: openButtonStyle(height: 46),
                child: const Text(
                  'Transfer',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
          Divider(height: 20, color: colors.border),
          Text(
            'The money stays in these wallets. It is only marked for this '
            'goal, so it is not counted as money you can spend.',
            style: note,
          ),
        ],
      ),
    );
  }
}

/// One side of where a goal's money sits, Cash on Hand or Cash in Bank, as a
/// small box like the ones on Home.
class _PlaceTile extends StatelessWidget {
  const _PlaceTile({
    required this.label,
    required this.iconAsset,
    required this.amount,
  });

  final String label;
  final String iconAsset;
  final double amount;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;

    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: colors.primaryTint,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Image.asset(iconAsset, width: 22, height: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: colors.textBody),
                  ),
                  MoneyText(
                    amount,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: colors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProgressHeader extends StatelessWidget {
  const _ProgressHeader({
    required this.goal,
    required this.contributions,
    required this.now,
  });

  final Goal goal;
  final List<GoalContribution> contributions;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final projected = projectedCompletion(goal, contributions, now: now);
    final done = goal.status != GoalStatus.active;
    // The same colors and words as the goal cards.
    final percent = goalPercent(goal.progress, reached: goal.isReached);
    final ringColor = getProgressColor(percent, dark: context.isDarkMode);

    String paceText;
    if (done) {
      paceText = goal.status == GoalStatus.used
          ? 'Reached and used.'
          : 'Target reached.';
    } else if (projected == null) {
      paceText = 'Save a couple of times and a finish date will show here.';
    } else if (goal.targetDate != null && projected.isAfter(goal.targetDate!)) {
      paceText =
          'At this pace you finish around ${formatShortDate(projected)}, '
          'after your target date.';
    } else {
      paceText =
          'At this pace you finish around ${formatShortDate(projected)}.';
    }

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        children: [
          SizedBox(
            width: 140,
            height: 140,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Eases to a new amount and color, like the cards.
                TweenAnimationBuilder<double>(
                  tween: Tween(
                    end: goal.isReached ? 1.0 : goal.progress.clamp(0.0, 1.0),
                  ),
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOut,
                  builder: (context, value, _) => TweenAnimationBuilder<Color?>(
                    tween: ColorTween(end: ringColor),
                    duration: const Duration(milliseconds: 300),
                    builder: (context, color, _) => CircularProgressIndicator(
                      value: value,
                      strokeWidth: 12,
                      backgroundColor: colors.track,
                      color: color,
                    ),
                  ),
                ),
                Center(
                  child: Text(
                    '$percent%',
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: ringColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            getProgressLabel(percent),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: ringColor,
            ),
          ),
          const SizedBox(height: 12),
          // Wraps under itself on a narrow phone instead of running off.
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              MoneyText(
                goal.shownSaved,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: colors.textPrimary,
                ),
              ),
              Text(
                ' of ${formatPeso(goal.targetAmount)}',
                style: TextStyle(
                  fontSize: 16,
                  color: context.appColors.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            [
              if (!done && goal.remaining > 0)
                '${formatPeso(goal.remaining)} to go',
              if (goal.targetDate != null)
                'Target ${formatShortDate(goal.targetDate!)}',
              'Priority #${goal.priority + 1}',
            ].join(' · '),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: context.appColors.textMuted),
          ),
          const SizedBox(height: 12),
          Text(
            paceText,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: colors.textBody),
          ),
          if (!done) _PlanLine(goal: goal, now: now),
        ],
      ),
    );
  }
}

class _CompletedCard extends StatelessWidget {
  const _CompletedCard({
    required this.goal,
    required this.onNewGoal,
    required this.onUsed,
  });

  final Goal goal;
  final VoidCallback onNewGoal;
  final VoidCallback onUsed;

  @override
  Widget build(BuildContext context) {
    final green = confirmColorOn(context);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: green.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.check_circle, color: green),
              const SizedBox(width: 8),
              Text(
                'You reached this goal!',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: green,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'The ${formatPeso(goal.shownSaved)} is still set aside. When you '
            'spend it on ${goal.name}, mark it as used.',
            style: TextStyle(fontSize: 13, color: context.appColors.textBody),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: onNewGoal,
                  style: openButtonStyle(height: 46),
                  child: const Text('Start a new goal'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  onPressed: onUsed,
                  style: confirmButtonStyle(height: 46),
                  child: const Text('Mark as used'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _History extends StatelessWidget {
  const _History({required this.contributions, required this.wallets});

  final List<GoalContribution> contributions;
  final List<Wallet> wallets;

  String _walletName(String? id) {
    for (final wallet in wallets) {
      if (wallet.id == id) return wallet.name;
    }
    return 'a wallet';
  }

  @override
  Widget build(BuildContext context) {
    if (contributions.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Text(
          'Nothing set aside yet.',
          style: TextStyle(color: context.appColors.textMuted),
        ),
      );
    }

    final colors = context.appColors;

    return Column(
      children: [
        for (final entry in contributions) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colors.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.border),
            ),
            child: Row(
              children: [
                Icon(
                  entry.isWithdrawal ? Icons.remove_circle : Icons.check_circle,
                  color: entry.isWithdrawal
                      ? dangerColorOn(context)
                      : confirmColorOn(context),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.isWithdrawal
                            ? 'Taken out, ${_walletName(entry.walletId)}'
                            : 'Set aside in ${_walletName(entry.walletId)}',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        formatShortDate(entry.date),
                        style: TextStyle(
                          fontSize: 12,
                          color: context.appColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                MoneyText(
                  entry.amount.abs(),
                  sign: entry.isWithdrawal ? '-' : '+',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: entry.isWithdrawal
                        ? dangerColorOn(context)
                        : confirmColorOn(context),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }
}

/// The goal's saving plan and whether the user is keeping up with it, the
/// same line as on its card.
class _PlanLine extends StatelessWidget {
  const _PlanLine({required this.goal, required this.now});

  final Goal goal;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final line = goalPlanLine(
      remaining: goal.remaining,
      targetDate: goal.targetDate,
      now: now,
      frequency: goal.frequency,
      custom: goal.customInterval,
      planStartedAt: goal.planStartedAt,
      planAmount: goal.planAmount,
      behind: behindPlan(goal, now: now),
    );
    if (line == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: GoalPlanNote(line),
    );
  }
}
