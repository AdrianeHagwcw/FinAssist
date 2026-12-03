import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../backend/models/app_transaction.dart';
import '../../backend/models/transfer_direction.dart';
import '../../backend/models/wallet.dart';
import '../providers/app_settings_provider.dart';
import '../theme/app_buttons.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../../backend/utils/date_format.dart';
import '../../backend/utils/money_format.dart';
import 'category_icon.dart';
import 'money_text.dart';

/// The icon for money lent out, or for money borrowed or paid back.
String loanIconAsset(AppTransaction transaction) =>
    transaction.type == TransactionType.expense
    ? 'assets/icons/lend-96.png'
    : 'assets/icons/loan-in-96.png';

/// Which way the money went, in one word, so a row says it outright
/// instead of leaving a plus or minus sign to carry the meaning alone.
///
/// Inflow and outflow change what you have. A deposit or a withdrawal only
/// moves money between your own pockets, so neither carries a sign. The
/// licensed CPA's rule names that move: money into cash in hand is a
/// withdrawal, money out of it is a deposit, and an account to account move
/// is a transfer. The word belongs to the transaction, so both wallets in a
/// transfer read it the same way.
///
/// A goal movement gets no word or sign here: the row names its Deposit,
/// Withdrawal or Transfer itself, and no money left the wallet.
({String label, String sign}) transactionDirection(
  AppTransaction transaction,
  List<Wallet> wallets,
) {
  switch (transaction.type) {
    case TransactionType.income:
      return (label: 'Inflow', sign: '+');
    case TransactionType.expense:
      return (label: 'Outflow', sign: '-');
    case TransactionType.transfer:
      return (
        label: TransferDirection.betweenWallets(
          from: _wallet(wallets, transaction.walletId),
          to: _wallet(wallets, transaction.toWalletId),
        ).label,
        sign: '',
      );
    case TransactionType.goal:
      return (label: '', sign: '');
    // Recorded, not moved: no sign, as for a goal.
    case TransactionType.savings:
      return (label: 'Savings', sign: '');
  }
}

Wallet? _wallet(List<Wallet> wallets, String? id) {
  for (final wallet in wallets) {
    if (wallet.id == id) return wallet;
  }
  return null;
}

/// A wallet's name by id, including archived ones the list was given.
String walletNameFor(List<Wallet> wallets, String? id) {
  for (final wallet in wallets) {
    if (wallet.id == id) return wallet.name;
  }
  return 'a wallet';
}

/// One transaction in a list: what it was, which wallet, and the amount in
/// red, green or blue for money out, in, or moved.
class TransactionRow extends StatelessWidget {
  const TransactionRow({
    required this.transaction,
    required this.wallets,
    this.onTap,
    super.key,
  });

  final AppTransaction transaction;
  final List<Wallet> wallets;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final t = transaction;

    final color = switch (t.type) {
      TransactionType.expense => dangerColorOn(context),
      TransactionType.income => confirmColorOn(context),
      TransactionType.transfer => appPrimaryBlue,
      // A goal claim moves nothing, so it takes the neutral internal blue
      // rather than green or red.
      TransactionType.goal => appPrimaryBlue,
      TransactionType.savings => appPrimaryBlue,
    };
    final direction = transactionDirection(t, wallets);
    final masked = context.select<AppSettingsProvider, bool>(
      (settings) => settings.amountsMasked,
    );

    final wallet = walletNameFor(wallets, t.walletId);
    final goalName = t.note ?? 'Goal';
    // A goal reads like a transfer, with the goal as the other account:
    // "Cash → Laptop" into it, "Laptop → Cash" out of it.
    final title = switch (t.type) {
      TransactionType.transfer =>
        '$wallet → ${walletNameFor(wallets, t.toWalletId)}',
      TransactionType.goal =>
        t.isGoalWithdrawal ? '$goalName → $wallet' : '$wallet → $goalName',
      _ => t.title,
    };

    final details = [
      // A goal's word, as for a transfer: Deposit, Withdrawal or Transfer,
      // by whether the money is in cash on hand or a bank or e-wallet.
      if (t.isGoalMovement)
        movementDirection(t, wallets)!.label
      else if (direction.label.isNotEmpty)
        direction.label,
      // Then the time, so a run of rows can be scanned down when someone is
      // looking for "the one around seven".
      ?formatTransactionTime(t.date),
      // A transfer or goal row already names its wallet in the title.
      // A savings row names its savings in the note instead.
      if (t.type != TransactionType.transfer &&
          !t.isGoalMovement &&
          !t.isSavingsRecord)
        t.isLegacy ? 'Before wallets' : wallet,
      if (t.isBillPayment) 'Bill payment',
      // What this installment payment cost in interest, as Reports counts it.
      if (t.interest > 0) '${formatPeso(t.interest, masked: masked)} interest',
      // Interest income is what came in; the bank kept this as tax.
      if (t.taxWithheld > 0)
        '${formatPeso(t.taxWithheld, masked: masked)} tax withheld',
      // A goal's name is already in its title.
      if ((t.note ?? '').isNotEmpty && !t.isGoalMovement) t.note!,
    ].join(' · ');

    return Material(
      color: colors.card,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.border),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: switch (t.type) {
                  _ when t.isDebtMovement => Image.asset(
                    loanIconAsset(t),
                    width: 22,
                    height: 22,
                  ),
                  TransactionType.expense => CategoryIcon(t.label, size: 22),
                  TransactionType.income => Image.asset(
                    'assets/icons/icons8-money-transfer-96.png',
                    width: 22,
                    height: 22,
                  ),
                  TransactionType.transfer => Icon(
                    Icons.swap_horiz,
                    color: color,
                  ),
                  // The same icon as Goals on Home, so the row is known.
                  TransactionType.goal => Image.asset(
                    'assets/icons/icons8-goal-96.png',
                    width: 22,
                    height: 22,
                  ),
                  TransactionType.savings => Image.asset(
                    WalletPurpose.savings.iconAsset!,
                    width: 22,
                    height: 22,
                  ),
                },
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                    if (details.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        details,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: context.appColors.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              MoneyText(
                t.amount,
                sign: direction.sign.isEmpty ? null : direction.sign,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
