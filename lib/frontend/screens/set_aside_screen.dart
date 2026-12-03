import 'package:material_ui/material_ui.dart';

import '../../backend/models/app_transaction.dart';
import '../../backend/models/goal.dart';
import '../../backend/models/transfer_direction.dart';
import '../../backend/models/wallet.dart';
import '../widgets/transfer_sheet.dart';
import '../../backend/services/goal_service.dart';
import '../../backend/services/wallet_service.dart';
import '../theme/app_buttons.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../widgets/dialog_kit.dart';
import '../../backend/utils/money_format.dart';
import '../widgets/item_card.dart';
import '../widgets/money_text.dart';
import '../widgets/savings_form_parts.dart';
import '../widgets/set_aside_record_sheet.dart';
import '../widgets/close_savings_sheet.dart';
import '../widgets/matured_savings_sheet.dart';

/// The user's savings: the accounts they keep money in rather than spend
/// from, what is free in them, and what goals hold there.
///
/// This money is not counted in the Available Balance. Savings deposits and
/// demand deposits can be moved out any time; a time deposit waits for its
/// end date.
class SetAsideScreen extends StatefulWidget {
  const SetAsideScreen({
    this.wallets,
    this.transactions,
    this.goals,
    this.today,
    super.key,
  });

  /// Replaces the live wallets. Used by tests.
  final Stream<List<Wallet>>? wallets;

  /// Replaces live transactions for savings interest estimates in transfers.
  final Stream<List<AppTransaction>>? transactions;

  /// Replaces the live goals. Used by tests.
  final Stream<List<Goal>>? goals;

  /// Replaces the clock. Used by tests.
  final DateTime? today;

  @override
  State<SetAsideScreen> createState() => _SetAsideScreenState();
}

class _SetAsideScreenState extends State<SetAsideScreen> {
  late final Stream<List<Wallet>> _wallets =
      widget.wallets ?? WalletService.watchWallets();

  late final Stream<List<Goal>> _goals =
      widget.goals ?? GoalService.watchGoals();

  DateTime get _now => widget.today ?? DateTime.now();

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;

    return Scaffold(
      backgroundColor: colors.pageBackground,
      appBar: AppBar(
        title: const Text(
          'Savings',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
        ),
        centerTitle: true,
        backgroundColor: appPrimaryBlue,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: StreamBuilder<List<Wallet>>(
        stream: _wallets,
        builder: (context, walletSnapshot) {
          final wallets = walletSnapshot.data;

          if (wallets == null) {
            return const Center(child: CircularProgressIndicator());
          }

          return StreamBuilder<List<Goal>>(
            stream: _goals,
            builder: (context, goalsSnapshot) {
              return ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 100),
                children: _savings(
                  wallets,
                  goals: goalsSnapshot.data ?? const <Goal>[],
                  goalsLoaded: goalsSnapshot.hasData,
                ),
              );
            },
          );
        },
      ),
    );
  }

  /// The records behind the total, so a figure typed at sign up can still be
  /// fixed, and money can be moved out of one.
  List<Widget> _records(
    List<Wallet> wallets, {
    List<Goal> goals = const [],
    bool goalsLoaded = true,
  }) {
    final kept = [
      for (final wallet in wallets)
        if (!wallet.archived && wallet.purpose == WalletPurpose.savings) wallet,
    ];
    if (kept.isEmpty) return const [];

    return [
      const _SectionTitle('Your savings records'),
      const SizedBox(height: 10),
      // The same card as setup's savings step.
      for (final wallet in kept)
        ItemCard(
          key: Key('set-aside-record-${wallet.id}'),
          icon: Image.asset(savingsKindIcon(wallet.savingsType)),
          title: wallet.name,
          subtitle: savingsRecordSubtitle(
            name: wallet.name,
            kind: wallet.savingsType,
            balance: wallet.balance,
          ),
          onEdit: () => _editRecord(wallet),
          onDelete: goalsLoaded
              ? () => _closeRecord(wallet, goals: goals, wallets: wallets)
              : null,
          deleteKey: Key('delete-savings-${wallet.id}'),
          closes: true,
          details: [
            ...savingsRecordDetails(
              kind: wallet.savingsType,
              balance: wallet.balance,
              rate: wallet.earnsNoInterest
                  ? null
                  : wallet.annualInterestRatePercent,
              start: wallet.depositStartDate,
              end: wallet.maturityDate,
              interestUntilEnd: wallet.estimatedTimeDepositInterest(),
              promised: goalMoneyInWallet(goals, wallet.id),
              today: _now,
              payout: wallet.interestPayout,
            ),
            // Money is moved out with Transfer on the Savings card above,
            // which adds a savings deposit's simple interest as it goes.
          ],
        ),
      const SizedBox(height: 10),
    ];
  }

  Future<void> _editRecord(Wallet wallet) async {
    final saved = await showSetAsideRecordSheet(context, wallet: wallet);
    if (saved == true && mounted) setState(() {});
  }

  /// The transaction history, as the Transfer sheet reads it.
  Stream<List<AppTransaction>> get _history =>
      widget.transactions ??
      (widget.wallets == null
          ? WalletService.watchTransactions()
          : Stream.value(const <AppTransaction>[]));

  /// Opens Transfer with the live wallets and history, from Savings into
  /// wallets.
  Future<void> _openTransfer(List<Wallet> wallets) => showTransferSheet(
    context,
    fromSavings: true,
    wallets: widget.wallets == null
        ? WalletService.watchWallets()
        : Stream.value(wallets),
    initialWallets: wallets,
    transactions: _history,
  );

  /// Closes savings the way a bank account is closed, never erasing it: its
  /// money goes back to wallets, every move shows in Transactions, and its
  /// history stays. Only a record no wallet's money ever touched can be
  /// removed as entered by mistake.
  Future<void> _closeRecord(
    Wallet wallet, {
    required List<Goal> goals,
    required List<Wallet> wallets,
  }) async {
    final goalAmount = goalMoneyInWallet(goals, wallet.id);
    if (goalAmount > 0.005) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          shape: dialogShape,
          title: const Text('Move the goal money first'),
          content: Text(
            '${formatPeso(goalAmount)} in ${wallet.name} is set aside for '
            'goals. Take it out of those goals first, then close it.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }

    if (wallet.balance <= 0.005) {
      final confirmed = await confirmDestructive(
        context,
        title: 'Close ${wallet.name}?',
        message: 'It is empty, so no money moves. Its history stays.',
        action: 'Close',
        icon: Icons.cancel_outlined,
      );
      if (confirmed && mounted) WalletService.archiveWallet(wallet.id);
      return;
    }

    // Past its end date, a time deposit is claimed or renewed with what
    // the bank actually paid.
    if (wallet.isTimeDeposit && canBeTransferSource(wallet)) {
      await showMaturedSavingsSheet(
        context,
        wallet: wallet,
        wallets: wallets,
        goals: goals,
      );
      return;
    }

    final history = await _history.first;
    if (!mounted) return;
    final choice = await showCloseSavingsSheet(
      context,
      wallet: wallet,
      wallets: wallets,
      transactions: history,
      // A savings deposit's interest comes too, after the 20% tax.
      total:
          wallet.balance +
          (wallet.savingsType == SavingsKind.savingsDeposit
              ? wallet.unrecordedInterestAfterTax(transactions: history)
              : 0),
      allowMistake: !savingsTouchedWallets(wallet, history),
    );
    if (choice == null || !mounted) return;

    if (choice.mistake) {
      final confirmed = await confirmDestructive(
        context,
        title: 'Entered by mistake?',
        message:
            "No wallet's money ever went into ${wallet.name}, so it is "
            'removed and its ${formatPeso(wallet.balance)} leaves your '
            'totals. Transactions will show it was removed.',
        action: 'Remove',
      );
      if (confirmed && mounted) WalletService.removeSavings(wallet);
      return;
    }
    if (wallet.isTimeDeposit) {
      WalletService.closeTimeDepositEarly(
        wallet: wallet,
        received: choice.received,
        to: choice.to,
      );
    } else {
      WalletService.returnSavings(
        wallet: wallet,
        to: choice.to,
        transactions: history,
        wallets: wallets,
      );
    }
  }

  Future<void> _addRecord(
    List<Wallet> wallets, {
    List<Goal> goals = const [],
  }) async {
    final saved = await showSetAsideRecordSheet(
      context,
      wallets: wallets,
      // The goals this screen has read, for what each wallet has free. A
      // copy of its own, as the screen is already listening to the live
      // ones.
      goals: Stream.value(goals),
    );
    if (saved == true && mounted) setState(() {});
  }

  /// Shown even when there are no records at all, so savings left empty at
  /// sign up can still be started here.
  Widget _addRecordButton(List<Wallet> wallets, {List<Goal> goals = const []}) {
    // The same green Add button as the setup steps.
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: ElevatedButton(
        key: const Key('add-savings-record'),
        onPressed: () => _addRecord(wallets, goals: goals),
        style: confirmButtonStyle(),
        child: const Text(
          'Add Savings',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  List<Widget> _savings(
    List<Wallet> wallets, {
    List<Goal> goals = const [],
    bool goalsLoaded = false,
  }) {
    // Matches Home: only savings that can actually be drawn on. A time
    // deposit is named on its own.
    final walletTotal = walletBalanceFor(wallets, WalletPurpose.savings);

    return [
      _savingsTotals(
        wallets,
        goals: goals,
        goalsLoaded: goalsLoaded,
        walletTotal: walletTotal,
      ),
    ];
  }

  Widget _savingsTotals(
    List<Wallet> wallets, {
    required List<Goal> goals,
    required bool goalsLoaded,
    required double walletTotal,
  }) {
    final assignedToGoals = totalSetAsideInPurposeWallets(
      goals,
      wallets,
      WalletPurpose.savings,
    );
    // Contributions remain part of the savings' real balance, but are
    // already held inside their goals. Show only the amount that is still
    // free here. Taking money out of a goal returns it to this total.
    final available = (walletTotal - assignedToGoals)
        .clamp(0.0, double.infinity)
        .toDouble();
    // A time deposit can't be touched until it matures, so the total says
    // how much of it is ready and how much is locked.
    final locked = lockedSavingsBalance(wallets);

    // The goals themselves live in Goals; here is only the money:
    // what is free, what goals hold, and the records it sits in.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _TotalCard(
          total: available,
          parts: [
            if (locked > 0) ...[
              (
                label: 'Ready to use',
                amount: (available - locked)
                    .clamp(0.0, double.infinity)
                    .toDouble(),
                icon: Icons.check_circle_outline,
              ),
              (label: 'Locked', amount: locked, icon: Icons.lock_outline),
            ],
            // Money promised to goals, held apart from the total.
            if (assignedToGoals > 0)
              (
                label: 'Towards your goals',
                amount: assignedToGoals,
                icon: Icons.flag_outlined,
              ),
          ],
        ),
        const SizedBox(height: 24),
        ..._records(wallets, goals: goals, goalsLoaded: goalsLoaded),
        // Blue, just above the green Add Savings, so the two read apart.
        // From Savings, money comes out of savings into everyday wallets.
        SizedBox(
          height: 52,
          child: ElevatedButton(
            key: const Key('savings-transfer'),
            onPressed: () => _openTransfer(wallets),
            style: openButtonStyle(),
            child: const Text(
              'Transfer',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
        ),
        const SizedBox(height: 12),
        _addRecordButton(wallets, goals: goals),
      ],
    );
  }
}

/// What is saved, at the top of Savings: the total and how it splits. The
/// way to move it sits at the bottom, above Add Savings.
///
/// The screen's title already says Savings, so the card does not repeat it.
class _TotalCard extends StatelessWidget {
  const _TotalCard({required this.total, this.parts = const []});

  final double total;

  /// How the total splits, or what is held apart from it, each in a tile
  /// under it. Empty when there is nothing to split.
  final List<({String label, double amount, IconData icon})> parts;

  @override
  Widget build(BuildContext context) {
    Widget tile(({String label, double amount, IconData icon}) part) =>
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(part.icon, size: 14, color: Colors.white70),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      part.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              MoneyText(
                part.amount,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: appPrimaryBlue,
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.08),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Total savings',
                style: TextStyle(color: Colors.white70, fontSize: 14),
              ),
              const SizedBox(height: 4),
              MoneyText(
                total,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 34,
                  fontWeight: FontWeight.bold,
                ),
              ),
              // Two to a row, as Home shows cash on hand and cash in bank.
              if (parts.isNotEmpty) ...[
                const SizedBox(height: 16),
                for (var start = 0; start < parts.length; start += 2) ...[
                  if (start > 0) const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(child: tile(parts[start])),
                      const SizedBox(width: 10),
                      Expanded(
                        child: start + 1 < parts.length
                            ? tile(parts[start + 1])
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.bold,
        color: context.appColors.textPrimary,
      ),
    );
  }
}
