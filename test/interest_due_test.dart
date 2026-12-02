import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:testapp/backend/models/app_transaction.dart';
import 'package:testapp/backend/models/reminder.dart';
import 'package:testapp/backend/models/wallet.dart';
import 'package:testapp/frontend/providers/app_settings_provider.dart';
import 'package:testapp/frontend/theme/app_theme.dart';
import 'package:testapp/frontend/widgets/interest_due_notice.dart';
import 'package:testapp/frontend/widgets/interest_sheet.dart';
import 'package:testapp/frontend/widgets/savings_form_parts.dart';
import 'package:testapp/frontend/widgets/wallet_form_sheet.dart';

/// GoTyme at 3% on ₱10,000: ₱25 a month before tax, ₱20 after.
Wallet goTyme({
  InterestPayout payout = InterestPayout.monthly,
  DateTime? createdAt,
  bool archived = false,
}) => Wallet(
  id: 'gotyme',
  name: 'GoTyme Bank',
  type: WalletType.bank,
  balance: 10000,
  startingBalance: 10000,
  receivesIncome: false,
  archived: archived,
  sortOrder: 0,
  annualInterestRatePercent: 3,
  interestPayout: payout,
  createdAt: createdAt ?? DateTime(2026, 10, 15),
);

AppTransaction interestAdded(DateTime date) => AppTransaction(
  id: 'i1',
  type: TransactionType.income,
  amount: 20,
  label: interestIncomeLabel,
  date: date,
  walletId: 'gotyme',
);

void main() {
  group('interest that may have come in', () {
    final dec3 = DateTime(2026, 12, 3);

    test('asks in the first week of a month it pays, with the amount', () {
      final due = interestDue([goTyme()], const [], dec3);
      expect(due.single.wallet.id, 'gotyme');
      expect(due.single.expected, 20);
    });

    test('stops asking after the first week', () {
      expect(interestDue([goTyme()], const [], DateTime(2026, 12, 8)), isEmpty);
    });

    test('says nothing once it was added, even a few days early', () {
      expect(
        interestDue([goTyme()], [interestAdded(DateTime(2026, 11, 28))], dec3),
        isEmpty,
      );
    });

    test('an older interest entry does not count for this month', () {
      expect(
        interestDue([goTyme()], [interestAdded(DateTime(2026, 11, 2))], dec3),
        hasLength(1),
      );
    });

    test('never for an account added after the 1st, or not yet saved', () {
      expect(
        interestDue([goTyme(createdAt: DateTime(2026, 12, 2))], const [], dec3),
        isEmpty,
      );
    });

    test('only in the months it pays, and never for a removed account', () {
      // Every 3 months pays in January, April, July and October.
      expect(
        interestDue([goTyme(payout: InterestPayout.quarterly)], const [], dec3),
        isEmpty,
      );
      expect(interestDue([goTyme(archived: true)], const [], dec3), isEmpty);
    });
  });

  testWidgets('Home names the account and opens the interest form', (
    tester,
  ) async {
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => AppSettingsProvider(),
        child: MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: InterestDueNotice(
              wallets: [goTyme()],
              transactions: const [],
              today: DateTime(2026, 12, 3),
            ),
          ),
        ),
      ),
    );

    expect(find.text('GoTyme Bank may have paid interest'), findsOneWidget);
    expect(find.textContaining('About ₱20 after tax.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('interest-due-add')));
    await tester.pumpAndSettle();
    expect(find.text('Interest from GoTyme Bank'), findsOneWidget);
  });

  testWidgets('nothing shows when no interest is waiting', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: InterestDueNotice(
            wallets: [goTyme()],
            transactions: const [],
            today: DateTime(2026, 12, 20),
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('interest-due')), findsNothing);
  });

  testWidgets('Edit wallet asks how often it pays once a rate is typed', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    WalletDraft? draft;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async => draft = await showWalletFormSheet(
                  context,
                  existing: Wallet(
                    id: 'gotyme',
                    name: 'GoTyme Bank',
                    type: WalletType.bank,
                    balance: 10000,
                    startingBalance: 10000,
                    receivesIncome: false,
                    archived: false,
                    sortOrder: 0,
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.byType(InterestPayoutPicker), findsNothing);
    final rate = find.byKey(const Key('wallet-annual-interest-rate'));
    await tester.enterText(rate, '0');
    await tester.pump();
    expect(find.byType(InterestPayoutPicker), findsNothing);

    await tester.enterText(rate, '3');
    await tester.pump();
    expect(find.byType(InterestPayoutPicker), findsOneWidget);
    await tester.tap(find.byKey(const Key('interest-payout-quarterly')));
    await tester.pump();
    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();

    expect(draft!.annualInterestRatePercent, 3);
    expect(draft!.interestPayout, InterestPayout.quarterly);
  });

  testWidgets('interest added today keeps the time, so it lists on top', (
    tester,
  ) async {
    DateTime? saved;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: AddInterestSheet(
            wallet: goTyme(),
            today: DateTime(2026, 12, 3, 8, 7),
            onSave: (amount, date) => saved = date,
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('add-interest-save')));
    await tester.pump();

    expect(saved, DateTime(2026, 12, 3, 8, 7));
  });
}
