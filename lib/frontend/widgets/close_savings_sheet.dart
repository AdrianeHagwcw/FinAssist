import 'package:material_ui/material_ui.dart';

import '../../backend/models/app_transaction.dart';
import '../../backend/models/wallet.dart';
import '../../backend/utils/money_format.dart';
import '../theme/app_buttons.dart';
import '../theme/app_colors.dart';
import '../utils/amount_input_formatter.dart';
import 'savings_form_parts.dart';
import 'wallet_picker.dart';

/// What the user chose when closing savings: where the money goes, or that
/// the record was entered by mistake.
typedef SavingsClosing = ({
  bool mistake,
  double received,
  Map<String, double> to,
});

/// Closes a savings record the way a bank account is closed: its money goes
/// back to the wallets that put it in, or, if none did, to the one bank or
/// e-wallet picked. A time deposit closed before its end date asks what the
/// bank gave back. [total] is everything in it now. [allowMistake] offers
/// "Entered by mistake" for a record no wallet's money ever touched.
Future<SavingsClosing?> showCloseSavingsSheet(
  BuildContext context, {
  required Wallet wallet,
  required List<Wallet> wallets,
  required List<AppTransaction> transactions,
  required double total,
  required bool allowMistake,
}) => showModalBottomSheet<SavingsClosing>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: context.appColors.card,
  shape: const RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
  ),
  builder: (_) => CloseSavingsSheet(
    wallet: wallet,
    wallets: wallets,
    transactions: transactions,
    total: total,
    allowMistake: allowMistake,
  ),
);

class CloseSavingsSheet extends StatefulWidget {
  const CloseSavingsSheet({
    required this.wallet,
    required this.wallets,
    required this.transactions,
    required this.total,
    required this.allowMistake,
    super.key,
  });

  final Wallet wallet;
  final List<Wallet> wallets;
  final List<AppTransaction> transactions;
  final double total;
  final bool allowMistake;

  @override
  State<CloseSavingsSheet> createState() => _CloseSavingsSheetState();
}

class _CloseSavingsSheetState extends State<CloseSavingsSheet> {
  /// Only a time deposit still locked reaches this sheet, so it is closed
  /// early, and the bank decides what comes back.
  bool get _early => widget.wallet.isTimeDeposit;

  late final _receivedController = TextEditingController(
    text: formatAmountInput(widget.total),
  )..addListener(() => setState(() {}));

  String? _pickedId;
  bool _tried = false;

  @override
  void dispose() {
    _receivedController.dispose();
    super.dispose();
  }

  double? get _received => _early
      ? double.tryParse(_receivedController.text.trim().replaceAll(',', ''))
      : widget.total;

  Map<String, double> get _returns => savingsReturns(
    savings: widget.wallet,
    total: _received ?? 0,
    transactions: widget.transactions,
    wallets: widget.wallets,
  );

  /// Banks and e-wallets the money can go back to when no wallet put it in.
  List<Wallet> get _choices => [
    for (final wallet in widget.wallets)
      if (!wallet.archived && !wallet.isSetAside && wallet.isCashInBank) wallet,
  ];

  String _nameOf(String id) =>
      widget.wallets.where((w) => w.id == id).firstOrNull?.name ?? 'a wallet';

  String? get _problem {
    final received = _received;
    if (!isRecordableAmount(received)) return minimumAmountError;
    if (_returns.isNotEmpty) return null;
    if (_choices.isEmpty) return 'Add a bank or e-wallet to send it to first.';
    return _pickedId == null ? 'Choose where it goes.' : null;
  }

  void _close() {
    setState(() => _tried = true);
    if (_problem != null) return;
    final received = _received!;
    final returns = _returns;
    Navigator.pop<SavingsClosing>(context, (
      mistake: false,
      received: received,
      to: returns.isNotEmpty ? returns : {_pickedId!: received},
    ));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final wallet = widget.wallet;
    final received = _received;
    final returns = _returns;
    final problem = _tried ? _problem : null;
    final difference = received == null ? 0.0 : received - wallet.balance;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _early ? 'Close early' : 'Close ${wallet.name}',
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
              Text(
                _early
                    ? '${wallet.name} ends later. Closing it now usually '
                          'loses the interest, and the bank may charge a '
                          'penalty.'
                    : 'Its money goes back to your wallets. Every move shows '
                          'in Transactions, and its history stays.',
                style: TextStyle(fontSize: 13, color: colors.textBody),
              ),
              if (_early) ...[
                const FieldLabel('How much did the bank give back?'),
                TextField(
                  key: const Key('close-received'),
                  controller: _receivedController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: const [ThousandsSeparatorFormatter()],
                  decoration: outlinedFieldDecoration(
                    prefix: '₱ ',
                    hint: '0.00',
                    error: problem == minimumAmountError ? problem : null,
                    helper: difference < -0.005
                        ? 'You placed ${formatPeso(wallet.balance)}, so '
                              '${formatPeso(-difference)} is recorded as a '
                              'penalty for closing early.'
                        : difference > 0.005
                        ? 'You placed ${formatPeso(wallet.balance)}, so '
                              '${formatPeso(difference)} is recorded as '
                              'interest.'
                        : 'You placed ${formatPeso(wallet.balance)}.',
                  ),
                ),
              ],
              const FieldLabel('Where it goes'),
              if (returns.isNotEmpty)
                Text(
                  [
                    for (final entry in returns.entries)
                      '${formatPeso(entry.value)} back to ${_nameOf(entry.key)}',
                  ].join('\n'),
                  key: const Key('close-returns'),
                  style: TextStyle(color: colors.textPrimary, height: 1.5),
                )
              else
                WalletPicker(
                  key: const ValueKey('close-to'),
                  wallets: _choices,
                  selectedId: _pickedId,
                  label: 'Which bank or e-wallet gets it?',
                  helper: 'No wallet put money into it, so you pick one.',
                  errorText: problem == minimumAmountError ? null : problem,
                  onChanged: (id) => setState(() => _pickedId = id),
                ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: ElevatedButton(
                  key: const Key('close-and-return'),
                  onPressed: _close,
                  style: openButtonStyle(),
                  child: const Text(
                    'Close and return',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              if (widget.allowMistake) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    key: const Key('close-mistake'),
                    onPressed: () => Navigator.pop<SavingsClosing>(context, (
                      mistake: true,
                      received: 0,
                      to: const {},
                    )),
                    style: dangerButtonStyle(),
                    child: const Text(
                      'Entered by mistake',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
