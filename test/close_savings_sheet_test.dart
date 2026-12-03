import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:testapp/backend/models/app_transaction.dart';
import 'package:testapp/backend/models/wallet.dart';
import 'package:testapp/frontend/theme/app_theme.dart';
import 'package:testapp/frontend/widgets/close_savings_sheet.dart';

/// What closing savings hands back: where the money goes, what the bank
/// gave back for a time deposit closed early, or that it was a mistake.
void main() {
  const bdo = Wallet(
    id: 'bdo',
    name: 'BDO',
    type: WalletType.bank,
    balance: 100,
    startingBalance: 100,
    receivesIncome: false,
    archived: false,
    sortOrder: 1,
  );
  final timeDeposit = Wallet(
    id: 'td',
    name: 'BPI Time Deposit',
    type: WalletType.other,
    balance: 50000,
    startingBalance: 0,
    receivesIncome: false,
    archived: false,
    sortOrder: 0,
    purpose: WalletPurpose.savings,
    savingsKind: SavingsKind.timeDeposit.name,
    maturityDate: DateTime(2030, 1, 1),
  );
  const demand = Wallet(
    id: 'dd',
    name: 'BPI Demand Deposit',
    type: WalletType.other,
    balance: 2000,
    startingBalance: 2000,
    receivesIncome: false,
    archived: false,
    sortOrder: 0,
    purpose: WalletPurpose.savings,
    savingsKind: 'demandDeposit',
  );
  final funded = AppTransaction(
    id: 'in',
    type: TransactionType.transfer,
    amount: 50000,
    label: 'Transfer',
    date: DateTime(2026, 1, 1),
    walletId: 'bdo',
    toWalletId: 'td',
  );

  Future<SavingsClosing? Function()> open(
    WidgetTester tester, {
    required Wallet wallet,
    List<AppTransaction> transactions = const [],
    bool allowMistake = false,
  }) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SavingsClosing? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async => result = await showCloseSavingsSheet(
                context,
                wallet: wallet,
                wallets: [wallet, bdo],
                transactions: transactions,
                total: wallet.balance,
                allowMistake: allowMistake,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return () => result;
  }

  testWidgets('closed early for more: the bank\'s figure goes back', (
    tester,
  ) async {
    final result = await open(
      tester,
      wallet: timeDeposit,
      transactions: [funded],
    );
    await tester.enterText(find.byKey(const Key('close-received')), '50200');
    await tester.pump();
    expect(find.textContaining('₱200 is recorded as interest'), findsOneWidget);
    await tester.tap(find.byKey(const Key('close-and-return')));
    await tester.pumpAndSettle();

    expect(result()!.mistake, isFalse);
    expect(result()!.received, 50200);
    expect(result()!.to, {'bdo': 50200.0});
  });

  testWidgets('nothing came back is not a closing', (tester) async {
    final result = await open(
      tester,
      wallet: timeDeposit,
      transactions: [funded],
    );
    await tester.enterText(find.byKey(const Key('close-received')), '');
    await tester.pump();
    await tester.tap(find.byKey(const Key('close-and-return')));
    await tester.pumpAndSettle();

    expect(find.text('Enter an amount of at least ₱0.01.'), findsOneWidget);
    expect(result(), isNull);
  });

  testWidgets('no wallet put money in: all of it to the one picked', (
    tester,
  ) async {
    final result = await open(tester, wallet: demand, allowMistake: true);
    await tester.tap(find.byKey(const ValueKey('close-to')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('BDO').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('close-and-return')));
    await tester.pumpAndSettle();

    expect(result()!.mistake, isFalse);
    expect(result()!.received, 2000);
    expect(result()!.to, {'bdo': 2000.0});
  });

  testWidgets('entered by mistake is offered only when allowed', (
    tester,
  ) async {
    await open(tester, wallet: demand);
    expect(find.text('Entered by mistake'), findsNothing);
  });

  testWidgets('entered by mistake hands back no wallets', (tester) async {
    final result = await open(tester, wallet: demand, allowMistake: true);
    await tester.tap(find.byKey(const Key('close-mistake')));
    await tester.pumpAndSettle();
    expect(result()!.mistake, isTrue);
    expect(result()!.to, isEmpty);
  });
}
