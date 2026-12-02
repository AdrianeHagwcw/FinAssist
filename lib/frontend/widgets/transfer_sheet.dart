import 'package:material_ui/material_ui.dart';

import '../../backend/models/app_transaction.dart';
import '../../backend/models/goal.dart';
import '../../backend/models/transfer_direction.dart';
import '../../backend/models/wallet.dart';
import '../../backend/services/goal_service.dart';
import '../../backend/services/wallet_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_buttons.dart';
import '../../backend/utils/money_format.dart';
import 'check_after_save.dart';
import 'service_charge_field.dart';
import 'wallet_picker.dart';
import 'wallet_split_picker.dart';

/// Moves money from one wallet into one or more others. Returns true when a
/// transfer was saved.
Future<bool> showTransferSheet(
  BuildContext context, {
  Stream<List<Wallet>>? wallets,
  List<Wallet>? initialWallets,
  Stream<List<AppTransaction>>? transactions,
  List<AppTransaction>? initialTransactions,
  String? fromWalletId,
  String? toWalletId,
  double? initialAmount,
  bool fromSavings = false,
  Goal? goal,
}) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.appColors.card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (context) => TransferSheet(
      wallets: wallets,
      initialWallets: initialWallets,
      transactions: transactions,
      initialTransactions: initialTransactions,
      initialFromWalletId: fromWalletId,
      initialToWalletId: toWalletId,
      initialAmount: initialAmount,
      fromSavings: fromSavings,
      goal: goal,
    ),
  );

  return saved ?? false;
}

class TransferSheet extends StatefulWidget {
  const TransferSheet({
    this.wallets,
    this.initialWallets,
    this.transactions,
    this.initialTransactions,
    this.goals,
    this.onSave,
    this.initialFromWalletId,
    this.initialToWalletId,
    this.initialAmount,
    this.fromSavings = false,
    this.goal,
    super.key,
  });

  /// Replaces the live wallet list. Used by tests, which can't load Firebase.
  final Stream<List<Wallet>>? wallets;

  /// Opened from a goal: only that goal's money moves, out of the everyday
  /// wallets it sits in, and it stays set aside for the goal where it lands.
  final Goal? goal;

  /// Opened from Savings: the money comes out of a savings record (a time
  /// deposit only once it has matured) and goes into everyday wallets.
  final bool fromSavings;

  /// Wallets already loaded by the screen that opened this sheet.
  final List<Wallet>? initialWallets;

  /// Replaces the live history used to calculate unrecorded simple interest.
  final Stream<List<AppTransaction>>? transactions;

  /// Transaction history already loaded by the screen that opened this sheet.
  final List<AppTransaction>? initialTransactions;

  /// Replaces the live goals, for what they hold in each wallet. Used by
  /// tests.
  final Stream<List<Goal>>? goals;

  /// Replaces saving. Used by tests.
  final void Function({
    required String fromWalletId,
    required Map<String, double> to,
    required double serviceCharge,
    required double interestAmount,
    required Map<String, double> chargedTo,
  })?
  onSave;

  /// The wallet the money starts in. Set when the sheet is opened from a
  /// particular wallet, so the user doesn't have to pick it again.
  final String? initialFromWalletId;

  /// Where the money is headed and how much, when the sheet is opened for
  /// one, such as a savings suggestion.
  final String? initialToWalletId;
  final double? initialAmount;

  @override
  State<TransferSheet> createState() => _TransferSheetState();
}

class _TransferSheetState extends State<TransferSheet>
    with CheckAfterSave, WatchesGoals {
  late final Stream<List<Wallet>> _wallets =
      widget.wallets ?? WalletService.watchWallets();
  late final Stream<List<AppTransaction>> _transactions =
      widget.transactions ??
      (widget.initialTransactions != null
          ? const Stream<List<AppTransaction>>.empty()
          : widget.wallets == null
          ? WalletService.watchTransactions()
          : Stream.value(const <AppTransaction>[]));

  final _formKey = GlobalKey<FormState>();
  final _chargeController = TextEditingController();

  /// The charge as typed, or zero while it is blank or not an amount.
  double get _charge => ServiceChargeField.amountOf(_chargeController);

  /// The one wallet in this transfer the user picked to pay the charge.
  /// Nothing is taken for it on its own.
  String? _feeWalletId;

  /// The wallets in this transfer: where it comes from, then where it goes.
  /// Only these can pay its charge, one of them, never a whole group.
  List<Wallet> _involved(Wallet source, List<Wallet> wallets) => [
    source,
    for (final wallet in wallets)
      if (wallet.id != source.id && (_to[wallet.id] ?? 0) > 0) wallet,
  ];

  /// The wallet paying the charge, while it is still in the transfer.
  Wallet? _feePayer(Wallet source, List<Wallet> wallets) => _involved(
    source,
    wallets,
  ).where((wallet) => wallet.id == _feeWalletId).firstOrNull;

  /// What [wallet] can pay the charge from: its spendable money once the
  /// transfer is done. A goal's money, moving or arriving, never counts.
  double _feeRoom(
    Wallet wallet,
    Wallet source,
    List<AppTransaction>? transactions,
  ) {
    final free = _freeFor(wallet, transactions);
    if (_goal != null) return free;
    final room = wallet.id == source.id
        ? free - _total
        : free + (_to[wallet.id] ?? 0);
    return room.clamp(0.0, double.infinity).toDouble();
  }

  /// Who pays the charge: the one wallet picked, or none.
  Map<String, double> _chargedTo(Wallet? payer) =>
      _charge <= 0 || payer == null ? const {} : {payer.id: _charge};

  late String? _fromId = widget.initialFromWalletId;

  /// How much goes into each wallet, by id.
  late Map<String, double> _to = {
    if (widget.initialToWalletId != null && (widget.initialAmount ?? 0) > 0)
      widget.initialToWalletId!: widget.initialAmount!,
  };

  double get _total =>
      _to.values.fold<double>(0, (sum, amount) => sum + amount);

  @override
  void initState() {
    super.initState();
    _chargeController.addListener(() => setState(() {}));
    watchGoals(given: widget.goals, walletsGiven: widget.wallets != null);
  }

  @override
  void dispose() {
    _chargeController.dispose();
    super.dispose();
  }

  /// The goal as it is now, so money it gets while the sheet is open shows.
  Goal? get _goal {
    final goal = widget.goal;
    if (goal == null) return null;
    return heldGoals.where((g) => g.id == goal.id).firstOrNull ?? goal;
  }

  /// What the goal holds in [wallet].
  double _goalHeldIn(Wallet wallet) => goalHeldByWallet(_goal!)[wallet.id] ?? 0;

  List<Wallet> _transferSources(List<Wallet> wallets) => [
    for (final wallet in wallets)
      if (canBeTransferSource(wallet) &&
          (_goal != null
              // Only the everyday wallets holding the goal's money. Goal
              // money in a savings record moves with Savings' own Transfer,
              // which writes down its interest first.
              ? !wallet.isSetAside && _goalHeldIn(wallet) > 0.005
              : (!widget.fromSavings || wallet.isSetAside) &&
                    (!wallet.isSetAside ||
                        wallet.isDemandDeposit ||
                        wallet.savingsType == SavingsKind.savingsDeposit ||
                        wallet.isTimeDeposit)))
        wallet,
  ];

  bool _usesCalculatedInterest(Wallet? wallet) =>
      wallet?.isSetAside == true &&
      wallet?.savingsType == SavingsKind.savingsDeposit;

  double _interestFor(Wallet wallet, List<AppTransaction>? transactions) {
    if (!_usesCalculatedInterest(wallet) || transactions == null) return 0;
    final unrecorded = wallet.estimatedUnrecordedSavingsDepositInterest(
      transactions: transactions,
    );
    if (unrecorded == null || !unrecorded.isFinite || unrecorded < 0) return 0;
    // What reaches the account, after the 20% tax the bank withholds.
    return afterTax(unrecorded);
  }

  /// The same interest before the tax, for showing what was withheld.
  double _grossInterestFor(Wallet wallet, List<AppTransaction>? transactions) {
    if (!_usesCalculatedInterest(wallet) || transactions == null) return 0;
    final unrecorded = wallet.estimatedUnrecordedSavingsDepositInterest(
      transactions: transactions,
    );
    if (unrecorded == null || !unrecorded.isFinite || unrecorded < 0) return 0;
    return roundToCentavo(unrecorded);
  }

  double _balanceFor(Wallet wallet, List<AppTransaction>? transactions) =>
      wallet.balance + _interestFor(wallet, transactions);

  /// The goals holding money, with this sheet's own goal always among them,
  /// so its money is never counted as free while the goals are loading.
  List<Goal> get _goalsHolding => [
    ...heldGoals,
    if (widget.goal case final goal?
        when !heldGoals.any((held) => held.id == goal.id))
      goal,
  ];

  double _freeFor(Wallet wallet, List<AppTransaction>? transactions) =>
      (_balanceFor(wallet, transactions) -
              goalMoneyInWallet(_goalsHolding, wallet.id))
          .clamp(0.0, double.infinity)
          .toDouble();

  /// What stops the transfer, or null. A transfer only moves money that is
  /// there and free: goal money stays put until it is taken out of the goal.
  String? _problem(
    Wallet? source,
    List<Wallet> wallets,
    List<AppTransaction>? transactions, {
    bool transactionsFailed = false,
  }) {
    if (source == null) return 'Choose the wallet it comes from.';
    if (!canBeTransferSource(source)) {
      return 'This time deposit is locked until its maturity date.';
    }
    if (_usesCalculatedInterest(source) && transactions == null) {
      return transactionsFailed
          ? 'Savings interest history is unavailable. Try again later.'
          : 'Loading the savings interest calculation. Please wait.';
    }
    final into = walletSplitProblem(
      purpose: SplitPurpose.receiving,
      amounts: _to,
      wallets: wallets,
      goals: heldGoals,
    );
    if (into != null) return into;
    if (_total <= 0) return 'Choose where it goes, then enter how much.';

    // The charge is spending: the one wallet picked pays it, from its
    // spendable money, never from a goal's money. With none picked yet, the
    // dropdown says so itself.
    final goal = _goal;
    final charge = _charge;
    final payer = _feePayer(source, wallets);
    final feeRoom = payer == null ? 0.0 : _feeRoom(payer, source, transactions);
    final feeProblem = charge <= 0 || payer == null
        ? null
        : charge > feeRoom + 0.005
        ? '${payer.name} only has ${formatPeso(feeRoom)} free to pay the '
              '${formatPeso(charge)} service charge.'
        : null;
    if (goal != null) {
      final held = _goalHeldIn(source);
      if (_total > held + 0.005) {
        return '${goal.name} only has ${formatPeso(held)} in ${source.name}.';
      }
      if (_total > source.balance + 0.005) {
        return '${source.name} only holds ${formatPeso(source.balance)}.';
      }
      return feeProblem;
    }

    // The charge may be paid from the From wallet, so it counts too.
    final fromCharge = _chargedTo(payer)[source.id] ?? 0.0;
    final total = _total + fromCharge;
    final withCharge = fromCharge > 0
        ? 'With the ${formatPeso(fromCharge)} service charge, that is '
              '${formatPeso(total)}. '
        : '';
    final balance = _balanceFor(source, transactions);
    if (total > balance + 0.005) {
      return '$withCharge${source.name} only holds '
          '${formatPeso(balance)}.';
    }

    final free = _freeFor(source, transactions);
    if (total > free + 0.005) {
      return '$withCharge${source.name} has ${formatPeso(free)} free to move. '
          'The other ${formatPeso(balance - free)} is set aside for '
          'goals.';
    }
    return feeProblem;
  }

  void _save(
    Wallet? source,
    List<Wallet> wallets,
    List<AppTransaction>? transactions, {
    bool transactionsFailed = false,
  }) {
    markTriedToSave();
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_problem(
              source,
              wallets,
              transactions,
              transactionsFailed: transactionsFailed,
            ) !=
            null ||
        source == null) {
      return;
    }

    final charge = _charge;
    final payer = _feePayer(source, wallets);
    // A charge is never taken without the wallet that pays it.
    if (charge > 0 && payer == null) return;
    final chargedTo = _chargedTo(payer);
    final interest = _interestFor(source, transactions);
    if (widget.onSave != null) {
      widget.onSave!(
        fromWalletId: source.id,
        to: _to,
        serviceCharge: charge,
        interestAmount: _usesCalculatedInterest(source) ? interest : 0,
        chargedTo: chargedTo,
      );
    } else if (_goal case final goal?) {
      GoalService.transferGoalMoney(
        goal,
        from: source.id,
        to: _to,
        serviceCharges: chargedTo,
        wallets: wallets,
      );
    } else if (_usesCalculatedInterest(source)) {
      WalletService.recordSavingsDepositTransfer(
        wallet: source,
        to: _to,
        serviceCharge: charge,
        chargedTo: chargedTo,
        transactions: transactions ?? const [],
      );
    } else {
      WalletService.recordTransfers(
        fromWalletId: source.id,
        to: _to,
        serviceCharge: charge,
        chargedTo: chargedTo,
        wallets: wallets,
      );
    }
    // This wallet usually charges the same again, so its fee is kept to
    // remind on the next transfer.
    if (widget.onSave == null && charge > 0 && source.serviceCharge != charge) {
      WalletService.rememberServiceCharge(source.id, charge);
    }

    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;

    return Padding(
      // Keeps the form above the on-screen keyboard.
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          child: StreamBuilder<List<Wallet>>(
            stream: _wallets,
            initialData: widget.initialWallets,
            builder: (context, snapshot) {
              final wallets = snapshot.data;

              if (wallets == null) {
                return const SizedBox(
                  height: 160,
                  child: Center(child: CircularProgressIndicator()),
                );
              }

              return StreamBuilder<List<AppTransaction>>(
                stream: _transactions,
                initialData: widget.initialTransactions,
                builder: (context, transactionSnapshot) {
                  final transactions = transactionSnapshot.data;
                  final transactionsFailed = transactionSnapshot.hasError;
                  final sources = _transferSources(wallets);
                  final from = sources.any((wallet) => wallet.id == _fromId)
                      ? _fromId
                      : defaultWalletId(sources);
                  final source = _walletById(sources, from);
                  final balance = source == null
                      ? null
                      : _balanceFor(source, transactions);
                  final free = source == null
                      ? null
                      : _freeFor(source, transactions);
                  final goal = _goal;
                  // A goal's money only moves between the wallets already
                  // holding it.
                  final destinations = goal != null ? sources : wallets;
                  final balances = {
                    for (final wallet in sources)
                      wallet.id: goal != null
                          ? _goalHeldIn(wallet)
                          : _freeFor(wallet, transactions),
                  };
                  final error = triedToSave
                      ? _problem(
                          source,
                          wallets,
                          transactions,
                          transactionsFailed: transactionsFailed,
                        )
                      : null;

                  return Form(
                    key: _formKey,
                    autovalidateMode: checkMode,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            width: 40,
                            height: 4,
                            decoration: BoxDecoration(
                              color: colors.border,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Transfer',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: colors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          goal != null
                              ? 'Move ${goal.name}\'s money to another wallet. '
                                    'It stays set aside for ${goal.name}.'
                              : widget.fromSavings
                              ? 'Move money out of your savings into your '
                                    'wallets.'
                              : 'Move money you already have from one wallet '
                                    'to others. Your total stays the same.',
                          style: TextStyle(
                            fontSize: 13,
                            color: colors.textMuted,
                          ),
                        ),
                        const SizedBox(height: 20),
                        if ((widget.fromSavings || goal != null) &&
                            (sources.isEmpty ||
                                !destinations.any(
                                  (w) =>
                                      !w.archived &&
                                      !w.isSetAside &&
                                      w.id != from,
                                )))
                          _NothingToMove(
                            noSavings: sources.isEmpty,
                            goalName: goal?.name,
                          )
                        else if (sources.isEmpty || wallets.length < 2)
                          _NeedsTwoWallets(walletCount: sources.length)
                        else ...[
                          WalletPicker(
                            wallets: sources,
                            selectedId: from,
                            label: 'From',
                            // Moving money on purpose is the one place savings
                            // can be picked as the source.
                            allowed: WalletPurpose.values.toSet(),
                            goals: heldGoals,
                            displayBalances: balances,
                            helper: source == null
                                ? null
                                : goal != null
                                ? '${goal.name} has ${formatPeso(_goalHeldIn(source))} '
                                      'in ${source.name}.'
                                : _usesCalculatedInterest(source) &&
                                      transactions == null
                                ? transactionsFailed
                                      ? 'Savings interest history is unavailable.'
                                      : 'Loading the savings interest calculation...'
                                : free == null || balance == null
                                ? null
                                : free < balance - 0.005
                                ? '${source.name} has ${formatPeso(free)} free to move'
                                : _usesCalculatedInterest(source) &&
                                      _interestFor(source, transactions) > 0
                                ? '${source.name} holds ${formatPeso(balance)}, '
                                      'including ${formatPeso(_interestFor(source, transactions))} '
                                      'interest: ${formatPeso(_grossInterestFor(source, transactions))} '
                                      'less ${formatPeso(interestTax(_grossInterestFor(source, transactions)))} '
                                      'tax (20%)'
                                : '${source.name} holds ${formatPeso(balance)}',
                            onChanged: (value) => setState(() {
                              _fromId = value;
                              _to = {..._to}..remove(value);
                            }),
                          ),
                          const SizedBox(height: 16),
                          WalletSplitPicker(
                            key: const ValueKey('transfer-to'),
                            wallets: destinations,
                            goals: heldGoals,
                            purpose: SplitPurpose.receiving,
                            question: 'Where is it going?',
                            // From Savings, and a goal's money, go to everyday
                            // wallets only.
                            includeSavings: !widget.fromSavings && goal == null,
                            // Each wallet shows the goal's money in it, the
                            // same as the goal screen, not what it has free.
                            shownAmounts: goal == null
                                ? null
                                : (
                                    amounts: goalHeldByWallet(goal),
                                    label: 'for ${goal.name}',
                                  ),
                            showSavingsGroup:
                                !widget.fromSavings && goal == null,
                            excludeWalletId: from,
                            initialAmounts: _to,
                            totalLabel: 'Moving',
                            onChanged: (amounts) =>
                                setState(() => _to = amounts),
                          ),
                          const SizedBox(height: 8),
                          ServiceChargeField(controller: _chargeController),
                          // The user picks the one wallet in this transfer
                          // that pays it, by name, never a group or both:
                          // nothing is taken on its own.
                          if (_charge > 0 && source != null) ...[
                            const SizedBox(height: 16),
                            WalletPicker(
                              key: const ValueKey('transfer-fee-from'),
                              wallets: _involved(source, wallets),
                              selectedId: _feeWalletId,
                              label: 'Service charge paid from',
                              // The From wallet may be a savings record.
                              allowed: WalletPurpose.values.toSet(),
                              displayBalances: {
                                for (final wallet in _involved(source, wallets))
                                  wallet.id: _feeRoom(
                                    wallet,
                                    source,
                                    transactions,
                                  ),
                              },
                              helper:
                                  'Only the wallets in this transfer. It comes '
                                  'out of their spendable money, never goal '
                                  'money.',
                              onChanged: (id) =>
                                  setState(() => _feeWalletId = id),
                            ),
                          ],
                          const SizedBox(height: 16),
                          if (error != null) ...[
                            Text(
                              error,
                              key: const Key('transfer-error'),
                              style: TextStyle(
                                color: dangerColorOn(context),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 10),
                          ],
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            height: 52,
                            child: ElevatedButton(
                              onPressed: () => _save(
                                source,
                                wallets,
                                transactions,
                                transactionsFailed: transactionsFailed,
                              ),
                              // Blue, as on the goal and Savings screens.
                              style: openButtonStyle(),
                              child: const Text(
                                'Transfer',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  static Wallet? _walletById(List<Wallet> wallets, String? id) {
    for (final wallet in wallets) {
      if (wallet.id == id) return wallet;
    }
    return null;
  }
}

class _NeedsTwoWallets extends StatelessWidget {
  const _NeedsTwoWallets({required this.walletCount});

  final int walletCount;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Text(
        walletCount == 0
            ? 'Add a wallet first, then you can move money between them.'
            : 'You need a second wallet before you can transfer. Add one from '
                  'the Wallet tab.',
        style: TextStyle(
          fontSize: 14,
          color: context.appColors.textMuted,
          height: 1.4,
        ),
      ),
    );
  }
}

/// Opened from Savings or a goal with nothing to move: no savings ready yet
/// (a time deposit waits for its maturity date), none of the goal's money in
/// an everyday wallet, or no wallet to move it into (for a goal, a second
/// wallet already holding its money).
class _NothingToMove extends StatelessWidget {
  const _NothingToMove({required this.noSavings, this.goalName});

  final bool noSavings;
  final String? goalName;

  @override
  Widget build(BuildContext context) {
    final goalName = this.goalName;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Text(
        goalName != null
            ? noSavings
                  ? 'None of $goalName\'s money is in a wallet it can be '
                        'moved from here.'
                  : 'All of $goalName\'s money is in one wallet, so there is '
                        'nowhere to move it.'
            : noSavings
            ? 'No savings are ready to move. A time deposit can be moved once '
                  'it matures.'
            : 'Add a wallet first, so the money has somewhere to go.',
        style: TextStyle(
          fontSize: 14,
          color: context.appColors.textMuted,
          height: 1.4,
        ),
      ),
    );
  }
}
