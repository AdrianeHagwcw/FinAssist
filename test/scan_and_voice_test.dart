import 'dart:async';
import 'dart:convert';
import 'dart:math' show Point;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:testapp/frontend/widgets/transfer_sheet.dart';
import 'package:testapp/backend/models/bill.dart';
import 'package:testapp/backend/models/debt.dart';
import 'package:testapp/backend/models/wallet.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:speech_to_text/speech_to_text.dart' as speech;

import 'package:testapp/main.dart';
import 'package:testapp/backend/models/voice_command.dart';
import 'package:testapp/frontend/providers/app_settings_provider.dart';
import 'package:testapp/frontend/screens/add_expense_screen.dart';
import 'package:testapp/frontend/screens/income_waterfall_screen.dart';
import 'package:testapp/frontend/screens/ocr_screen.dart';
import 'package:testapp/frontend/screens/voice_recognition_screen.dart';
import 'package:testapp/backend/services/receipt_reader.dart';
import 'package:testapp/backend/services/speech_input.dart';
import 'package:testapp/frontend/widgets/advance_payment_sheet.dart';
import 'package:testapp/frontend/widgets/bill_payment_sheet.dart';
import 'package:testapp/frontend/widgets/loan_form_sheet.dart';

/// Stands in for the camera and the text reading.
class FakeReader extends ReceiptReader {
  FakeReader({this.photo = '/receipt.jpg', this.text = '', this.error});

  final String? photo;
  String text;
  Object? error;
  Completer<String>? reading;
  final sources = <ImageSource>[];

  @override
  Future<String?> pickPhoto(ImageSource source) async {
    sources.add(source);
    if (error != null) throw error!;
    return photo;
  }

  @override
  Future<String> readText(String path) => reading?.future ?? Future.value(text);
}

/// Stands in for the microphone; the test says what is heard and when it
/// stops.
class FakeSpeech extends SpeechInput {
  FakeSpeech({this.startProblem});

  final SpeechProblem? startProblem;
  ValueChanged<String>? hear;
  ValueChanged<SpeechProblem?>? end;
  var starts = 0;
  var stops = 0;

  /// What the last start asked for, so a test can tell a held listen from a
  /// tapped one.
  bool? stopOnSilenceAsked;

  /// The language the last start listened for.
  String? localeAsked;

  @override
  Future<SpeechProblem?> start({
    required ValueChanged<String> onWords,
    required ValueChanged<SpeechProblem?> onStopped,
    bool stopOnSilence = true,
    String? localeId,
  }) async {
    starts++;
    hear = onWords;
    end = onStopped;
    stopOnSilenceAsked = stopOnSilence;
    localeAsked = localeId;
    return startProblem;
  }

  @override
  Future<void> stop() async => stops++;
}

/// Plays Android's side of the speech plugin, sending what a real phone sends.
class AndroidSpeech {
  /// [initializeError] is the error code Android answers `initialize` with,
  /// as a phone without speech recognition does.
  AndroidSpeech(this.tester, {String? initializeError}) {
    _messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'initialize' && initializeError != null) {
        throw PlatformException(code: initializeError);
      }
      if (call.method == 'listen') listenArguments = call.arguments as Map;
      return switch (call.method) {
        'initialize' || 'has_permission' || 'listen' => true,
        _ => null,
      };
    });
  }

  static const channel = MethodChannel('plugin.csdcorp.com/speech_to_text');
  final WidgetTester tester;

  /// What the app asked for when it last started listening.
  Map<dynamic, dynamic> listenArguments = const {};

  TestDefaultBinaryMessenger get _messenger =>
      tester.binding.defaultBinaryMessenger;

  Future<void> _send(String method, String argument) async {
    await _messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, argument)),
      (_) {},
    );
  }

  Future<void> status(String status) => _send('notifyStatus', status);

  /// Words heard so far; [last] marks Android's final result.
  Future<void> words(String words, {bool last = false}) {
    return _send(
      'textRecognition',
      jsonEncode({
        'alternates': [
          {'recognizedWords': words, 'confidence': 0.9},
        ],
        'resultType': last ? 2 : 0,
      }),
    );
  }

  Future<void> error(String error) =>
      _send('notifyError', jsonEncode({'errorMsg': error, 'permanent': true}));

  void dispose() => _messenger.setMockMethodCallHandler(channel, null);
}

Future<void> pumpScreen(WidgetTester tester, Widget screen) async {
  await tester.pumpWidget(
    ChangeNotifierProvider(
      create: (_) => AppSettingsProvider(),
      child: MyApp(home: screen),
    ),
  );
  await tester.pump();
}

/// The text in the Add Expense field whose hint is [hint].
String fieldText(WidgetTester tester, String hint) {
  final field = tester.widget<TextField>(
    find.ancestor(of: find.text(hint), matching: find.byType(TextField)),
  );
  return field.controller!.text;
}

/// A phone bought on installment: ₱48,000 in 12 payments of ₱4,000, charged
/// to Cash, the first falling due Jun 10, 2026.
Debt phonePlan() => Debt(
  id: 'phone',
  direction: DebtDirection.iOwe,
  name: 'iPhone 15',
  category: DebtCategory.gadget,
  principal: 48000,
  perPayment: 4000,
  paymentCount: 12,
  firstDueDate: DateTime(2026, 6, 10),
  billId: 'bill',
  paidWithWalletId: 'cash',
  paidWithLabel: 'Cash',
  status: DebtStatus.active,
);

/// Another plan of the same shape, so a command that names none has two
/// to choose between.
Debt laptopPlan() => Debt(
  id: 'laptop',
  direction: DebtDirection.iOwe,
  name: 'Laptop',
  category: DebtCategory.gadget,
  principal: 24000,
  perPayment: 2000,
  paymentCount: 12,
  firstDueDate: DateTime(2026, 6, 10),
  billId: 'laptop-bill',
  paidWithWalletId: 'cash',
  paidWithLabel: 'Cash',
  status: DebtStatus.active,
);

/// One payment of the phone plan, waiting or made.
BillInstance occurrence(
  DateTime due, {
  double paid = 0,
  BillStatus status = BillStatus.unpaid,
}) => BillInstance(
  id: 'i${due.year}-${due.month}',
  billId: 'bill',
  name: 'iPhone 15',
  amount: 4000,
  category: 'Bills',
  dueDate: due,
  status: status,
  amountPaid: paid,
  debtId: 'phone',
);

const voiceCash = Wallet(
  id: 'cash',
  name: 'Cash',
  type: WalletType.cash,
  balance: 20000,
  startingBalance: 20000,
  receivesIncome: false,
  archived: false,
  sortOrder: 0,
);

void main() {
  group('Scan Receipt', () {
    testWidgets('starts with tips and two ways to get a photo', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpScreen(tester, OcrScreen(reader: FakeReader()));

      expect(find.text('Scan Receipt'), findsOneWidget);
      expect(find.text('Scan a receipt'), findsOneWidget);
      expect(find.text('For a clear scan'), findsOneWidget);
      expect(find.text('Take Photo'), findsOneWidget);
      expect(find.text('Choose from Gallery'), findsOneWidget);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });

    testWidgets('shows what it is doing, then the text it read', (
      tester,
    ) async {
      final reader = FakeReader()..reading = Completer<String>();
      await pumpScreen(tester, OcrScreen(reader: reader));

      await tester.tap(find.text('Take Photo'));
      await tester.pump();
      expect(find.text('Reading your receipt…'), findsOneWidget);

      reader.reading!.complete('JOLLIBEE\nTOTAL 150.00');
      await tester.pump();
      expect(find.text('Check the text'), findsOneWidget);
      expect(find.text('JOLLIBEE\nTOTAL 150.00'), findsOneWidget);
      expect(find.text('Retake'), findsOneWidget);
      expect(find.text('Use This'), findsOneWidget);
      // The total was read, so no retake is asked for.
      expect(find.byKey(const Key('retake-notice')), findsNothing);
    });

    testWidgets('an unreadable total asks for a clearer photo', (tester) async {
      // A blurred photo: the store reads, the total does not.
      final reader = FakeReader(text: 'JOLLIBEE\nT~T#L  ~~.~~');
      await pumpScreen(tester, OcrScreen(reader: reader));
      await tester.tap(find.text('Take Photo'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('retake-notice')), findsOneWidget);
      expect(find.text("Couldn't read the total"), findsOneWidget);
      expect(find.textContaining('Retake the photo'), findsOneWidget);
      // Still usable: the amount can be typed in the form.
      expect(find.text('Use This'), findsOneWidget);
    });

    testWidgets('Use This starts a new expense filled in from the receipt', (
      tester,
    ) async {
      final reader = FakeReader(text: 'JOLLIBEE\nTOTAL 150.00');
      await pumpScreen(
        tester,
        OcrScreen(reader: reader, wallets: Stream.value(const [])),
      );
      await tester.tap(find.text('Take Photo'));
      await tester.pump();

      // What will be filled in is shown first.
      expect(find.text('Filled in for you'), findsOneWidget);
      expect(find.text('₱150'), findsOneWidget);
      expect(find.text('Food'), findsOneWidget);
      expect(find.text('Jollibee'), findsOneWidget);

      await tester.tap(find.text('Use This'));
      await tester.pumpAndSettle();

      // Nothing is saved: the form is open for the user to check.
      expect(find.byType(AddExpenseScreen), findsOneWidget);
      expect(find.text('Check the text'), findsNothing);
      expect(fieldText(tester, '0.00'), '150');
      expect(fieldText(tester, 'What did you spend money on?'), 'Jollibee');
      expect(find.text('Notes (optional)'), findsNothing);
      expect(find.text('Food'), findsOneWidget);
      expect(
        find.text("Suggested for you. Change it if it's wrong."),
        findsOneWidget,
      );
    });

    testWidgets('a receipt with nothing recognisable leaves the form to the '
        'user', (tester) async {
      final reader = FakeReader(text: 'Thank you for shopping');
      await pumpScreen(
        tester,
        OcrScreen(reader: reader, wallets: Stream.value(const [])),
      );
      await tester.tap(find.text('Take Photo'));
      await tester.pump();
      expect(find.text('Filled in for you'), findsNothing);

      await tester.tap(find.text('Use This'));
      await tester.pumpAndSettle();
      expect(fieldText(tester, '0.00'), '');
      expect(find.text('Notes (optional)'), findsNothing);
    });

    testWidgets('backing out of the camera changes nothing', (tester) async {
      final reader = FakeReader(photo: null);
      await pumpScreen(tester, OcrScreen(reader: reader));

      await tester.tap(find.text('Take Photo'));
      await tester.pump();
      expect(find.text('Scan a receipt'), findsOneWidget);
      expect(reader.sources, [ImageSource.camera]);
    });

    testWidgets('no text found says what to try, and gallery retakes from '
        'the gallery', (tester) async {
      final reader = FakeReader();
      await pumpScreen(tester, OcrScreen(reader: reader));

      await tester.tap(find.text('Take Photo'));
      await tester.pump();
      expect(find.text('No text found'), findsOneWidget);
      expect(find.text('Take Photo'), findsOneWidget);

      reader.text = 'SM Supermarket';
      await tester.tap(find.text('Choose from Gallery'));
      await tester.pump();
      // In the text, and as the store found in it.
      expect(find.text('SM Supermarket'), findsNWidgets(2));
      await tester.tap(find.text('Choose Another'));
      await tester.pump();
      expect(reader.sources, [
        ImageSource.camera,
        ImageSource.gallery,
        ImageSource.gallery,
      ]);
    });

    testWidgets('a long receipt is taken in parts and read as one', (
      tester,
    ) async {
      final reader = FakeReader(
        text: 'PUREGOLD\nRice 5kg  250.00\nEggs  120.00',
      );
      await pumpScreen(
        tester,
        OcrScreen(reader: reader, wallets: Stream.value(const [])),
      );
      await tester.tap(find.text('Take Photo'));
      await tester.pump();
      expect(find.text('Part 1'), findsNothing, reason: 'one photo, no parts');
      expect(find.text('Filled in for you'), findsOneWidget);
      expect(find.text('₱465'), findsNothing);

      // The next photo overlaps the first by two lines.
      reader.text =
          'Rice 5kg  250.00\nEggs  120.00\nMilk  95.00\nTOTAL  465.00';
      await tester.tap(find.text('Add Next Part'));
      await tester.pump();
      expect(find.text('Part 1'), findsOneWidget);
      expect(find.text('Part 2'), findsOneWidget);
      expect(find.text('₱465'), findsOneWidget);
      expect(find.text('Puregold'), findsOneWidget);
      expect(reader.sources, [ImageSource.camera, ImageSource.camera]);

      await tester.tap(find.text('Use This'));
      await tester.pumpAndSettle();
      expect(fieldText(tester, '0.00'), '465');
      expect(find.text('Notes (optional)'), findsNothing);
    });

    testWidgets('Retake redoes the last part, and any part can be removed', (
      tester,
    ) async {
      final reader = FakeReader(text: 'SAVEMORE\nBread  50.00');
      await pumpScreen(tester, OcrScreen(reader: reader));
      await tester.tap(find.text('Take Photo'));
      await tester.pump();

      reader.text = 'blurry';
      await tester.tap(find.text('Add Next Part'));
      await tester.pump();
      expect(find.text('blurry'), findsOneWidget);

      reader.text = 'TOTAL  50.00';
      await tester.tap(find.text('Retake'));
      await tester.pump();
      expect(find.text('blurry'), findsNothing);
      expect(find.text('TOTAL  50.00'), findsOneWidget);
      expect(find.text('Part 2'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove part 1'));
      await tester.pump();
      expect(find.text('SAVEMORE\nBread  50.00'), findsNothing);
      expect(find.text('Part 1'), findsNothing, reason: 'one part left');
      expect(find.text('TOTAL  50.00'), findsOneWidget);
    });

    testWidgets('a part that fails to read keeps what was read so far', (
      tester,
    ) async {
      final reader = FakeReader(text: 'JOLLIBEE\nTOTAL 150.00');
      await pumpScreen(tester, OcrScreen(reader: reader));
      await tester.tap(find.text('Take Photo'));
      await tester.pump();

      reader.text = '';
      await tester.tap(find.text('Add Next Part'));
      await tester.pump();
      expect(find.text('JOLLIBEE\nTOTAL 150.00'), findsOneWidget);
      expect(find.text('Part 2'), findsNothing);
      expect(
        find.text('No text found in that photo, so nothing changed.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Retake'));
      await tester.pump();
      expect(
        find.text('JOLLIBEE\nTOTAL 150.00'),
        findsOneWidget,
        reason: 'a failed retake keeps the photo it was replacing',
      );

      reader.error = PlatformException(code: 'camera_access_denied');
      await tester.tap(find.text('Add Next Part'));
      await tester.pump();
      expect(find.text('Check the text'), findsOneWidget);
      expect(find.textContaining("Can't use the camera."), findsOneWidget);
    });

    testWidgets('photos taken out of order are put in order', (tester) async {
      const top = 'SAVEMORE MARKET\nOfficial Receipt\nRice  289.00';
      const bottom = 'Eggs  240.00\nTOTAL  529.00\nCASH  600.00';
      final reader = FakeReader(text: bottom);
      await pumpScreen(tester, OcrScreen(reader: reader));
      await tester.tap(find.text('Take Photo'));
      await tester.pump();
      expect(find.text('₱529'), findsOneWidget);

      reader.text = top;
      await tester.tap(find.text('Add Next Part'));
      await tester.pump();
      expect(
        tester.getTopLeft(find.text(top)).dy,
        lessThan(tester.getTopLeft(find.text(bottom)).dy),
      );
      expect(find.text('Savemore Market'), findsOneWidget, reason: 'store');
      expect(
        find.text(
          'Added as part 1, where it fits. Use the arrows to change the order.',
        ),
        findsOneWidget,
      );
      expect(find.byTooltip('Move part 1 up'), findsNothing);

      // Retake redoes the photo just taken, wherever it was put.
      reader.text = '$top\nBread  72.00';
      await tester.tap(find.text('Retake'));
      await tester.pump();
      expect(find.text('$top\nBread  72.00'), findsOneWidget);
      expect(find.text(bottom), findsOneWidget);

      // The order can always be changed by hand.
      await tester.tap(find.byTooltip('Move part 2 up'));
      await tester.pump();
      expect(
        tester.getTopLeft(find.text(bottom)).dy,
        lessThan(tester.getTopLeft(find.text('$top\nBread  72.00')).dy),
      );
    });

    testWidgets('a photo of another receipt is asked about first', (
      tester,
    ) async {
      const puregold = 'PUREGOLD\nRice  289.00\nTOTAL  289.00';
      const jollibee = 'JOLLIBEE\nChickenjoy  99.00\nTOTAL  99.00';
      final reader = FakeReader(text: puregold);
      await pumpScreen(tester, OcrScreen(reader: reader));
      await tester.tap(find.text('Take Photo'));
      await tester.pump();

      reader.text = jollibee;
      await tester.tap(find.text('Add Next Part'));
      await tester.pumpAndSettle();
      expect(find.text('A different receipt?'), findsOneWidget);
      expect(
        find.text(
          'It is from Jollibee, not Puregold. Each receipt is its own '
          'expense, so add only parts of this one.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.text("Don't Add"));
      await tester.pumpAndSettle();
      expect(find.text(jollibee), findsNothing);
      expect(find.text('Part 2'), findsNothing);
      expect(find.text('₱289'), findsOneWidget);

      await tester.tap(find.text('Add Next Part'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add Anyway'));
      await tester.pumpAndSettle();
      expect(find.text('Part 2'), findsOneWidget);
      expect(find.text(jollibee), findsOneWidget);
    });

    test('what shows a part is from another receipt', () {
      final now = DateTime(2026, 9, 19, 10);
      String? reason(List<String> parts, String part) =>
          anotherReceiptReason(parts, part, now: now);

      const top = 'SAVEMORE MARKET\nOfficial Receipt\n09/18/2026\nRice  289.00';
      const bottom = 'Eggs  240.00\nTOTAL  529.00\nCASH  600.00';

      // Parts of the same receipt, in either order.
      expect(reason(const [], top), isNull);
      expect(reason(const [top], bottom), isNull);
      expect(reason(const [bottom], top), isNull);
      expect(reason(const [top], 'Eggs  240.00\nMilk  98.50'), isNull);

      expect(
        reason(const [top], 'JOLLIBEE\nChickenjoy  99.00\nTOTAL  99.00'),
        'It is from Jollibee, not Savemore Market.',
      );
      expect(
        reason(const [bottom], 'Coke  45.00\nTOTAL  45.00'),
        'Its total is ₱45, not ₱529.',
      );
      expect(
        reason(const [top], 'Official Receipt\n09/16/2026\nCoke  45.00'),
        'It is dated Sep 16, 2026, not Sep 18, 2026.',
      );
      expect(
        reason(const [top], 'Official Receipt\nCoke  45.00'),
        'It starts like a new receipt.',
      );

      // Overlapping photos belong together, whatever else they show.
      expect(
        reason(const [
          'Official Receipt\nRice  289.00\nEggs  240.00',
        ], 'Rice  289.00\nEggs  240.00\nTOTAL  529.00'),
        isNull,
      );
    });

    test('a new part goes where it fits among the others', () {
      const top = 'SM SUPERMARKET\nOfficial Receipt\nRice  289.00';
      const middle = 'Eggs  240.00\nMilk  98.50';
      const bottom = 'Bread  72.00\nTOTAL  699.50\nCASH  1,000.00';

      expect(placeForPart(const [], top), 0);
      expect(placeForPart(const [top], middle), 1, reason: 'nothing to go on');
      expect(placeForPart(const [bottom], top), 0, reason: 'starts like a top');
      expect(
        placeForPart(const [bottom], middle),
        0,
        reason: 'no total, so before the part that has it',
      );
      expect(placeForPart(const [top, bottom], middle), 1);
      expect(placeForPart(const [top, middle], bottom), 2);

      // Overlapping photos settle it, even against the other clues.
      const upper = 'Official Receipt\nRice  289.00\nEggs  240.00\nMilk  98.50';
      const lower = 'Eggs  240.00\nMilk  98.50\nTOTAL  627.50';
      expect(placeForPart(const [lower], upper), 0);
      expect(placeForPart(const [upper], lower), 1);
    });

    test('parts are joined without the lines where photos overlap', () {
      expect(joinReceiptParts(const []), '');
      expect(joinReceiptParts(const ['A\n\nB  ']), 'A\nB');
      expect(
        joinReceiptParts(const [
          'STORE\nRice  50\nEggs  90',
          'rice 50\nEggs   90\nTOTAL  140',
        ]),
        'STORE\nRice  50\nEggs  90\nTOTAL  140',
        reason: 'case and spacing can differ between photos',
      );
      expect(
        joinReceiptParts(const ['STORE\nCoke  45', 'Coke  45\nTOTAL  90']),
        'STORE\nCoke  45\nCoke  45\nTOTAL  90',
        reason: 'one matching line may be a second item, so it stays',
      );
      expect(
        joinReceiptParts(const [
          'STORE\nInstant Noodles x10  95.00\nCanned Tuna x5  175.00',
          'Instant Noodles x1e  95.00\nCanned Tuna X5  175.00\nTOTAL  270.00',
        ]),
        'STORE\nInstant Noodles x10  95.00\nCanned Tuna x5  175.00\n'
        'TOTAL  270.00',
        reason: 'a character misread in one photo is still the same line',
      );
      expect(
        joinReceiptParts(const ['Coke  45\nFries  60', 'Coke  46\nFries  65']),
        'Coke  45\nFries  60\nCoke  46\nFries  65',
        reason: 'short lines must match exactly',
      );
    });

    test('receipt text comes back in printed rows, prices beside items', () {
      Rect at(double left, double top, [double width = 100]) =>
          Rect.fromLTWH(left, top, width, 20);

      // The reader lists names and prices as separate blocks.
      expect(
        readingOrder([
          ('1 Chickenjoy w/ Rice', at(10, 100, 200)),
          ('JOLLIBEE', at(80, 20)),
          ('1 Coke Float', at(10, 140, 150)),
          ('99.00', at(300, 103)), // a little lower: the photo is tilted
          ('45.00', at(300, 139)),
          ('TOTAL', at(10, 200)),
          ('204.00', at(300, 198)),
        ]),
        [
          'JOLLIBEE',
          '1 Chickenjoy w/ Rice  99.00',
          '1 Coke Float  45.00',
          'TOTAL  204.00',
        ],
      );
      expect(readingOrder(const []), isEmpty);
    });

    test('a tilted photo of a wide table still pairs labels with amounts', () {
      // Tilted so a row drops 1 pixel for every 10 to the right: an amount
      // 500 pixels away sits 50 pixels lower than its label, more than a
      // line apart, and would join the next row without the tilt taken out.
      Rect at(double left, double top) => Rect.fromLTWH(left, top, 80, 20);
      final pieces = [
        ('SUBTOTAL', at(10, 100)),
        ('120.00', at(510, 150)),
        ('VAT', at(10, 130)),
        ('12.86', at(510, 180)),
        ('TOTAL', at(10, 160)),
        ('120.00', at(510, 210)),
      ];

      expect(readingOrder(pieces, slope: 0.1), [
        'SUBTOTAL  120.00',
        'VAT  12.86',
        'TOTAL  120.00',
      ]);
      expect(readingOrder(pieces), isNot(contains('TOTAL  120.00')));
    });

    test('the tilt is the middle slope of the lines, ignoring tiny ones', () {
      List<Point<int>> line(int x, int y, int width, int drop) => [
        Point(x, y),
        Point(x + width, y + drop),
      ];
      expect(
        photoTilt([
          line(0, 0, 200, 20),
          line(0, 50, 300, 30),
          line(0, 90, 100, 60), // one odd line does not sway it
          line(0, 120, 10, 9), // too short to measure
        ]),
        0.1,
      );
      expect(photoTilt(const []), 0);
    });

    testWidgets('a blocked camera and a failed read get plain messages', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        OcrScreen(
          reader: FakeReader(
            error: PlatformException(code: 'camera_access_denied'),
          ),
        ),
      );
      await tester.tap(find.text('Take Photo'));
      await tester.pump();
      expect(find.text("Can't use the camera"), findsOneWidget);

      await pumpScreen(
        tester,
        OcrScreen(
          key: UniqueKey(),
          reader: FakeReader(error: StateError('decoder')),
        ),
      );
      await tester.tap(find.text('Take Photo'));
      await tester.pump();
      expect(find.text("Couldn't read that photo"), findsOneWidget);
      expect(find.textContaining('Bad state'), findsNothing);
    });
  });

  group('Voice Entry', () {
    test('add debt and add utang start the debt form command', () {
      for (final words in ['add debt', 'add utang']) {
        final command = interpretVoiceCommand(words, categories: const []);
        expect(command.type, VoiceCommandType.debt, reason: words);
      }
    });

    test('recognizes navigation commands for the available app sections', () {
      const commands = <(String, VoiceDestination)>[
        ('go home', VoiceDestination.home),
        ('open transaction history', VoiceDestination.transactions),
        ('open bill planner', VoiceDestination.bills),
        ('open wallets', VoiceDestination.wallet),
        ('open savings', VoiceDestination.savings),
        // Installments and Debts are two lists, each opened by its own words.
        ('open installments', VoiceDestination.installments),
        ('open installment', VoiceDestination.installments),
        ('show my loans', VoiceDestination.debts),
        ('open debts', VoiceDestination.debts),
        ('open goals', VoiceDestination.goals),
        ('open reports', VoiceDestination.reports),
        ('open settings', VoiceDestination.settings),
        ('scan receipt', VoiceDestination.scanReceipt),
        ('open AI assistant', VoiceDestination.assistant),
        ('manage expense categories', VoiceDestination.expenseCategories),
        ('open pay cycle history', VoiceDestination.payCycleHistory),
        ('open reminders', VoiceDestination.reminders),
        ('open help and support', VoiceDestination.help),
      ];

      for (final (words, destination) in commands) {
        final command = interpretVoiceCommand(words, categories: const []);
        expect(command.type, VoiceCommandType.navigation, reason: words);
        expect(command.destination, destination, reason: words);
      }
    });

    testWidgets('waits with an example and a labelled mic', (tester) async {
      final handle = tester.ensureSemantics();
      final speech = FakeSpeech();
      await pumpScreen(tester, VoiceRecognitionScreen(input: speech));

      expect(find.text('Voice Entry'), findsOneWidget);
      expect(find.text('Say what you want to do'), findsOneWidget);
      // Tagalog with English mixed in, the way most people talk, unless the
      // user picks English.
      expect(find.text('Tagalog / Taglish'), findsOneWidget);
      expect(find.text('“Sweldo 15,000”'), findsOneWidget);
      expect(find.text('“Buksan ang utang”'), findsOneWidget);
      expect(find.byTooltip('Hold to speak'), findsOneWidget);
      expect(speech.starts, 0);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });

    testWidgets('from Home it listens straight away and shows the words', (
      tester,
    ) async {
      final speech = FakeSpeech();
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: speech,
          wallets: Stream.value(const []),
        ),
      );
      await tester.pump();

      expect(speech.starts, 1);
      expect(find.text('Listening…'), findsOneWidget);
      expect(find.byTooltip('Stop listening'), findsOneWidget);

      speech.hear!('lunch at jollibee');
      await tester.pump();
      expect(find.text('lunch at jollibee'), findsOneWidget);

      speech.end!(null);
      await tester.pump();
      expect(find.text('Is this right?'), findsOneWidget);
      expect(find.text('Try Again'), findsOneWidget);

      await tester.tap(find.text('Use This'));
      await tester.pumpAndSettle();
      expect(find.byType(AddExpenseScreen), findsOneWidget);
      expect(
        fieldText(tester, 'What did you spend money on?'),
        'Lunch at jollibee',
      );
      expect(fieldText(tester, '0.00'), '', reason: 'the user adds it');
    });

    testWidgets('salary command opens Add Income with its details prefilled', (
      tester,
    ) async {
      final speech = FakeSpeech();
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: speech,
          wallets: Stream.value(const []),
          incomeScreenBuilder:
              ({double? initialAmount, String? initialSource}) =>
                  IncomeWaterfallScreen(
                    initialAmount: initialAmount,
                    initialSource: initialSource,
                    wallets: Stream.value(const []),
                    loadBills: () async => const [],
                    goals: Stream.value(const []),
                    cycles: Stream.value(const []),
                  ),
        ),
      );
      await tester.pump();
      speech.hear!('add salary 500');
      await tester.pump();
      speech.end!(null);
      await tester.pump();

      expect(find.text('Add income'), findsOneWidget);
      expect(find.text('₱500'), findsOneWidget);
      expect(find.text('Salary'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(find.byType(IncomeWaterfallScreen), findsOneWidget);
      final amountField = tester.widget<TextField>(
        find.byType(TextField).first,
      );
      expect(amountField.controller!.text, '500');
      expect(find.text('Salary'), findsOneWidget);
    });

    testWidgets('listens in the language picked, and remembers it', (
      tester,
    ) async {
      final speech = FakeSpeech();
      await pumpScreen(tester, VoiceRecognitionScreen(input: speech));

      await tester.tap(find.byTooltip('Hold to speak'));
      await tester.pump();
      expect(speech.localeAsked, 'fil-PH');
      await tester.tap(find.byTooltip('Stop listening'));
      await tester.pump();

      await tester.tap(find.byKey(const Key('voice-language-english')));
      await tester.pump();
      expect(find.text('“Add salary 500”'), findsOneWidget);
      expect(find.text('“Open debts”'), findsOneWidget);
      await tester.tap(find.byTooltip('Hold to speak'));
      await tester.pump();
      expect(speech.localeAsked, 'en-PH');
    });

    testWidgets('offline, there is no language to pick: English only', (
      tester,
    ) async {
      final online = StreamController<bool>();
      addTearDown(online.close);
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          input: FakeSpeech(),
          onlineStatus: online.stream,
        ),
      );

      online.add(false);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('voice-english-only')), findsOneWidget);
      expect(find.byKey(const Key('voice-language-filipino')), findsNothing);
      expect(find.text('“Add salary 500”'), findsOneWidget);

      // Back online, Tagalog is offered again, still picked.
      online.add(true);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('voice-english-only')), findsNothing);
      expect(find.byKey(const Key('voice-language-filipino')), findsOneWidget);
      expect(find.text('“Pamasahe 50 pesos”'), findsOneWidget);
    });

    testWidgets('a number the phone split in two shows as one', (tester) async {
      final speech = FakeSpeech();
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(autoStart: true, input: speech),
      );
      await tester.pump();
      // "Add salary one thousand fifty", said with a pause.
      speech.hear!('add salary 1000 50');
      await tester.pump();
      expect(find.text('add salary 1050'), findsOneWidget);
      speech.end!(null);
      await tester.pump();

      expect(find.text('add salary 1050'), findsOneWidget);
      expect(find.text('₱1,050'), findsOneWidget);
    });

    testWidgets('a Tagalog bill command shows what it heard, then Add Bill', (
      tester,
    ) async {
      final speech = FakeSpeech();
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(autoStart: true, input: speech),
      );
      await tester.pump();
      speech.hear!('magdagdag ng bill meralco dalawang libo limandaan');
      await tester.pump();
      speech.end!(null);
      await tester.pump();

      expect(find.text('Add a bill'), findsOneWidget);
      expect(find.text('Meralco'), findsOneWidget);
      expect(find.text('₱2,500'), findsOneWidget);

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      final name = tester.widget<TextField>(find.byType(TextField).first);
      expect(name.controller!.text, 'Meralco');
      final amount = tester.widget<TextField>(find.byType(TextField).at(1));
      expect(amount.controller!.text, '2500');
    });

    testWidgets('a detail not heard is left for the form', (tester) async {
      final speech = FakeSpeech();
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(autoStart: true, input: speech),
      );
      await tester.pump();
      speech.hear!('add installment phone');
      await tester.pump();
      speech.end!(null);
      await tester.pump();

      expect(find.text('Add an installment'), findsOneWidget);
      expect(find.text('Phone'), findsOneWidget);
      expect(find.text('You fill this in next'), findsNWidgets(2));
    });

    testWidgets('saying add utang opens the Add Debt form', (tester) async {
      final speech = FakeSpeech();
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: speech,
          wallets: Stream.value(const <Wallet>[]),
        ),
      );
      await tester.pump();
      speech.hear!('add utang');
      await tester.pump();
      speech.end!(null);
      await tester.pump();

      expect(find.text('Add a debt'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(find.byType(LoanFormSheet), findsOneWidget);
      expect(find.text('Add Debt'), findsOneWidget);
    });

    testWidgets('a transfer fills in the wallets that were named', (
      tester,
    ) async {
      final speech = FakeSpeech();
      Wallet wallet(String id, String name, WalletType type) => Wallet(
        id: id,
        name: name,
        type: type,
        balance: 5000,
        startingBalance: 5000,
        receivesIncome: false,
        archived: false,
        sortOrder: 0,
      );
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: speech,
          // Read twice: once to match the names, once by the form.
          wallets: Stream.multi(
            (stream) => stream
              ..add([
                wallet('cash', 'Cash', WalletType.cash),
                wallet('gcash', 'GCash', WalletType.ewallet),
              ])
              ..close(),
          ),
        ),
      );
      await tester.pump();
      speech.hear!('ilipat ang 500 mula sa cash papunta sa gcash');
      await tester.pump();
      speech.end!(null);
      await tester.pump();

      expect(find.text('Move money'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.byType(TransferSheet), findsOneWidget);
      final sheet = tester.widget<TransferSheet>(find.byType(TransferSheet));
      expect(sheet.initialFromWalletId, 'cash');
      expect(sheet.initialToWalletId, 'gcash');
      expect(sheet.initialAmount, 500);
    });

    testWidgets('navigation command opens the requested app section', (
      tester,
    ) async {
      final speech = FakeSpeech();
      VoiceDestination? destination;
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: speech,
          onNavigate: (value) => destination = value,
        ),
      );
      await tester.pump();
      speech.hear!('open wallets');
      await tester.pump();
      speech.end!(null);
      await tester.pump();

      expect(find.text('Wallets'), findsOneWidget);
      await tester.tap(find.text('Yes, Open'));
      await tester.pumpAndSettle();
      expect(destination, VoiceDestination.wallet);
    });

    testWidgets('opening debts works, said as debts', (tester) async {
      final speech = FakeSpeech();
      VoiceDestination? destination;
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: speech,
          onNavigate: (value) => destination = value,
        ),
      );
      await tester.pump();
      speech.hear!('open debts');
      await tester.pump();
      speech.end!(null);
      await tester.pump();

      expect(find.text('Debts'), findsOneWidget);
      await tester.tap(find.text('Yes, Open'));
      await tester.pumpAndSettle();
      expect(destination, VoiceDestination.debts);
    });

    testWidgets('saying loans still opens Debts, not Installments', (
      tester,
    ) async {
      final speech = FakeSpeech();
      VoiceDestination? destination;
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: speech,
          onNavigate: (value) => destination = value,
        ),
      );
      await tester.pump();
      speech.hear!('show my loans');
      await tester.pump();
      speech.end!(null);
      await tester.pump();

      expect(find.text('Debts'), findsOneWidget);
      await tester.tap(find.text('Yes, Open'));
      await tester.pumpAndSettle();
      expect(destination, VoiceDestination.debts);
    });

    testWidgets('opening installments works from voice', (tester) async {
      final speech = FakeSpeech();
      VoiceDestination? destination;
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: speech,
          onNavigate: (value) => destination = value,
        ),
      );
      await tester.pump();
      speech.hear!('open installments');
      await tester.pump();
      speech.end!(null);
      await tester.pump();

      expect(find.text('Installments'), findsOneWidget);
      await tester.tap(find.text('Yes, Open'));
      await tester.pumpAndSettle();
      expect(destination, VoiceDestination.installments);
    });

    testWidgets('asks before opening Scan Receipt and supports cancelling', (
      tester,
    ) async {
      final speech = FakeSpeech();
      VoiceDestination? destination;
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: speech,
          onNavigate: (value) => destination = value,
        ),
      );
      await tester.pump();
      speech.hear!('scan receipt');
      await tester.pump();
      speech.end!(null);
      await tester.pump();

      expect(find.text('Would you like to scan a receipt?'), findsOneWidget);
      expect(find.text('Yes, Scan Receipt'), findsOneWidget);
      expect(destination, isNull);

      await tester.tap(find.text('No, cancel'));
      await tester.pumpAndSettle();
      expect(destination, isNull);
      expect(find.text('Say what you want to do'), findsOneWidget);
    });

    testWidgets('opens Scan Receipt only after the user confirms', (
      tester,
    ) async {
      final speech = FakeSpeech();
      VoiceDestination? destination;
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: speech,
          onNavigate: (value) => destination = value,
        ),
      );
      await tester.pump();
      speech.hear!('please scan a receipt');
      await tester.pump();
      speech.end!(null);
      await tester.pump();

      expect(destination, isNull);
      await tester.tap(find.text('Yes, Scan Receipt'));
      await tester.pumpAndSettle();
      expect(destination, VoiceDestination.scanReceipt);
    });

    testWidgets('an amount said out loud fills the amount and category', (
      tester,
    ) async {
      final speech = FakeSpeech();
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: speech,
          wallets: Stream.value(const []),
        ),
      );
      await tester.pump();
      speech.hear!('lunch at jollibee 150 pesos');
      await tester.pump();
      speech.end!(null);
      await tester.pump();

      expect(find.text('Filled in for you'), findsOneWidget);
      expect(find.text('₱150'), findsOneWidget);
      expect(find.text('Food'), findsOneWidget);

      await tester.tap(find.text('Use This'));
      await tester.pumpAndSettle();
      expect(fieldText(tester, '0.00'), '150');
      expect(
        fieldText(tester, 'What did you spend money on?'),
        'Lunch at jollibee',
      );
      expect(find.text('Food'), findsOneWidget);
    });

    testWidgets('Stop keeps what was heard so far', (tester) async {
      final speech = FakeSpeech();
      await pumpScreen(tester, VoiceRecognitionScreen(input: speech));
      await tester.tap(find.byTooltip('Hold to speak'));
      await tester.pump();

      speech.hear!('taxi 200');
      await tester.pump();
      await tester.tap(find.byTooltip('Stop listening'));
      await tester.pump();

      expect(speech.stops, 1);
      expect(find.text('Is this right?'), findsOneWidget);
      expect(find.text('taxi 200'), findsOneWidget);
    });

    testWidgets('holding the mic listens until the finger lifts', (
      tester,
    ) async {
      final speech = FakeSpeech();
      await pumpScreen(tester, VoiceRecognitionScreen(input: speech));

      final gesture = await tester.startGesture(
        tester.getCenter(find.byTooltip('Hold to speak')),
      );
      await tester.pump(const Duration(seconds: 1));

      expect(speech.starts, 1);
      // Letting go is how the user says they are done, so a pause for
      // thought must not end it for them.
      expect(speech.stopOnSilenceAsked, isFalse);
      expect(
        find.text('Keep holding, and let go when you are done.'),
        findsOneWidget,
      );

      speech.hear!('taxi 200');
      await tester.pump();
      await gesture.up();
      await tester.pump();

      expect(speech.stops, 1);
      expect(find.text('Is this right?'), findsOneWidget);
      expect(find.text('taxi 200'), findsOneWidget);
    });

    testWidgets('a thumb that drifts while held keeps listening', (
      tester,
    ) async {
      final speech = FakeSpeech();
      await pumpScreen(tester, VoiceRecognitionScreen(input: speech));

      final gesture = await tester.startGesture(
        tester.getCenter(find.byTooltip('Hold to speak')),
      );
      await tester.pump(const Duration(milliseconds: 500));
      // Well past the few millimetres that cancel a tap.
      await gesture.moveBy(const Offset(12, 30));
      await tester.pump(const Duration(milliseconds: 500));

      expect(speech.stops, 0);
      expect(find.text('Listening…'), findsOneWidget);

      speech.hear!('taxi 200');
      await tester.pump();
      await gesture.up();
      await tester.pump();

      expect(speech.stops, 1);
      expect(find.text('taxi 200'), findsOneWidget);
    });

    testWidgets('a quick tap leaves listening on until the next tap', (
      tester,
    ) async {
      final speech = FakeSpeech();
      await pumpScreen(tester, VoiceRecognitionScreen(input: speech));

      // Too short to be a hold, so lifting off does not end it. Anyone who
      // cannot hold a button down still gets through the screen this way.
      final gesture = await tester.startGesture(
        tester.getCenter(find.byTooltip('Hold to speak')),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pump();

      expect(speech.starts, 1);
      expect(speech.stops, 0);
      expect(
        find.text('Speak now. Tap the mic again when you are done.'),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Stop listening'));
      await tester.pump();
      expect(speech.stops, 1);
    });

    testWidgets('opened from Home, nothing is held so a pause ends it', (
      tester,
    ) async {
      final speech = FakeSpeech();
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(autoStart: true, input: speech),
      );
      await tester.pump();

      expect(speech.starts, 1);
      expect(speech.stopOnSilenceAsked, isTrue);
    });

    testWidgets('hearing nothing, then the reason arriving late', (
      tester,
    ) async {
      final speech = FakeSpeech();
      await pumpScreen(tester, VoiceRecognitionScreen(input: speech));
      await tester.tap(find.byTooltip('Hold to speak'));
      await tester.pump();

      speech.end!(null);
      await tester.pump();
      expect(find.text("Didn't catch that"), findsOneWidget);
      expect(find.byTooltip('Hold to speak'), findsOneWidget);

      speech.end!(SpeechProblem.offline);
      await tester.pump();
      expect(find.text('No connection'), findsOneWidget);
    });

    testWidgets('offline without the language, it offers typing instead', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: FakeSpeech(startProblem: SpeechProblem.offline),
          wallets: Stream.value(const []),
        ),
      );
      await tester.pump();

      expect(find.text('No connection'), findsOneWidget);
      expect(find.textContaining('English (US) downloaded'), findsOneWidget);
      await tester.tap(find.byKey(const Key('voice-type-instead')));
      await tester.pumpAndSettle();
      expect(find.byType(AddExpenseScreen), findsOneWidget);
      expect(fieldText(tester, '0.00'), '', reason: 'nothing is filled in');
    });

    testWidgets('other problems have no typing button', (tester) async {
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: FakeSpeech(startProblem: SpeechProblem.unavailable),
        ),
      );
      await tester.pump();

      expect(find.text("Voice entry isn't available"), findsOneWidget);
      expect(find.byKey(const Key('voice-type-instead')), findsNothing);
    });

    testWidgets('a blocked microphone says how to fix it', (tester) async {
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: FakeSpeech(startProblem: SpeechProblem.noPermission),
        ),
      );
      await tester.pump();

      expect(find.text('The microphone is off'), findsOneWidget);
      expect(find.byTooltip('Hold to speak'), findsOneWidget);
    });

    testWidgets('a speech service that is off says what to check', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        VoiceRecognitionScreen(
          autoStart: true,
          input: FakeSpeech(startProblem: SpeechProblem.unavailable),
        ),
      );
      await tester.pump();

      expect(find.text("Voice entry isn't available"), findsOneWidget);
      expect(find.textContaining('Speech Services by Google'), findsOneWidget);
      expect(find.textContaining('error'), findsNothing, reason: 'no codes');
    });

    group('paying an installment', () {
      /// Hears [words], then ends the listen the way letting go does.
      Future<void> said(
        WidgetTester tester,
        FakeSpeech speech,
        String words,
      ) async {
        speech.hear!(words);
        await tester.pump();
        speech.end!(null);
        await tester.pump();
      }

      /// Voice Entry with the plans of [debts] and their payments standing
      /// in for Firestore, read on Jun 15, 2026.
      Future<void> openVoice(
        WidgetTester tester,
        FakeSpeech speech, {
        required List<Debt> debts,
        List<BillInstance> payments = const [],
      }) async {
        await pumpScreen(
          tester,
          VoiceRecognitionScreen(
            autoStart: true,
            input: speech,
            debts: Stream.value(debts),
            payments: Stream.value(payments),
            wallets: Stream.value(const [voiceCash]),
            today: DateTime(2026, 6, 15),
          ),
        );
        await tester.pump();
      }

      testWidgets('a Tagalog command opens Pay Now\'s own screen after the '
          'confirmation', (tester) async {
        final speech = FakeSpeech();
        await openVoice(
          tester,
          speech,
          debts: [phonePlan()],
          payments: [occurrence(DateTime(2026, 6, 10))],
        );

        await said(tester, speech, 'bayaran ang hulugan');

        // What will happen is shown first, the way every command is.
        expect(find.text('Pay this month\'s due?'), findsOneWidget);
        expect(find.text('Your installment or debt'), findsOneWidget);
        expect(
          find.textContaining('Pay Now for your installment'),
          findsOneWidget,
        );
        expect(find.text('Continue'), findsOneWidget);

        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();

        // The paying screen itself, not just the confirmation: the due is
        // there to be taken, from the wallets the money is in.
        expect(find.byType(BillPaymentSheet), findsOneWidget);
        expect(find.textContaining('still owing'), findsOneWidget);
        expect(find.text('Where are you paying from?'), findsOneWidget);
      });

      testWidgets('already paid says so, with the way on to paying ahead', (
        tester,
      ) async {
        final speech = FakeSpeech();
        await openVoice(
          tester,
          speech,
          debts: [phonePlan()],
          payments: [
            occurrence(
              DateTime(2026, 6, 10),
              paid: 4000,
              status: BillStatus.paid,
            ),
            occurrence(DateTime(2026, 7, 10)),
          ],
        );

        await said(tester, speech, 'pay my installment now');
        expect(find.text('Pay this month\'s due?'), findsOneWidget);
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();

        // The small screen says what is already done rather than opening
        // the sheet, with the one button going on to paying ahead.
        expect(find.byType(BillPaymentSheet), findsNothing);
        expect(find.byKey(const Key('mini-notice')), findsOneWidget);
        expect(find.text('This month\'s due is already paid'), findsOneWidget);
        expect(find.byKey(const Key('mini-notice-action')), findsOneWidget);
        expect(find.byKey(const Key('mini-notice-back')), findsOneWidget);
      });

      testWidgets('paying ahead opens the paying-ahead screen', (tester) async {
        final speech = FakeSpeech();
        await openVoice(
          tester,
          speech,
          debts: [phonePlan()],
          payments: [
            occurrence(
              DateTime(2026, 6, 10),
              paid: 4000,
              status: BillStatus.paid,
            ),
            occurrence(DateTime(2026, 7, 10)),
          ],
        );

        await said(tester, speech, 'hulog nang maaga');

        expect(find.text('Pay the next payment in advance?'), findsOneWidget);
        expect(find.text('Your installment'), findsOneWidget);

        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();

        expect(find.byType(AdvancePaymentSheet), findsOneWidget);
      });

      testWidgets('asks which one when none was named and there are two', (
        tester,
      ) async {
        final speech = FakeSpeech();
        await openVoice(
          tester,
          speech,
          debts: [phonePlan(), laptopPlan()],
          payments: [occurrence(DateTime(2026, 6, 10))],
        );

        await said(tester, speech, 'bayaran ang hulugan');
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();

        // Both plans are listed; nothing was recorded without picking one.
        expect(find.byKey(const Key('voice-pay-pick')), findsOneWidget);
        expect(find.text('Which one to pay?'), findsOneWidget);
        expect(find.text('iPhone 15'), findsOneWidget);
        expect(find.text('Laptop'), findsOneWidget);
        expect(find.byType(BillPaymentSheet), findsNothing);

        await tester.tap(find.byKey(const Key('voice-pay-laptop')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('voice-pay-pick')), findsNothing);
        expect(find.byType(BillPaymentSheet), findsOneWidget);
      });

      testWidgets('the plan named in the command is the one paid', (
        tester,
      ) async {
        final speech = FakeSpeech();
        await openVoice(
          tester,
          speech,
          debts: [phonePlan(), laptopPlan()],
          payments: [occurrence(DateTime(2026, 6, 10))],
        );

        await said(tester, speech, 'pay the laptop installment');
        expect(find.text('Laptop'), findsOneWidget);

        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();

        // Named, so no list to pick from.
        expect(find.byKey(const Key('voice-pay-pick')), findsNothing);
        expect(find.byType(BillPaymentSheet), findsOneWidget);
      });

      testWidgets('says so when there is no installment to pay', (
        tester,
      ) async {
        final speech = FakeSpeech();
        await openVoice(tester, speech, debts: const []);

        await said(tester, speech, 'pay my installment now');
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('mini-notice')), findsOneWidget);
        expect(find.text('No installment to pay'), findsOneWidget);
        // Nothing to act on: only the arrow leaves.
        expect(find.byKey(const Key('mini-notice-action')), findsNothing);
        expect(find.byKey(const Key('mini-notice-back')), findsOneWidget);
      });
    });

    group('listening, replaying what Android sent', () {
      late AndroidSpeech android;
      late SpeechInput input;
      late List<String> heard;
      late List<SpeechProblem?> ends;

      Future<void> listen({String? localeId}) async {
        heard = [];
        ends = [];
        final problem = await input.start(
          onWords: heard.add,
          onStopped: ends.add,
          localeId: localeId,
        );
        expect(problem, isNull);
      }

      Future<void> begin(WidgetTester tester) async {
        android = AndroidSpeech(tester);
        addTearDown(android.dispose);
        input = SpeechInput(
          engine: speech.SpeechToText.withMethodChannel(),
          isOnline: () async => true,
        );
        await listen();
      }

      /// Stops the plugin's own timers so none is left running.
      Future<void> finish(WidgetTester tester) async {
        await input.stop();
        await tester.pump(const Duration(seconds: 3));
      }

      testWidgets('words, then Android stops without ever saying done', (
        tester,
      ) async {
        // As sent on the emulator while "lunch at Jollibee 150 pesos" was said.
        await begin(tester);
        await android.status('listening');
        await android.words('launch');
        await android.words('launch at jollibee');
        await android.words('launch at jollibee 150 pesos');
        await android.status('notListening');
        await android.status('done');
        await android.words('launch at jollibee 150 pesos');

        await tester.pump(const Duration(milliseconds: 500));
        expect(ends, isEmpty, reason: 'the last words still get a moment');
        await tester.pump(const Duration(milliseconds: 400));
        expect(ends, [null]);
        expect(heard.last, 'launch at jollibee 150 pesos');
        await finish(tester);
      });

      testWidgets('silence ends once; "no match" is not a problem', (
        tester,
      ) async {
        await begin(tester);
        await android.status('listening');
        await android.status('notListening');
        await android.status('doneNoResult');
        await android.words('');
        await android.error('error_no_match');
        await tester.pump(const Duration(seconds: 1));

        expect(ends, [null]);
        await finish(tester);
      });

      testWidgets('words cleared at a pause are kept, the next added on', (
        tester,
      ) async {
        // As a phone sent offline while two phrases were said with a pause.
        await begin(tester);
        await android.status('listening');
        await android.words('I ate at Jollibee');
        await android.words('');
        await android.words('it costs');
        await android.words('it costs 150 pesos');
        await android.words('', last: true);

        expect(heard.last, 'I ate at Jollibee it costs 150 pesos');
        expect(ends, [null]);
        await finish(tester);
      });

      testWidgets('a number glued from parts shown first is pulled apart', (
        tester,
      ) async {
        // "Add salary eighty thousand five hundred", said with a pause.
        await begin(tester);
        await android.status('listening');
        await android.words('add salary 80,000');
        await android.words('add salary 80,000,500', last: true);

        expect(heard.last, 'add salary 80500');
        await finish(tester);
      });

      testWidgets('offline, it uses the usual engine', (tester) async {
        android = AndroidSpeech(tester);
        addTearDown(android.dispose);
        input = SpeechInput(
          engine: speech.SpeechToText.withMethodChannel(),
          isOnline: () async => false,
        );
        await listen();
        // The offline-only engine refused every listen after the first.
        expect(android.listenArguments['onDevice'], isFalse);

        // The language isn't downloaded for offline use.
        await android.error('error_language_unavailable');
        expect(ends, [SpeechProblem.offline]);
        await finish(tester);
      });

      testWidgets('offline, it listens in English (US)', (tester) async {
        android = AndroidSpeech(tester);
        addTearDown(android.dispose);
        input = SpeechInput(
          engine: speech.SpeechToText.withMethodChannel(),
          isOnline: () async => false,
        );
        await listen(localeId: 'en-PH');
        expect(android.listenArguments['localeId'], 'en-US');

        // Filipino has no offline pack, so it listens in English too.
        await listen(localeId: 'fil-PH');
        expect(android.listenArguments['localeId'], 'en-US');
        await finish(tester);
      });

      testWidgets('online, the phone may use the internet', (tester) async {
        android = AndroidSpeech(tester);
        addTearDown(android.dispose);
        input = SpeechInput(
          engine: speech.SpeechToText.withMethodChannel(),
          isOnline: () async => true,
        );
        await listen();
        expect(android.listenArguments['onDevice'], isFalse);

        await android.error('error_language_unavailable');
        expect(ends, [SpeechProblem.unavailable]);
        await finish(tester);
      });

      testWidgets('a reason sent after the end is passed on', (tester) async {
        await begin(tester);
        await android.status('listening');
        await android.status('notListening');
        await android.status('doneNoResult');
        await android.error('error_network');

        expect(ends, [null, SpeechProblem.offline]);
        await finish(tester);
      });

      testWidgets('an earlier listen ending late does not end this one', (
        tester,
      ) async {
        await begin(tester);
        await android.status('listening');
        await input.stop();
        await listen();

        // The first listen's end arrives before the second one begins.
        await android.status('notListening');
        await android.status('doneNoResult');
        expect(ends, isEmpty);

        await android.status('listening');
        await android.words('taxi 200');
        await android.status('notListening');
        await tester.pump(const Duration(seconds: 1));
        expect(ends, [null]);
        expect(heard.last, 'taxi 200');
        await finish(tester);
      });

      testWidgets('words without the "listening" message still end', (
        tester,
      ) async {
        await begin(tester);
        await android.words('coffee 120');
        await android.status('notListening');
        await android.status('done');
        await tester.pump(const Duration(seconds: 1));

        expect(ends, [null]);
        expect(heard, ['coffee 120']);
        await finish(tester);
      });

      testWidgets('a final result ends it straight away', (tester) async {
        await begin(tester);
        await android.status('listening');
        await android.words('jeep fare 13', last: true);

        expect(ends, [null]);
        expect(heard, ['jeep fare 13']);
        await finish(tester);
      });

      testWidgets('an error before listening begins ends it', (tester) async {
        await begin(tester);
        await android.error('error_busy');

        expect(ends, [SpeechProblem.failed]);
        await finish(tester);
      });

      testWidgets('a phone without speech recognition is told so', (
        tester,
      ) async {
        android = AndroidSpeech(
          tester,
          initializeError: 'recognizerNotAvailable',
        );
        addTearDown(android.dispose);
        input = SpeechInput(
          engine: speech.SpeechToText.withMethodChannel(),
          isOnline: () async => true,
        );

        final problem = await input.start(onWords: (_) {}, onStopped: (_) {});
        expect(problem, SpeechProblem.unavailable);
      });

      testWidgets('a speech service that is off or broken is told so', (
        tester,
      ) async {
        // As sent on the emulator with Speech Services by Google turned off:
        // Android could not reach the service and called it error 10.
        await begin(tester);
        await android.status('listening');
        await android.status('notListening');
        await android.status('doneNoResult');
        await android.error('error_too_many_requests');
        await tester.pump(const Duration(seconds: 1));

        // "Done" arrives before the reason, which is then passed on.
        expect(ends, [null, SpeechProblem.unavailable]);
        await finish(tester);
      });

      testWidgets('any other refusal to start is a failure', (tester) async {
        android = AndroidSpeech(tester, initializeError: 'multipleRequests');
        addTearDown(android.dispose);
        input = SpeechInput(
          engine: speech.SpeechToText.withMethodChannel(),
          isOnline: () async => true,
        );

        final problem = await input.start(onWords: (_) {}, onStopped: (_) {});
        expect(problem, SpeechProblem.failed);
      });

      testWidgets('it never listens past the limit', (tester) async {
        await begin(tester);
        await android.status('listening');
        await tester.pump(SpeechInput.limit);

        expect(ends, [null]);
        await finish(tester);
      });
    });

    test('speech errors become what the user is told', () {
      expect(problemFor('error_no_match'), isNull);
      expect(problemFor('error_speech_timeout'), isNull);
      expect(problemFor('error_permission'), SpeechProblem.noPermission);
      expect(problemFor('error_network'), SpeechProblem.offline);
      expect(problemFor('error_server_disconnected'), SpeechProblem.offline);
      expect(
        problemFor('error_language_unavailable'),
        SpeechProblem.unavailable,
      );
      expect(problemFor('error_too_many_requests'), SpeechProblem.unavailable);
      expect(problemFor('error_busy'), SpeechProblem.failed);
    });
  });

  group('Add Expense suggests a category while typing', () {
    Future<void> type(WidgetTester tester, String text) async {
      await tester.enterText(
        find.ancestor(
          of: find.text('What did you spend money on?'),
          matching: find.byType(TextField),
        ),
        text,
      );
      await tester.pump();
    }

    testWidgets('from the description, until the user picks one', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        AddExpenseScreen(wallets: Stream.value(const [])),
      );

      await type(tester, 'Grab papunta sa school');
      expect(find.text('Transportation'), findsOneWidget);
      expect(
        find.text("Suggested for you. Change it if it's wrong."),
        findsOneWidget,
      );

      // A better match replaces a suggestion.
      await type(tester, 'Netflix');
      expect(find.text('Entertainment'), findsOneWidget);
      expect(find.text('Transportation'), findsNothing);

      // Once the user picks, typing never changes it.
      await tester.tap(find.text('Entertainment'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Food').last);
      await tester.pumpAndSettle();
      await type(tester, 'Meralco bill');
      expect(find.text('Food'), findsOneWidget);
      expect(find.text('Bills'), findsNothing);
      expect(
        find.text("Suggested for you. Change it if it's wrong."),
        findsNothing,
      );
    });

    testWidgets('an existing expense is shown read-only', (tester) async {
      await pumpScreen(
        tester,
        AddExpenseScreen(
          wallets: Stream.value(const []),
          documentId: 'e1',
          initialAmount: 99,
          initialCategory: 'Shopping',
          initialDescription: 'Shirt',
        ),
      );
      expect(find.text('Expense details'), findsOneWidget);
      expect(find.text('Recorded expenses are read-only.'), findsOneWidget);
      expect(find.text('Expense is read-only'), findsOneWidget);
      expect(fieldText(tester, 'What did you spend money on?'), 'Shirt');
      expect(fieldText(tester, '0.00'), '99');
      expect(find.text('Shopping'), findsOneWidget);
      expect(find.text('Food'), findsNothing);
    });
  });
}
