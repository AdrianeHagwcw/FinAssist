import 'package:material_ui/material_ui.dart';

import '../../backend/models/app_transaction.dart';
import '../../backend/models/reminder.dart';
import '../../backend/models/wallet.dart';
import '../../backend/utils/money_format.dart';
import '../theme/app_buttons.dart';
import '../theme/app_colors.dart';
import 'interest_sheet.dart';

/// Shown on Home in the first days of a month an account pays interest, when
/// none has been added yet: the same nudge as the reminder, for a reminder
/// that was missed. FinAssist cannot see the bank, so it asks.
class InterestDueNotice extends StatelessWidget {
  const InterestDueNotice({
    required this.wallets,
    required this.transactions,
    this.today,
    this.onAdded,
    super.key,
  });

  final List<Wallet> wallets;
  final List<AppTransaction> transactions;
  final DateTime? today;

  /// Called after interest is added, so Home can refresh.
  final VoidCallback? onAdded;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final due = interestDue(wallets, transactions, today ?? DateTime.now());
    if (due.isEmpty) return const SizedBox.shrink();
    final many = due.length > 1;
    final first = due.first;

    return Container(
      key: const Key('interest-due'),
      width: double.infinity,
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.primaryTint,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Image.asset(
                'assets/icons/icons8-cat-interest-96.png',
                width: 22,
                height: 22,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  many
                      ? '${due.length} accounts may have paid interest'
                      : '${first.wallet.name} may have paid interest',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: colors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            many
                ? 'Check each app and add what came in.'
                : 'About ${formatPeso(first.expected)} after tax. Check your '
                      '${first.wallet.name} app and add what came in.',
            style: TextStyle(fontSize: 13, height: 1.4, color: colors.textBody),
          ),
          if (many) ...[
            const SizedBox(height: 8),
            for (final item in due)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  '${item.wallet.name} · about ${formatPeso(item.expected)}',
                  style: TextStyle(fontSize: 12, color: colors.textBody),
                ),
              ),
          ],
          const SizedBox(height: 10),
          ElevatedButton(
            key: const Key('interest-due-add'),
            onPressed: () => _addEach(context, due),
            style: openButtonStyle(height: 44),
            child: const Text('Add interest'),
          ),
        ],
      ),
    );
  }

  /// Asks about each account in turn, stopping if the user backs out.
  Future<void> _addEach(
    BuildContext context,
    List<({Wallet wallet, double expected})> due,
  ) async {
    var added = false;
    for (final item in due) {
      if (!await showAddInterestSheet(context, wallet: item.wallet)) break;
      added = true;
      if (!context.mounted) return;
    }
    if (added) onAdded?.call();
  }
}
