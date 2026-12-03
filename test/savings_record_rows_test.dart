import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'package:testapp/backend/models/app_transaction.dart';
import 'package:testapp/backend/models/transaction_filter.dart';
import 'package:testapp/backend/models/wallet.dart';
import 'package:testapp/backend/utils/transaction_csv.dart';
import 'package:testapp/frontend/providers/app_settings_provider.dart';
import 'package:testapp/frontend/theme/app_theme.dart';
import 'package:testapp/frontend/widgets/transaction_row.dart';

/// Savings added as already at the bank, or removed as a mistake: rows
/// that say what happened without moving any money.
void main() {
  const bpi = Wallet(
    id: 'bpi',
    name: 'BPI Demand Deposit',
    type: WalletType.other,
    balance: 20000,
    startingBalance: 20000,
    receivesIncome: false,
    archived: false,
    sortOrder: 0,
    purpose: WalletPurpose.savings,
  );

  AppTransaction row({bool added = true}) => AppTransaction(
    id: 't',
    type: TransactionType.savings,
    amount: 20000,
    label: added ? savingsAddedLabel : savingsRemovedLabel,
    date: DateTime(2026, 12, 3, 9, 30),
    walletId: 'bpi',
    note: 'BPI Demand Deposit',
  );

  group('deleting savings gives each wallet back what it put in', () {
    Wallet everyday(String id) => Wallet(
      id: id,
      name: id,
      type: WalletType.bank,
      balance: 0,
      startingBalance: 0,
      receivesIncome: false,
      archived: false,
      sortOrder: 1,
    );
    AppTransaction move(String from, String to, double amount, int day) =>
        AppTransaction(
          id: '$from$to$day',
          type: TransactionType.transfer,
          amount: amount,
          label: 'Transfer',
          date: DateTime(2026, 11, day),
          walletId: from,
          toWalletId: to,
        );
    final wallets = [bpi, everyday('bdo'), everyday('gcash')];

    test('what each put in, less what came back', () {
      expect(
        savingsReturns(
          savings: bpi,
          total: 7000,
          transactions: [
            move('bdo', 'bpi', 5000, 1),
            move('gcash', 'bpi', 3000, 2),
            move('bpi', 'gcash', 1000, 3),
          ],
          wallets: wallets,
        ),
        {'bdo': 5000.0, 'gcash': 2000.0},
      );
    });

    test(
      'interest or money there from the start goes to the biggest giver',
      () {
        expect(
          savingsReturns(
            savings: bpi,
            total: 8150.25,
            transactions: [
              move('bdo', 'bpi', 5000, 1),
              move('gcash', 'bpi', 3000, 2),
            ],
            wallets: wallets,
          ),
          {'bdo': 5150.25, 'gcash': 3000.0},
        );
      },
    );

    test('less in it than was put in: the earliest are paid back first', () {
      expect(
        savingsReturns(
          savings: bpi,
          total: 6000,
          transactions: [
            move('bdo', 'bpi', 5000, 1),
            move('gcash', 'bpi', 3000, 2),
          ],
          wallets: wallets,
        ),
        {'bdo': 5000.0, 'gcash': 1000.0},
      );
    });

    test('no wallet ever put money in: nothing to work out', () {
      expect(
        savingsReturns(
          savings: bpi,
          total: 20000,
          transactions: const [],
          wallets: wallets,
        ),
        isEmpty,
      );
    });
  });

  test('savings deposit interest is added after the 20% tax', () {
    final deposit = Wallet(
      id: 'sd',
      name: 'BDO Unibank Savings Deposit',
      type: WalletType.other,
      balance: 100000,
      startingBalance: 100000,
      receivesIncome: false,
      archived: false,
      sortOrder: 0,
      purpose: WalletPurpose.savings,
      savingsKind: SavingsKind.savingsDeposit.name,
      annualInterestRatePercent: 4,
      depositStartDate: DateTime(2026, 1, 1),
    );
    final asOf = DateTime(2026, 12, 1);
    final gross = deposit.estimatedUnrecordedSavingsDepositInterest(
      transactions: const [],
      asOf: asOf,
    )!;
    final added = deposit.unrecordedInterestAfterTax(
      transactions: const [],
      asOf: asOf,
    );

    expect(gross, greaterThan(0));
    expect(added, afterTax(gross));
    expect(added + interestTax(gross), closeTo(roundToCentavo(gross), 0.005));
  });

  test('moves no money and is neither money in nor out', () {
    final added = row();
    expect(added.balanceDeltaFor('bpi'), 0);
    expect(added.isInternalTransfer, isTrue);
    expect(inAndOut([added, row(added: false)]), (moneyIn: 0.0, moneyOut: 0.0));

    // Read back from the database as the same kind.
    final read = AppTransaction.fromMap('t', {
      'type': 'savings',
      'amount': 20000,
      'label': savingsRemovedLabel,
      'walletId': 'bpi',
    });
    expect(read.isSavingsRecord, isTrue);
    expect(read.balanceDeltaFor('bpi'), 0);
  });

  testWidgets('shows in Transactions by its own words, with no sign', (
    tester,
  ) async {
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => AppSettingsProvider(),
        child: MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: TransactionRow(transaction: row(), wallets: const [bpi]),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Savings Added'), findsOneWidget);
    expect(find.textContaining('Savings ·'), findsOneWidget);
    expect(find.textContaining('BPI Demand Deposit'), findsOneWidget);
    expect(find.text('₱20,000'), findsOneWidget);
  });

  test('is a Savings row in the exported file', () {
    final csv = buildTransactionCsv(
      [row(added: false)],
      walletNames: const {'bpi': 'BPI Demand Deposit'},
    );
    expect(
      csv,
      contains(',Savings,Savings Removed,20000.00,,,BPI Demand Deposit,'),
    );
  });
}
