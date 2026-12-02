import 'package:material_ui/material_ui.dart';

import '../../backend/models/wallet.dart';
import '../../backend/services/wallet_service.dart';
import '../theme/app_buttons.dart';
import '../theme/app_colors.dart';
import '../../backend/utils/date_format.dart';
import '../../backend/utils/money_format.dart';
import 'check_after_save.dart';
import 'dialog_kit.dart';
import 'interest_breakdown.dart';
import 'savings_form_parts.dart';

/// Asks how much interest [wallet] paid and adds it as income there.
///
/// It starts on the interest from the rate less the 20% tax the bank
/// withholds, and can be changed if the app shows another figure.
/// Returns whether it was added.
Future<bool> showAddInterestSheet(
  BuildContext context, {
  required Wallet wallet,
  DateTime? today,
  void Function(double amount, DateTime date)? onSave,
}) async {
  final added = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.appColors.card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) =>
        AddInterestSheet(wallet: wallet, today: today, onSave: onSave),
  );
  return added ?? false;
}

class AddInterestSheet extends StatefulWidget {
  const AddInterestSheet({
    required this.wallet,
    this.today,
    this.onSave,
    super.key,
  });

  final Wallet wallet;
  final DateTime? today;

  /// Replaces saving. Used by tests.
  final void Function(double amount, DateTime date)? onSave;

  @override
  State<AddInterestSheet> createState() => _AddInterestSheetState();
}

class _AddInterestSheetState extends State<AddInterestSheet>
    with CheckAfterSave {
  late final DateTime _today = widget.today ?? DateTime.now();

  /// What the rate earns each time, before the 20% tax.
  late final double? _gross =
      widget.wallet.isSetAside &&
          widget.wallet.savingsType == SavingsKind.savingsDeposit
      ? null
      : widget.wallet.interestPerPayout;

  /// What should reach the account: the interest after the tax.
  late final double? _expected = _gross == null ? null : afterTax(_gross);

  late final _amountController = TextEditingController(
    text: _expected == null || !isRecordableAmount(_expected)
        ? ''
        : formatAmountInput(_expected),
  );
  // Now, so it sits with the day's other entries in the order it was added,
  // not at midnight below them.
  late DateTime _date = _today;

  @override
  void initState() {
    super.initState();
    recheckWhenChanged(_amountController);
  }

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(_today.year - 1),
      lastDate: _today,
    );
    if (picked != null) setState(() => _date = keepTimeOfDay(picked, _date));
  }

  double? get _amount =>
      double.tryParse(_amountController.text.trim().replaceAll(',', ''));

  void _save() {
    markTriedToSave();
    final amount = _amount;
    if (!isRecordableAmount(amount)) return;

    if (widget.onSave != null) {
      widget.onSave!(amount!, _date);
    } else {
      WalletService.recordInterest(
        wallet: widget.wallet,
        amount: amount!,
        date: _date,
      );
    }
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final wallet = widget.wallet;
    final expected = _expected;
    final error = triedToSave && !isRecordableAmount(_amount)
        ? minimumAmountError
        : null;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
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
              const SizedBox(height: 8),
              Row(
                children: [
                  Image.asset(wallet.iconAsset, width: 32, height: 32),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Interest from ${wallet.name}',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.maybePop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              DialogNote(
                text:
                    'Check your ${wallet.name} app for the interest it '
                    'paid, and enter that amount.',
              ),
              const SizedBox(height: 16),
              AmountField(
                controller: _amountController,
                label: 'Amount that came in',
                autofocus: false,
                helper: expected == null || !isRecordableAmount(expected)
                    ? null
                    : 'Change it if your app shows another amount.',
              ),
              if (_gross != null && isRecordableAmount(expected)) ...[
                const SizedBox(height: 4),
                Text(
                  'From the rate',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colors.textMuted,
                  ),
                ),
                InterestBreakdown(_gross),
              ],
              const FieldLabel('Date it came in'),
              PickDateField(
                date: _date,
                onTap: _pickDate,
                helper: 'The day your app shows it was paid.',
              ),
              if (error != null) ...[
                const SizedBox(height: 10),
                Text(
                  error,
                  style: TextStyle(
                    color: dangerColorOn(context),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: ElevatedButton(
                  key: const Key('add-interest-save'),
                  onPressed: _save,
                  style: confirmButtonStyle(),
                  child: const Text(
                    'Add Interest',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
