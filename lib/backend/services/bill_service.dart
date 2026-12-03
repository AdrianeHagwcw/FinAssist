import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../models/app_transaction.dart';
import '../models/bill.dart';
import 'firestore_write.dart';
import 'wallet_service.dart';

/// Reads and writes the user's bills.
///
/// Bills are stored twice over, on purpose:
///
/// * `bills` holds the schedule — "Rent, ₱3,000, the 5th of every month".
/// * `billInstances` holds one record per time it actually falls due.
///
/// The plan asks that each occurrence be editable on its own (a bigger
/// electricity bill this month shouldn't rewrite the schedule), and one
/// recurring record can't do that. Occurrences are created only when the user
/// opens the month they fall in, and their ids are built from the bill and
/// the date, so opening a month twice can't produce duplicates.
class BillService {
  static FirebaseFirestore get _firestore => FirebaseFirestore.instance;

  static DocumentReference<Map<String, dynamic>> get _profile {
    final user = FirebaseAuth.instance.currentUser;

    if (user == null) {
      throw StateError('No authenticated user.');
    }

    return _firestore.collection('users').doc(user.uid);
  }

  static CollectionReference<Map<String, dynamic>> get _bills =>
      _profile.collection('bills');

  static CollectionReference<Map<String, dynamic>> get _instances =>
      _profile.collection('billInstances');

  // ---------------------------------------------------------------- reading

  /// The user's bill schedules, updating live.
  static Stream<List<Bill>> watchBills({bool includeArchived = false}) {
    return _bills.snapshots().map((snapshot) {
      final bills = snapshot.docs
          .map((doc) => Bill.fromMap(doc.id, doc.data()))
          .where((bill) => includeArchived || !bill.archived)
          .toList();
      bills.sort((a, b) => a.firstDueDate.day.compareTo(b.firstDueDate.day));
      return bills;
    });
  }

  /// Reads the bill schedules once. Returns cached data while offline.
  static Future<List<Bill>> loadBills() async {
    final snapshot = await _bills.get();

    return snapshot.docs
        .map((doc) => Bill.fromMap(doc.id, doc.data()))
        .where((bill) => !bill.archived)
        .toList();
  }

  /// Every occurrence falling due in the given month, updating live.
  static Stream<List<BillInstance>> watchInstances(int year, int month) {
    return _instances
        .where(
          'dueDate',
          isGreaterThanOrEqualTo: Timestamp.fromDate(DateTime(year, month)),
          isLessThan: Timestamp.fromDate(DateTime(year, month + 1)),
        )
        .snapshots()
        .map((snapshot) {
          final instances = snapshot.docs
              .map((doc) => BillInstance.fromMap(doc.id, doc.data()))
              .toList();
          instances.sort((a, b) => a.dueDate.compareTo(b.dueDate));
          return instances;
        });
  }

  /// One occurrence, updating live. Null once it has been deleted.
  static Stream<BillInstance?> watchInstance(String instanceId) {
    return _instances
        .doc(instanceId)
        .snapshots()
        .map(
          (doc) => doc.exists ? BillInstance.fromMap(doc.id, doc.data()) : null,
        );
  }

  /// Reads one occurrence once, or null when it no longer exists.
  static Future<BillInstance?> loadInstance(String instanceId) async {
    final doc = await _instances.doc(instanceId).get();
    return doc.exists ? BillInstance.fromMap(doc.id, doc.data()) : null;
  }

  /// Every cycle of one bill, newest first, so the user can see what they
  /// paid last month and the month before.
  /// A loan's fixed interest charges come with it, kept under their own id.
  static Stream<List<BillInstance>> watchInstancesForBill(String billId) {
    return _instances
        .where('billId', whereIn: [billId, fixedInterestBillId(billId)])
        .snapshots()
        .map((snapshot) {
          final instances = snapshot.docs
              .map((doc) => BillInstance.fromMap(doc.id, doc.data()))
              .toList();
          instances.sort((a, b) => b.dueDate.compareTo(a.dueDate));
          return instances;
        });
  }

  /// Reads one bill schedule once, or null when it is gone.
  static Future<Bill?> loadBill(String billId) async {
    final doc = await _bills.doc(billId).get();
    return doc.exists ? Bill.fromMap(doc.id, doc.data()) : null;
  }

  /// Reads one month's occurrences once. Returns cached data while offline.
  static Future<List<BillInstance>> loadInstances(int year, int month) async {
    final snapshot = await _instances
        .where(
          'dueDate',
          isGreaterThanOrEqualTo: Timestamp.fromDate(DateTime(year, month)),
          isLessThan: Timestamp.fromDate(DateTime(year, month + 1)),
        )
        .get();

    return snapshot.docs
        .map((doc) => BillInstance.fromMap(doc.id, doc.data()))
        .toList();
  }

  /// Every occurrence still unpaid or partly paid, however long ago it fell
  /// due. One query on status alone, so no composite index is needed; the
  /// settled ones are left out by Firestore.
  ///
  /// Occurrences are only made for months that have been opened, so older
  /// ones are here once the calendar has reached them.
  static Future<List<BillInstance>> loadUnsettledInstances() async {
    final snapshot = await _instances
        .where(
          'status',
          whereIn: [BillStatus.unpaid.name, BillStatus.partial.name],
        )
        .get();

    return snapshot.docs
        .map((doc) => BillInstance.fromMap(doc.id, doc.data()))
        .toList();
  }

  // ------------------------------------------------------------- schedules

  /// Adds a bill schedule and returns its id.
  static String addBill({
    required String name,
    required double amount,
    required String category,
    required DateTime firstDueDate,
    required BillRecurrence recurrence,
    String? walletId,
    DateTime? endDate,
    String? debtId,
  }) {
    final reference = _bills.doc();
    final batch = _firestore.batch();

    addBillToBatch(
      batch,
      reference: reference,
      name: name,
      amount: amount,
      category: category,
      firstDueDate: firstDueDate,
      recurrence: recurrence,
      walletId: walletId,
      endDate: endDate,
      debtId: debtId,
    );

    commitFirestoreWrite(batch.commit(), 'add bill');
    return reference.id;
  }

  /// A new schedule's id, for callers saving it in their own batch.
  static DocumentReference<Map<String, dynamic>> newBillReference() =>
      _bills.doc();

  static void addBillToBatch(
    WriteBatch batch, {
    required DocumentReference<Map<String, dynamic>> reference,
    required String name,
    required double amount,
    required String category,
    required DateTime firstDueDate,
    required BillRecurrence recurrence,
    String? walletId,
    DateTime? endDate,
    String? debtId,
    double? lastAmount,
    DateTime? startDate,
    double interestShare = 0,
    bool isLoan = false,
  }) {
    batch.set(
      reference,
      _billData(
          name: name,
          amount: amount,
          category: category,
          firstDueDate: firstDueDate,
          recurrence: recurrence,
          walletId: walletId,
          endDate: endDate,
          debtId: debtId,
          // Only a loan is marked, so an installment's schedule stays as it
          // was saved before this existed.
          isLoan: isLoan ? true : null,
        )
        ..['createdAt'] = FieldValue.serverTimestamp()
        // An installment whose last payment differs, set once with its terms.
        ..addAll({'lastAmount': ?lastAmount})
        // And one with payments made before it was tracked.
        ..addAll({
          if (startDate != null)
            'startDate': Timestamp.fromDate(
              DateTime(startDate.year, startDate.month, startDate.day),
            ),
        })
        // And one that costs more than was borrowed.
        ..addAll({if (interestShare > 0) 'interestShare': interestShare}),
    );
  }

  /// Changes a bill's schedule. Occurrences already created keep the amount
  /// and date they were given; the new schedule applies to months the user
  /// has not opened yet.
  static void updateBill({
    required String billId,
    required String name,
    required double amount,
    required String category,
    required DateTime firstDueDate,
    required BillRecurrence recurrence,
    String? walletId,
  }) {
    commitFirestoreWrite(
      _bills
          .doc(billId)
          .set(
            _billData(
              name: name,
              amount: amount,
              category: category,
              firstDueDate: firstDueDate,
              recurrence: recurrence,
              walletId: walletId,
            ),
            SetOptions(merge: true),
          ),
      'update bill',
    );
  }

  /// Rewrites an installment's schedule to match the terms it was edited to,
  /// in the caller's batch: the name, what each payment asks for, and where
  /// the plan's dates run to. Only these are written, so everything else on
  /// the schedule stays as it is, and the payments already made keep their
  /// own dates.
  static void addInstallmentUpdateToBatch(
    WriteBatch batch, {
    required String billId,
    required String name,
    required double amount,
    required DateTime firstDueDate,
    required BillRecurrence recurrence,
    required DateTime endDate,
    double? lastAmount,
    double interestShare = 0,
    bool isLoan = false,
  }) {
    final trimmedName = name.trim();

    batch.set(_bills.doc(billId), <String, dynamic>{
      'name': trimmedName.isEmpty ? 'Bill' : trimmedName,
      'amount': amount.abs(),
      'firstDueDate': Timestamp.fromDate(
        DateTime(firstDueDate.year, firstDueDate.month, firstDueDate.day),
      ),
      'recurrence': recurrence.name,
      'endDate': Timestamp.fromDate(
        DateTime(endDate.year, endDate.month, endDate.day),
      ),
      // Set when the last payment differs, and taken away when it no
      // longer does, so an earlier plan's last payment can't be left over.
      'lastAmount': lastAmount ?? FieldValue.delete(),
      'interestShare': interestShare,
      'isLoan': isLoan ? true : FieldValue.delete(),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// One worked-out payment of a bill, for callers rewriting or taking away
  /// the payments in their own batch.
  static DocumentReference<Map<String, dynamic>> instanceReference(
    String instanceId,
  ) => _instances.doc(instanceId);

  static Map<String, dynamic> _billData({
    required String name,
    required double amount,
    required String category,
    required DateTime firstDueDate,
    required BillRecurrence recurrence,
    String? walletId,
    DateTime? endDate,
    String? debtId,
    bool? isLoan,
  }) {
    final trimmedName = name.trim();

    return <String, dynamic>{
      'name': trimmedName.isEmpty ? 'Bill' : trimmedName,
      'amount': amount.abs(),
      'category': category,
      'firstDueDate': Timestamp.fromDate(
        DateTime(firstDueDate.year, firstDueDate.month, firstDueDate.day),
      ),
      'recurrence': recurrence.name,
      'walletId': walletId,
      'archived': false,
      // Only written when given, so editing an installment's bill from the
      // Bill Planner can't wipe its last payment date.
      if (endDate != null)
        'endDate': Timestamp.fromDate(
          DateTime(endDate.year, endDate.month, endDate.day),
        ),
      'debtId': ?debtId,
      if (isLoan != null) 'isLoan': isLoan ? true : FieldValue.delete(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  /// Gives an installment saved before interest was kept apart its [share]:
  /// on the schedule, on every date already made, and inside the payments
  /// already recorded, so its Reports read like a new one's. Does nothing
  /// once the schedule has a share, so it runs once per installment.
  static Future<void> fillInterestShare(String billId, double share) async {
    if (share <= 0) return;
    final billDoc = await _bills.doc(billId).get();
    if (!billDoc.exists) return;
    if (Bill.fromMap(billDoc.id, billDoc.data()).interestShare > 0) return;

    final instances = await _instances.where('billId', isEqualTo: billId).get();

    // A long plan has hundreds of dates; a batch takes 500 writes at most.
    var batch = _firestore.batch();
    var writes = 0;
    void write(void Function(WriteBatch batch) change) {
      change(batch);
      if (++writes == 400) {
        commitFirestoreWrite(batch.commit(), 'split installment interest');
        batch = _firestore.batch();
        writes = 0;
      }
    }

    for (final doc in instances.docs) {
      final instance = BillInstance.fromMap(doc.id, doc.data());
      write(
        (batch) => batch.set(doc.reference, {
          'interestShare': share,
        }, SetOptions(merge: true)),
      );
      for (final paymentId in instance.paymentIds) {
        final payment = await WalletService.loadTransaction(paymentId);
        if (payment == null || payment.interest > 0) continue;
        write(
          (batch) => WalletService.setInterestInBatch(
            batch,
            paymentId,
            interestPartOf(payment.amount, share),
          ),
        );
      }
    }
    // The schedule last: until it is marked, a stopped run starts again.
    batch.set(_bills.doc(billId), {
      'interestShare': share,
    }, SetOptions(merge: true));
    commitFirestoreWrite(batch.commit(), 'split installment interest');
  }

  /// Marks every occurrence of a loan's schedule as a loan and returns the
  /// ids of the payments already recorded against them, so their rows can
  /// read "Debt Payment" too. Null when there is nothing to mark —
  /// the schedule is gone or already marked, so it runs once per loan.
  static Future<List<String>?> markLoanPlan(String billId) async {
    final billDoc = await _bills.doc(billId).get();
    if (!billDoc.exists) return null;
    final bill = Bill.fromMap(billDoc.id, billDoc.data());
    if (bill.isLoan) return null;

    final instances = await _instances.where('billId', isEqualTo: billId).get();

    // A long plan has hundreds of dates; a batch takes 500 writes at most.
    var batch = _firestore.batch();
    var writes = 0;
    void write(void Function(WriteBatch batch) change) {
      change(batch);
      if (++writes == 400) {
        commitFirestoreWrite(batch.commit(), 'mark loan dates');
        batch = _firestore.batch();
        writes = 0;
      }
    }

    final paymentIds = <String>[];
    for (final doc in instances.docs) {
      final instance = BillInstance.fromMap(doc.id, doc.data());
      paymentIds.addAll(instance.paymentIds);
      if (instance.isLoan) continue;
      write(
        (batch) =>
            batch.set(doc.reference, {'isLoan': true}, SetOptions(merge: true)),
      );
    }

    if (writes > 0) {
      commitFirestoreWrite(batch.commit(), 'mark loan dates');
    }
    return paymentIds;
  }

  /// Marks the loan schedule itself, after its occurrences and their payments
  /// are done. Marking it last means a run stopped partway tries again next
  /// time instead of leaving the rest unmarked.
  static Future<void> markLoanSchedule(String billId) async {
    commitFirestoreWrite(
      _bills.doc(billId).set({'isLoan': true}, SetOptions(merge: true)),
      'mark loan schedule',
    );
  }

  /// Writes [repair] for the schedule [billId] in one batch: its new last
  /// and first dates, the dates it no longer has, and corrected amounts.
  static void applyTwiceAMonthRepair(String billId, TwiceAMonthRepair repair) {
    final batch = _firestore.batch();
    final end = repair.endDate;
    final start = repair.startDate;
    if (end != null || start != null) {
      batch.set(_bills.doc(billId), {
        if (end != null) 'endDate': Timestamp.fromDate(end),
        if (start != null) 'startDate': Timestamp.fromDate(start),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    }
    for (final id in repair.removeIds) {
      batch.delete(_instances.doc(id));
    }
    repair.amounts.forEach((id, amount) {
      batch.set(_instances.doc(id), {
        'amount': amount,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    });
    commitFirestoreWrite(batch.commit(), 'line up twice-a-month dates');
  }

  /// The date that records paying [billId]'s schedule off early.
  static String payoffInstanceId(String billId) => payoffInstanceIdFor(billId);

  /// Every date made so far for [billId].
  static Future<List<BillInstance>> loadInstancesForBill(String billId) async {
    final snapshot = await _instances
        .where('billId', whereIn: [billId, fixedInterestBillId(billId)])
        .get();
    return [
      for (final doc in snapshot.docs) BillInstance.fromMap(doc.id, doc.data()),
    ];
  }

  /// Ends [billId]'s schedule with one payment that pays it off early.
  ///
  /// The payment is a date of its own, paid on [date] from the wallets in
  /// [parts], [interest] of it kept apart for Reports as with any payment.
  /// Dates still unpaid are taken off; one part-paid is closed into the
  /// payoff, as a carried-over date is. The schedule makes no more dates.
  /// [addUndoPayoffToBatch] puts it all back.
  static void addPayoffToBatch(
    WriteBatch batch, {
    required String billId,
    required String name,
    required List<BillPaymentPart> parts,
    required double interest,
    required DateTime date,
    required List<BillInstance> instances,
    required Map<String, double> collectDeltasInto,
  }) {
    final payoffId = payoffInstanceId(billId);
    final paying = [
      for (final part in parts)
        if (part.amount > 0) part,
    ];
    final amount = paying.fold<double>(0, (total, part) => total + part.amount);
    final category = instances.firstOrNull?.category ?? 'Bills';
    final day = DateTime(date.year, date.month, date.day);

    // The interest shared out by what each wallet paid, the last taking
    // what rounding leaves, so the parts add up to it exactly.
    final ids = <String>[];
    var interestLeft = interest;
    for (final (index, part) in paying.indexed) {
      final share = index == paying.length - 1
          ? interestLeft
          : (interest * part.amount / amount * 100).round() / 100;
      interestLeft -= share;
      ids.add(
        WalletService.addTransactionToBatch(
          batch,
          type: TransactionType.expense,
          amount: part.amount,
          label: category,
          walletId: part.walletId,
          note: '$name (paid off early)',
          date: date,
          collectDeltasInto: collectDeltasInto,
          billInstanceId: payoffId,
          interest: share > 0 ? share : 0,
        ),
      );
    }

    batch.set(_instances.doc(payoffId), {
      'billId': billId,
      'name': '$name (paid off early)',
      'amount': amount,
      'category': category,
      'dueDate': Timestamp.fromDate(day),
      'status': BillStatus.paid.name,
      'amountPaid': amount,
      'carriedOver': 0,
      'paymentIds': ids,
      'walletId': paying.firstOrNull?.walletId,
      'paidAt': FieldValue.serverTimestamp(),
      'createdAt': FieldValue.serverTimestamp(),
    });

    for (final instance in instances) {
      if (instance.id == payoffId || instance.isSettled) continue;
      if (instance.amountPaid > 0.005) {
        batch.update(_instances.doc(instance.id), {'carriedInto': payoffId});
      } else {
        batch.delete(_instances.doc(instance.id));
      }
    }

    // No more dates: the schedule is set aside, as an ended bill is.
    batch.set(_bills.doc(billId), {
      'archived': true,
      'paidOffAt': Timestamp.fromDate(day),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// Undoes [addPayoffToBatch]: the payoff's money goes back to its wallets,
  /// the closed date opens again, and the schedule resumes. The unpaid
  /// dates taken off come back as their months are opened.
  static Future<void> addUndoPayoffToBatch(
    WriteBatch batch,
    String billId,
  ) async {
    final payoffId = payoffInstanceId(billId);
    for (final instance in await loadInstancesForBill(billId)) {
      if (instance.id == payoffId) {
        for (final paymentId in instance.paymentIds) {
          final payment = await WalletService.loadTransaction(paymentId);
          if (payment != null) {
            WalletService.removeTransactionFromBatch(batch, payment);
          }
        }
        batch.delete(_instances.doc(payoffId));
      } else if (instance.carriedInto == payoffId) {
        batch.update(_instances.doc(instance.id), {
          'carriedInto': FieldValue.delete(),
        });
      }
    }
    batch.set(_bills.doc(billId), {
      'archived': false,
      'paidOffAt': FieldValue.delete(),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// Stops a bill from producing any more occurrences, and clears the ones
  /// still outstanding.
  ///
  /// Occurrences already paid stay put, because they explain an expense that
  /// really came out of a wallet. Deleting them would leave that money
  /// unaccounted for.
  static Future<void> deleteBill(String billId) async {
    final outstanding = await _instances
        .where('billId', whereIn: [billId, fixedInterestBillId(billId)])
        .get();

    final batch = _firestore.batch()..delete(_bills.doc(billId));

    for (final doc in outstanding.docs) {
      final instance = BillInstance.fromMap(doc.id, doc.data());
      if (instance.amountPaid > 0) continue;

      batch.delete(doc.reference);
    }

    commitFirestoreWrite(batch.commit(), 'delete bill');
  }

  // ------------------------------------------------------------ occurrences

  /// Creates whatever occurrences the given month is missing.
  ///
  /// Safe to call every time the month is opened: ids come from the bill and
  /// the due date, and anything already there is left exactly as it is, so a
  /// payment can never be overwritten by a later visit. The only thing filled
  /// in on an occurrence already there is the plan it belongs to, which
  /// earlier months were made without.
  static Future<int> ensureInstances({
    required List<Bill> bills,
    required int year,
    required int month,
    DateTime? now,
  }) async {
    if (bills.isEmpty) return 0;

    final monthInstances = await loadInstances(year, month);

    // The previous month decides what is rolled into this one.
    final previousMonth = DateTime(year, month - 1);
    final previous = await loadInstances(
      previousMonth.year,
      previousMonth.month,
    );

    final batch = _firestore.batch();
    var created = 0;
    var closed = 0;

    for (final occurrence in newOccurrences(
      bills: bills,
      year: year,
      month: month,
      existingIds: monthInstances.map((instance) => instance.id).toSet(),
      previousMonth: previous,
      now: now,
    )) {
      final bill = occurrence.bill;
      batch.set(_instances.doc(occurrence.id), {
        'billId': bill.id,
        'name': bill.name,
        'amount': occurrence.amount,
        'category': bill.category,
        'dueDate': Timestamp.fromDate(occurrence.dueDate),
        'status': BillStatus.unpaid.name,
        'amountPaid': 0,
        'carriedOver': occurrence.carried,
        'paymentIds': <String>[],
        'walletId': bill.walletId,
        if (bill.debtId != null) 'debtId': bill.debtId,
        if (bill.isLoan) 'isLoan': true,
        if (bill.interestShare > 0) 'interestShare': bill.interestShare,
        'createdAt': FieldValue.serverTimestamp(),
      });
      created++;

      // The unpaid part is owed in the new occurrence now, so the old one is
      // closed rather than owed twice.
      final from = occurrence.from;
      if (from != null) {
        batch.update(_instances.doc(from.id), {'carriedInto': occurrence.id});
      }
    }

    // Carried over before this was fixed, and never closed.
    for (final carry in unclosedCarries(monthInstances, previous)) {
      batch.update(_instances.doc(carry.from), {'carriedInto': carry.into});
      closed++;
    }

    // Occurrences made before their schedule said which plan it is a payment
    // of. Written in now, so paying one reads the same way everywhere as a
    // payment recorded after the plan was remembered.
    final planOf = {
      for (final bill in bills)
        if (bill.debtId != null) bill.id: bill.debtId,
    };
    var filled = 0;
    for (final instance in monthInstances) {
      final debtId = planOf[instance.billId];
      if (debtId == null || instance.debtId != null) continue;
      batch.update(_instances.doc(instance.id), {'debtId': debtId});
      filled++;
    }

    if (created + closed + filled > 0) {
      commitFirestoreWrite(batch.commit(), 'add bill dates');
    }

    return created;
  }

  /// Changes one occurrence without touching the schedule it came from.
  static void updateInstance({
    required String instanceId,
    String? name,
    double? amount,
    DateTime? dueDate,
  }) {
    final fields = <String, dynamic>{'updatedAt': FieldValue.serverTimestamp()};
    final trimmedName = name?.trim();

    if (trimmedName != null && trimmedName.isNotEmpty) {
      fields['name'] = trimmedName;
    }

    if (amount != null) fields['amount'] = amount.abs();

    if (dueDate != null) {
      fields['dueDate'] = Timestamp.fromDate(
        DateTime(dueDate.year, dueDate.month, dueDate.day),
      );
    }

    commitFirestoreWrite(
      _instances.doc(instanceId).set(fields, SetOptions(merge: true)),
      'update bill date',
    );
  }

  // --------------------------------------------------------------- payments

  /// Records a payment against a bill, from one wallet or several.
  ///
  /// Every part, every fee, the bill's status and each wallet's balance go
  /// in one batch: a bill is never left half recorded, and each wallet
  /// changes once. Parts adding up to less than is owed are a part payment.
  /// [date] is when it was paid, today by default.
  static void payInstance({
    required BillInstance instance,
    required List<BillPaymentPart> parts,
    DateTime? date,
  }) {
    final batch = _firestore.batch();
    final deltas = <String, double>{};
    addPaymentPartsToBatch(
      batch,
      instance: instance,
      parts: parts,
      date: date,
      collectDeltasInto: deltas,
    );
    WalletService.applyDeltasToBatch(batch, deltas);

    commitFirestoreWrite(batch.commit(), 'pay bill');
  }

  /// Adds a payment from one or more wallets to [batch]: each wallet's part
  /// as an expense from that wallet, and its fee as a Service Charge expense
  /// of its own, remembered for that wallet next time. Returns the payments'
  /// ids.
  static List<String> addPaymentPartsToBatch(
    WriteBatch batch, {
    required BillInstance instance,
    required List<BillPaymentPart> parts,
    required Map<String, double> collectDeltasInto,
    DateTime? date,
  }) {
    var paid = instance.amountPaid;
    final ids = <String>[];

    for (final part in parts) {
      if (part.amount <= 0) continue;
      ids.add(
        addPaymentToBatch(
          batch,
          instance: instance,
          walletId: part.walletId,
          amount: part.amount,
          date: date,
          collectDeltasInto: collectDeltasInto,
          paidBefore: paid,
        ),
      );
      paid += part.amount;

      if (part.serviceCharge > 0) {
        WalletService.addServiceChargeToBatch(
          batch,
          walletId: part.walletId,
          amount: part.serviceCharge,
          note: 'For paying ${instance.name}',
          date: date,
          collectDeltasInto: collectDeltasInto,
        );
        WalletService.rememberServiceChargeInBatch(
          batch,
          part.walletId,
          part.serviceCharge,
        );
      }
    }
    return ids;
  }

  /// Adds a payment against [instance] to [batch]: the expense, the wallet's
  /// balance change, and the bill's new status. Returns the expense's id.
  ///
  /// Pass [collectDeltasInto] when the same batch moves that wallet more than
  /// once; see [WalletService.addTransactionToBatch]. Pass [paidBefore] when
  /// an earlier part of the same payment is already in the batch.
  static String addPaymentToBatch(
    WriteBatch batch, {
    required BillInstance instance,
    required String walletId,
    required double amount,
    DateTime? date,
    Map<String, double>? collectDeltasInto,
    double? paidBefore,
  }) {
    if (!amount.isFinite || amount <= 0) {
      throw ArgumentError.value(amount, 'amount', 'Must be greater than zero.');
    }

    final transactionId = WalletService.addTransactionToBatch(
      batch,
      type: TransactionType.expense,
      amount: amount,
      label: instance.category,
      walletId: walletId,
      note: instance.name,
      date: date,
      collectDeltasInto: collectDeltasInto,
      billInstanceId: instance.id,
      // What the row calls it: a payment of the plan behind the bill, not
      // the bill category it is counted under in Reports.
      installmentPayment: instance.debtId != null,
      // Borrowed money reads as a debt payment; something bought on
      // installment keeps its own wording.
      loanPayment: instance.debtId != null && instance.isLoan,
      // An installment's interest is kept apart inside the same payment, so
      // Reports can show what borrowing cost.
      interest: instance.interestIn(amount),
    );

    final paid = (paidBefore ?? instance.amountPaid) + amount;

    batch.set(_instances.doc(instance.id), {
      'status': BillInstance.statusForPayment(paid, instance.amount).name,
      'amountPaid': paid,
      'walletId': walletId,
      'paidAt': FieldValue.serverTimestamp(),
      'paymentIds': FieldValue.arrayUnion([transactionId]),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    return transactionId;
  }

  /// The payments made against a bill, oldest first.
  ///
  /// Each payment is its own transaction against its own wallet, so a bill
  /// part-paid in cash today and by GCash tomorrow reads exactly that way.
  static Future<List<AppTransaction>> loadPayments(
    BillInstance instance,
  ) async {
    final payments = <AppTransaction>[];

    for (final paymentId in instance.paymentIds) {
      final transaction = await WalletService.loadTransaction(paymentId);

      if (transaction != null) payments.add(transaction);
    }

    payments.sort((a, b) => a.date.compareTo(b.date));
    return payments;
  }

  /// Undoes a single payment, leaving the others alone. The money goes back
  /// to the wallet that particular payment came out of.
  static void undoPayment(BillInstance instance, AppTransaction payment) {
    final batch = _firestore.batch();
    WalletService.removeTransactionFromBatch(batch, payment);

    final paid = instance.amountPaid - payment.amount;
    final remainingPaid = paid > 0 ? paid : 0.0;

    batch.set(_instances.doc(instance.id), {
      'status': BillInstance.statusForPayment(
        remainingPaid,
        instance.amount,
      ).name,
      'amountPaid': remainingPaid,
      'paymentIds': FieldValue.arrayRemove([payment.id]),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    commitFirestoreWrite(batch.commit(), 'undo one bill payment');
  }

  /// Undoes every payment on a bill and puts the money back in the wallets it
  /// came from, in one batch.
  static Future<void> undoPayments(BillInstance instance) async {
    final batch = _firestore.batch();

    for (final paymentId in instance.paymentIds) {
      final transaction = await WalletService.loadTransaction(paymentId);

      if (transaction == null) continue;

      WalletService.removeTransactionFromBatch(batch, transaction);
    }

    batch.set(_instances.doc(instance.id), {
      'status': BillStatus.unpaid.name,
      'amountPaid': 0,
      'paidAt': null,
      'paymentIds': <String>[],
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    commitFirestoreWrite(batch.commit(), 'undo bill payment');
  }

  /// Marks a bill as deliberately not paid. It stays on the calendar, and
  /// unlike an unpaid bill it rolls nothing into the next cycle.
  static void skipInstance(String instanceId) {
    final batch = _firestore.batch();
    addSkipToBatch(batch, instanceId);
    commitFirestoreWrite(batch.commit(), 'skip bill');
  }

  /// The batch counterpart of [skipInstance].
  static void addSkipToBatch(WriteBatch batch, String instanceId) {
    batch.set(_instances.doc(instanceId), {
      'status': BillStatus.skipped.name,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// Puts a skipped bill back to unpaid.
  static void unskipInstance(String instanceId) {
    commitFirestoreWrite(
      _instances.doc(instanceId).set({
        'status': BillStatus.unpaid.name,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true)),
      'unskip bill',
    );
  }
}

/// One wallet's share of a bill payment, and what that wallet was charged
/// for paying it: a bank, an e-wallet and a payment center each charge their
/// own.
class BillPaymentPart {
  const BillPaymentPart({
    required this.walletId,
    required this.amount,
    this.serviceCharge = 0,
  });

  final String walletId;
  final double amount;
  final double serviceCharge;
}
