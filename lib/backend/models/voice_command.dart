import 'expense_guess.dart';
import 'wallet.dart';
import '../utils/income_sources.dart';

/// The sections Voice Entry can open.
enum VoiceDestination {
  home,
  transactions,
  bills,
  wallet,
  savings,
  installments,
  debts,
  goals,
  reports,
  settings,
  scanReceipt,
  assistant,
  expenseCategories,
  payCycleHistory,
  reminders,
  help,
}

/// What a voice command does. Everything but [navigation] opens the app's
/// own screen: a form filled in with what was said, or — for paying a plan
/// — that plan's own paying screen. The user checks it before anything is
/// saved.
enum VoiceCommandType {
  expense,
  income,
  transfer,
  bill,
  goal,
  installment,
  debt,
  wallet,
  navigation,

  /// Takes this month's due of an installment or loan: Pay Now's own
  /// screens, with the plan found from what was said or the only one there
  /// is.
  payNow,

  /// Takes the next payment of an installment ahead of its date: paying in
  /// advance's own screens.
  payInAdvance,
}

class VoiceCommand {
  const VoiceCommand({
    required this.type,
    required this.expense,
    this.incomeSource,
    this.destination,
    this.name,
    this.from,
    this.to,
    this.toSavings = false,
    this.count,
    this.perPayment = false,
  });

  final VoiceCommandType type;
  final ExpenseGuess expense;
  final String? incomeSource;
  final VoiceDestination? destination;

  /// What to call the new bill, goal, installment, debt or wallet — or the
  /// plan being paid, as in "pay the iPhone installment" — as said.
  final String? name;

  /// The wallets a transfer is from and to, as said.
  final String? from;
  final String? to;

  /// A transfer into savings, as in "ipon 500".
  final bool toSavings;

  /// How many payments an installment or debt has, as in "12 months".
  final int? count;

  /// The amount is each payment rather than the whole price, as in "1,500 a
  /// month".
  final bool perPayment;

  double? get amount => expense.amount;
}

/// Reads what was said, in English, Tagalog or both mixed, as one command.
///
/// Rule-based, so every result can be explained, and nothing is saved from
/// it: the matching form opens with these details for the user to check.
VoiceCommand interpretVoiceCommand(
  String words, {
  required Iterable<String> categories,
}) {
  final spoken = spokenNumbersToDigits(words);
  final count = _paymentCount.firstMatch(spoken);
  // "12 months" is how many payments, never the amount.
  final forAmount = count == null
      ? spoken
      : spoken.replaceRange(count.start, count.end, ' ');
  final expense = guessFromSpeech(forAmount, categories: categories);
  final text = _normalize(spoken);
  final amount = expense.amount;

  VoiceCommand command(
    VoiceCommandType type, {
    VoiceDestination? destination,
    String? name,
    String? incomeSource,
  }) => VoiceCommand(
    type: type,
    expense: expense,
    destination: destination,
    name: name,
    incomeSource: incomeSource,
    count: count == null ? null : int.tryParse(count[1]!),
    perPayment: _perPayment.hasMatch(text),
  );
  VoiceCommand open(VoiceDestination destination) =>
      command(VoiceCommandType.navigation, destination: destination);

  if (text.isEmpty) return command(VoiceCommandType.expense);

  if ((_has(text, _scan) && _has(text, _receipt)) ||
      _has(text, r'receipt scanner|resibo scanner')) {
    return open(VoiceDestination.scanReceipt);
  }
  if (_has(
    text,
    r'(pay cycle|pay period|paycheck|income|inflow|inflows|kita) history|'
    r'cash inflows',
  )) {
    return open(VoiceDestination.payCycleHistory);
  }

  final adding = _has(text, _addVerbs);
  final opening = _has(text, _openVerbs);
  final spending = _has(text, _spendVerbs);
  // A form is started by asking to add one, or by saying an amount for it;
  // the same words with "open" or alone go to the section.
  final wantsForm = !opening && (adding || amount != null);
  String? nameAfter() => _nameFrom(forAmount);
  // Paying: a bill is marked paid in the Bill Planner; the installment or
  // loan itself is taken on its own page, where Pay Now and paying in
  // advance live.
  final paying = _has(text, _payVerbs);
  final forPlan = _has(text, _installmentWords) || _has(text, _debtWords);
  final noBill = !_has(text, _billWords);

  // Paying ahead of the plan's own dates, said on its own or of the plan:
  // "pay in advance", "hulog nang maaga", "bayad next month". Checked
  // before paying now, which the same phrase can contain. The short
  // "when" words only count said of paying or of the plan, and adding a
  // plan that starts next month is still the form rather than a payment.
  if (!opening &&
      noBill &&
      (!adding || paying) &&
      (_has(text, _advanceWords) ||
          ((paying || forPlan) &&
              (forPlan || amount == null) &&
              _has(text, _aheadWhen)))) {
    return command(VoiceCommandType.payInAdvance, name: nameAfter());
  }
  // Paying the plan itself: said of the plan, or as the Pay Now button is
  // called — "pay now", "bayad ngayon". Bills are never meant here, so a
  // bill word sends it on to the Bill Planner below.
  if (!opening && noBill && paying && forPlan) {
    return command(VoiceCommandType.payNow, name: nameAfter());
  }
  if (!opening && noBill && _has(text, _nowPay)) {
    return command(VoiceCommandType.payNow, name: nameAfter());
  }
  // "Bayad na", "nagbayad na ako" said on its own: what Pay Now says when
  // the month's due is already taken — but only with no amount of its
  // own, which makes it an expense being recorded.
  if (!opening && noBill && amount == null && _has(text, _alreadyPaid)) {
    return command(VoiceCommandType.payNow, name: nameAfter());
  }

  if (_has(text, _moveVerbs) && !_has(text, _feeWords)) {
    final (from, to) = _walletsIn(text);
    final savings = to != null && _has(to.toLowerCase(), _savingsWords);
    return VoiceCommand(
      type: VoiceCommandType.transfer,
      expense: expense,
      from: from,
      to: savings ? null : to,
      toSavings: savings,
    );
  }

  // "Save for a laptop", "ipon para sa laptop": a new goal.
  if (!opening && _has(text, _saveFor)) {
    return command(VoiceCommandType.goal, name: nameAfter());
  }
  if (_has(text, _goalWords)) {
    // "Add 500 to my laptop goal" puts money in a goal, which is done on
    // the goal's own page.
    final intoGoal =
        amount != null &&
        !_has(text, r'new|create|bagong|bago|gumawa|gawa') &&
        _has(text, r'(to|into|sa|para sa)( \w+){0,3} (goal|goals|layunin)');
    if (wantsForm && !intoGoal) {
      return command(VoiceCommandType.goal, name: nameAfter());
    }
    return open(VoiceDestination.goals);
  }

  // "Ipon 500", "add 500 to savings": money moved into savings.
  if (_has(text, _savingsWords) && amount != null && !opening) {
    return VoiceCommand(
      type: VoiceCommandType.transfer,
      expense: expense,
      toSavings: true,
    );
  }

  if (_has(text, _installmentWords)) {
    return wantsForm
        ? command(VoiceCommandType.installment, name: nameAfter())
        : open(VoiceDestination.installments);
  }
  if (_has(text, _debtWords)) {
    return wantsForm
        ? command(VoiceCommandType.debt, name: nameAfter())
        : open(VoiceDestination.debts);
  }

  if (_has(text, _billWords)) {
    if (spending || paying) return open(VoiceDestination.bills);
    return wantsForm
        ? command(VoiceCommandType.bill, name: nameAfter())
        : open(VoiceDestination.bills);
  }

  if (_has(text, _walletWords) && adding && !opening) {
    return command(VoiceCommandType.wallet, name: nameAfter());
  }

  final source = _incomeSourceFor(text);
  final isIncome =
      !spending &&
      (_has(text, _incomeWords) ||
          // "Kita" alone also means "you" or "see": income only when added.
          (adding && _has(text, r'kita')) ||
          (source != null && _has(text, _incomeVerbs)));
  if (isIncome && (!opening || amount != null)) {
    return command(
      VoiceCommandType.income,
      incomeSource: source ?? otherIncomeSource,
    );
  }

  final destination = _destinationFor(text);
  if (destination != null && (opening || amount == null)) {
    return open(destination);
  }

  return command(VoiceCommandType.expense);
}

/// The wallet among [wallets] that [spoken] names: by its name, or by what
/// it is, as "cash", "bangko" or "savings" when there is only one of those.
/// Null when none, or more than one, fits.
Wallet? matchSpokenWallet(String? spoken, Iterable<Wallet> wallets) {
  if (spoken == null) return null;
  final said = _letters(spoken);
  if (said.isEmpty) return null;
  final open = wallets.where((wallet) => !wallet.archived).toList();

  Wallet? only(bool Function(Wallet wallet) test) {
    final found = open.where(test).toList();
    return found.length == 1 ? found.single : null;
  }

  final byName = only((wallet) {
    final name = _letters(wallet.name);
    return name == said ||
        (said.length >= 3 && name.startsWith(said)) ||
        (name.length >= 3 && said.startsWith(name));
  });
  if (byName != null) return byName;

  if (RegExp(r'^(cash|cashonhand|pera|perako|cashko)$').hasMatch(said)) {
    return only(
      (wallet) => wallet.type == WalletType.cash && !wallet.isSetAside,
    );
  }
  if (RegExp(r'^(bank|bangko|cashinbank|bankko|bangkoko)$').hasMatch(said)) {
    return only(
      (wallet) => wallet.type == WalletType.bank && !wallet.isSetAside,
    );
  }
  if (RegExp(r'^(savings?|ipon|naipon)$').hasMatch(said)) {
    return savingsWalletOf(open);
  }
  return null;
}

/// The one savings account money can go into, or null with none or more
/// than one, so the user picks.
Wallet? savingsWalletOf(Iterable<Wallet> wallets) {
  final accounts = wallets
      .where(
        (wallet) =>
            !wallet.archived &&
            wallet.purpose == WalletPurpose.savings &&
            !wallet.isLockedSavings,
      )
      .toList();
  return accounts.length == 1 ? accounts.single : null;
}

// --------------------------------------------------------------- the words

const _addVerbs =
    r'add|new|create|make|record|log|set up|setup|start|'
    r'magdagdag|dagdag|dagdagan|idagdag|mag add|iadd|gumawa|gawa|gawan|'
    r'gagawa|bago|bagong|maglagay|lagay|ilagay|itala|magtala|mag record|'
    r'irecord|i record';

const _openVerbs =
    r'open|show|view|go|go to|goto|navigate|visit|switch|take me|see|check|'
    r'launch|display|buksan|ibukas|pabukas|pumunta|punta|puntahan|ipakita|'
    r'pakita|ipakita mo|tingnan|tignan|patingin|makita|silipin|dalhin';

const _spendVerbs =
    r'spent|spend|paid|bought|buy|gastos|gumastos|nagastos|ginastos|'
    r'bumili|binili|nagbayad|binayaran|bayad';

const _payVerbs =
    r'pay|paid|paying|bayad|magbayad|nagbayad|binayaran|bayaran|babayaran|'
    r'hulog|naghulog|maghulog|ihulog|naghuhulog|maghuhulog|'
    r'settle|settled|settling|isettle|nag settle|mag settle';

/// Paying a plan ahead of its own dates: "pay in advance", "hulog nang
/// maaga", "hulog sa susunod na buwan", and the Taglish mixes of the two.
const _advanceWords =
    r'in advance|pay ahead|paying ahead|pay next month|advance payment|'
    r'payments in advance|early payment|early payments|prepay|prepaying|'
    r'advance na|ahead na|'
    r'hulog ahead|bayad ahead|hulog nang maaga|hulog ng maaga|'
    r'maghulog nang maaga|naghulog nang maaga|bayaran nang maaga|'
    r'bayad nang maaga|magbayad nang maaga|maagang hulog|maagang bayad|'
    r'hulog sa susunod na buwan|bayad sa susunod na buwan|'
    r'bayaran sa susunod na buwan|sa susunod na hulog';

/// The same thing said of when rather than in full phrases: "early",
/// "maaga", "next month", "susunod na buwan" — said of paying or of the
/// plan, so an expense or income naming a month is never taken for one.
const _aheadWhen =
    r'early|earlier|maaga|next month|susunod na buwan|susunod na buwanan';

/// The Pay Now button's own words, which say the plan is meant even
/// without naming it: "pay now", "bayad ngayon", "bayaran na", "hulugan
/// mo na".
/// The Pay Now button's own words, which say the plan is meant even
/// without naming it: "pay now", "bayad ngayon", "bayaran na", "hulugan
/// mo na".
const _nowPay =
    r'pay now|pay today|pay na|pay it now|pay that now|pay natin|'
    r'bayad ngayon|bayaran ngayon|magbayad ngayon|'
    r'hulog ngayon|ihulog ngayon|maghulog ngayon|'
    r'bayaran na|bayaran ko na|bayaran mo na|bayaran natin|'
    r'hulugan na|hulugan mo|hulugan ko|hulugan natin|hulugan niyo|'
    r'hulog na|hulog ko na|hulog mo na|hulog natin|'
    r'ihulog na|maghulog na|naghulog na';

/// "I already paid" said on its own: Pay Now's "already paid" screen.
/// With an amount and no plan named it is an expense being recorded
/// instead — "nagbayad na ako ng 500 sa jeep" — so the amount holds it
/// back until the plan's own words bring it here.
const _alreadyPaid =
    r'paid na|bayad na|bayad ko na|bayad mo na|nagbayad na|binayaran na';

const _moveVerbs =
    r'transfer|move|moved|ilipat|lipat|maglipat|inilipat|nilipat|'
    r'mag transfer|itransfer|i transfer|nagtransfer|'
    // Cash in and cash out move money between cash and an e-wallet or bank.
    r'cash in|cashin|mag cash in|nag cash in|cash out|cashout|'
    r'withdraw|withdrew|nag withdraw|mag withdraw|magwithdraw|nagwithdraw|'
    r'winithdraw';

/// What a bank or e-wallet charged: an expense of its own, so "transfer
/// fee 25" or "cash in fee 15" is never read as the transfer itself.
const _feeWords =
    r'fee|fees|service charge|bank charge|convenience fee|processing fee';

const _scan = r'scan|iscan|i scan|mag scan|magscan';
const _receipt = r'receipt|receipts|resibo';

const _saveFor =
    r'save for|saving for|save up for|mag ipon para sa|ipon para sa|'
    r'iipon para sa|magiipon para sa|mag iipon para sa';

const _goalWords = r'goal|goals|layunin|pangarap';
const _savingsWords =
    r'savings|saving|ipon|naipon|iipon|mag ipon|magipon|impok|mag impok|'
    r'itabi|magtabi|set aside|ipunin';
const _installmentWords =
    r'installment|installments|instalment|instalments|hulugan|hulog|'
    r'hinuhulugan|hinulugan|inhulugan|hulugang|naghulog|maghulog|ihulog|'
    r'naghuhulog|maghuhulog|amortization|amortizations|amortisation';
const _debtWords =
    r'debt|debts|loan|loans|utang|utangan|nangutang|umutang|inutang|'
    r'humiram|hiniram|borrowed|borrow|mangutang|uutang';
const _billWords = r'bill|bills|bayarin|bill planner|bill calendar';
const _walletWords =
    r'wallet|wallets|pitaka|e wallet|ewallet|bank account|account';

const _incomeWords =
    r'income|salary|sweldo|suweldo|sahod|paycheck|payday|wage|wages|arawan|'
    r'allowance|baon|scholarship|freelance|sideline|raket|kinita|kumita|'
    r'inflow|got paid|received|natanggap|nakatanggap|tumanggap|earned|'
    // Pay on top of the usual, and earnings said as such.
    r'bonus|13th month|thirteenth month|13th month pay|mid year bonus|'
    r'commission|komisyon|incentive|incentives|kita ko|kita namin|'
    r'kita ngayon|tips ko|'
    // Money sent by family to the user, not sent by the user.
    r'padala ni|padala ng|padala galing|padala mula|remittance from|'
    r'natanggap na padala|ayuda|'
    // Money given back.
    r'refund|refunded|ibinalik|binalik';
const _incomeVerbs =
    r'received|receive|earned|earn|natanggap|nakatanggap|tumanggap|'
    r'binigyan|nabigyan|sold|nabenta|naibenta|nagbenta|binenta|benta|'
    r'got paid|nakakuha|'
    // From someone: "galing kay lola", "mula kay tito".
    r'galing kay|galing kina|mula kay|mula kina|from my';

/// The words after a number that make it a count of payments.
const _countWords =
    r'(?:na\s+)?(?:months?|monthly payments?|payments?|gives|'
    r'buwan|hulog|hulugan|beses|times|weeks?|linggo|installments?)\b';

/// "12 months", "12 na buwan", "12 payments", "12 gives", "12 hulog".
final _paymentCount = RegExp(
  r'\b(\d{1,3})\s*'
  '$_countWords',
  caseSensitive: false,
);

/// The amount is each payment: "1,500 a month", "kada buwan", "monthly".
final _perPayment = RegExp(
  r'\b(a|per|each|every|kada|bawat|tuwing|isang) (month|buwan|week|linggo|'
  r'payday|sahod|kinsenas|katapusan)\b|\b(monthly|buwanan|buwan buwan|'
  r'weekly|lingguhan|kada kinsenas)\b',
);

bool _has(String text, String words) =>
    RegExp('\\b(?:$words)\\b').hasMatch(text);

/// Lowercase words with single spaces: no punctuation, and "mag-ipon" as
/// "mag ipon".
String _normalize(String words) => words
    .toLowerCase()
    .replaceAll(RegExp(r"[’'`]"), '')
    .replaceAll(RegExp(r'[^a-z0-9ñ ]'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

String _letters(String text) => text
    .toLowerCase()
    .replaceAll(RegExp(r'\b(wallet|account|ko)\b'), '')
    .replaceAll(RegExp('[^a-z0-9]'), '');

String? _incomeSourceFor(String words) {
  // Pay by the day or the hour is a wage; checked first, so "daily wage"
  // is never read as a salary.
  if (_has(words, r'wage|wages|arawan|daily pay|daily rate')) return 'Wage';
  if (_has(
    words,
    r'salary|paycheck|payday|sweldo|suweldo|sahod|bonus|13th month|'
    r'thirteenth month|mid year bonus|incentive|incentives',
  )) {
    return 'Salary';
  }
  if (_has(words, r'allowance|allowances|baon')) return 'Allowance';
  if (_has(words, r'part time job|part time|parttime')) {
    return 'Part-time Job';
  }
  if (_has(words, r'business|negosyo|tindahan|paninda')) return 'Business';
  if (_has(
    words,
    r'freelance|freelancing|sideline|raket|commission|komisyon',
  )) {
    return 'Freelance';
  }
  if (_has(words, r'scholarship|iskolarship')) return 'Scholarship';
  if (_has(
    words,
    r'gift|regalo|pamasko|aguinaldo|bigay|binigyan|nabigyan|bigyan|'
    r'padala|remittance|ayuda',
  )) {
    return 'Gift';
  }
  if (_has(words, r'refund|ibinalik|binalik|sukli')) return 'Refund';
  if (_has(
    words,
    r'sold something|sold|sale|nabenta|naibenta|nagbenta|binenta|benta',
  )) {
    return 'Sold Something';
  }
  if (_has(words, r'interest|tubo')) return 'Interest';
  return null;
}

VoiceDestination? _destinationFor(String words) {
  const destinations = <VoiceDestination, String>{
    VoiceDestination.home: r'home|dashboard|bahay|simula',
    VoiceDestination.transactions:
        r'transactions|transaction|transaction history|history|expenses|'
        r'mga gastos|gastos ko|talaan|kasaysayan|transaksyon|transaksiyon',
    VoiceDestination.bills: _billWords,
    VoiceDestination.wallet: r'wallets|wallet|pitaka|accounts|account',
    VoiceDestination.savings: _savingsWords,
    VoiceDestination.installments: _installmentWords,
    VoiceDestination.debts: _debtWords,
    VoiceDestination.goals: _goalWords,
    VoiceDestination.reports: r'reports|report|ulat|summary|buod|chart|charts',
    VoiceDestination.settings: r'settings|setting|profile|setup|ayos|ayusin',
    VoiceDestination.scanReceipt:
        r'scan receipt|scan a receipt|receipt scanner|receipt scan|'
        r'scan resibo|iscan ang resibo',
    VoiceDestination.assistant:
        r'assistant|ai assistant|ai|chatbot|chat bot|chat|fin|katulong',
    VoiceDestination.expenseCategories:
        r'expense categories|manage categories|categories|category|'
        r'mga kategorya|kategorya',
    VoiceDestination.payCycleHistory:
        r'pay cycle history|paycheck history|pay period history|cash inflows|'
        r'inflows|income|ang kita|mga kita|kita ko|sweldo|sahod',
    VoiceDestination.reminders: r'reminders|reminder|notifications|paalala',
    VoiceDestination.help: r'help|support|tulong',
  };
  for (final entry in destinations.entries) {
    if (_has(words, entry.value)) return entry.key;
  }
  return null;
}

// ------------------------------------------------------------- the details

/// The wallets a transfer is from and to, as said: "from GCash to BDO",
/// "mula sa GCash papunta sa BDO", "ilipat ang 500 sa BDO".
(String?, String?) _walletsIn(String text) {
  final clean = text
      .replaceAll(RegExp(r'\b\d+(?:\s?k)?\b'), ' ')
      .replaceAll(RegExp(r'\b(pesos?|piso|php)\b'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  const fromWords = r'from|mula sa|mula|galing sa|galing';
  const toWords = r'to|into|papunta sa|papuntang|papunta|patungo sa|patungong';
  final from = RegExp(
    '\\b(?:$fromWords) (.+?)(?= (?:$toWords|sa)\\b|\$)',
  ).firstMatch(clean)?.group(1);
  var to = RegExp(
    '\\b(?:$toWords) (.+?)(?= (?:$fromWords)\\b|\$)',
  ).firstMatch(clean)?.group(1);
  // Tagalog names where it goes with a plain "sa": "ilipat sa BDO".
  to ??= RegExp(
    '(?<!mula |galing )\\bsa (.+?)(?= (?:$fromWords)\\b|\$)',
  ).firstMatch(clean)?.group(1);
  return (_walletName(from), _walletName(to));
}

String? _walletName(String? said) {
  if (said == null) return null;
  final name = said
      .replaceAll(
        RegExp(r'\b(my|the|ang|aking|ko|po|na|wallet|account|please)\b'),
        ' ',
      )
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return name.isEmpty ? null : _tidyName(name);
}

/// Words that start a command or join one, never part of what something is
/// called.
const _notName = {
  // English
  'add', 'new', 'create', 'make', 'record', 'log', 'set', 'up', 'setup',
  'start', 'a', 'an', 'the', 'my', 'for', 'to', 'of', 'in', 'on', 'at',
  'from', 'with', 'and', 'please', 'i', 'me', 'want', 'would', 'like',
  'need', 'called', 'named', 'is', 'it', 'that', 'this', 'save', 'saving',
  'savings', 'every', 'each', 'per', 'month', 'months', 'monthly', 'week',
  'weeks', 'weekly', 'year', 'yearly', 'payment', 'payments', 'pesos',
  'peso', 'php', 'piso', 'worth', 'amount', 'target', 'bill', 'bills',
  'goal', 'goals', 'installment', 'installments', 'instalment',
  'instalments', 'debt', 'debts', 'loan', 'loans', 'borrowed', 'borrow',
  'wallet', 'wallets', 'account', 'owe', 'gives', 'times', 'due', 'about',
  // Tagalog
  'magdagdag', 'dagdag', 'idagdag', 'dagdagan', 'mag', 'gumawa', 'gawa',
  'gawan', 'gagawa', 'bago', 'bagong', 'lagay', 'maglagay', 'ilagay',
  'itala', 'magtala', 'ng', 'na', 'sa', 'kay', 'ni', 'para', 'ang', 'mga',
  'ko', 'ako', 'akong', 'aking', 'ka', 'mo', 'po', 'lang', 'yung', 'iyong',
  'nang', 'may', 'meron', 'mayroon', 'utang', 'nangutang', 'umutang',
  'inutang', 'humiram', 'hiniram', 'mangutang', 'hulugan', 'hulog',
  'hulugang', 'bayarin', 'bayad', 'layunin', 'pangarap', 'pitaka', 'ipon',
  'iipon', 'magipon', 'kada', 'tuwing', 'bawat', 'buwan', 'buwanan',
  'linggo', 'lingguhan', 'taon', 'beses', 'gusto', 'kong', 'pa', 'din',
  'rin', 'naman', 'tapos', 'isang', 'halaga', 'nagkakahalaga',
  'iadd', 'irecord',
  // Paying a plan, so those words are never taken for what it is called
  'pay', 'paid', 'paying', 'now', 'today', 'ngayon', 'kaagad', 'agad',
  'advance', 'ahead', 'next', 'susunod', 'maaga', 'bayaran', 'magbayad',
  'nagbayad', 'binayaran', 'maghulog', 'naghulog', 'ihulog', 'naghuhulog',
  'maghuhulog', 'settle', 'settled', 'settling', 'isettle', 'early',
  'earlier', 'amortization', 'amortizations', 'amortisation', 'natin',
  'namin', 'niyo', 'nyo', 'tayo',
};

/// What the bill, goal, installment, debt or wallet is called: what was
/// said, less the command words and the amount. Null when nothing is left.
String? _nameFrom(String spoken) {
  final words = spoken
      .replaceAll(RegExp(r'₱\s?[\d,.]+|\b[\d,.]+\s?k?\b'), ' ')
      // "Mag-ipon" is two words to drop; "Pag-IBIG" is put back together.
      .split(RegExp(r'[\s,.!?-]+'))
      .map((word) => word.replaceAll(RegExp(r"^[^\wñÑ]+|[^\wñÑ]+$"), ''))
      .where((word) => word.isNotEmpty)
      .where((word) => !_notName.contains(word.toLowerCase()))
      .toList();
  if (words.isEmpty) return null;
  return _tidyName(words.join(' '));
}

/// Capitalized, with the names people say in lowercase written properly.
String _tidyName(String name) {
  const proper = {
    'sss': 'SSS',
    'gsis': 'GSIS',
    'bdo': 'BDO',
    'bpi': 'BPI',
    'pnb': 'PNB',
    'rcbc': 'RCBC',
    'gcash': 'GCash',
    'g cash': 'GCash',
    'pag ibig': 'Pag-IBIG',
    'pag-ibig': 'Pag-IBIG',
    'pagibig': 'Pag-IBIG',
    'meralco': 'Meralco',
    'pldt': 'PLDT',
    'maya': 'Maya',
  };
  var tidy = name;
  proper.forEach((said, written) {
    tidy = tidy.replaceAll(
      RegExp('\\b${RegExp.escape(said)}\\b', caseSensitive: false),
      written,
    );
  });
  return tidy[0].toUpperCase() + tidy.substring(1);
}

// ----------------------------------------------------------------- numbers

/// Amounts said as words, written as digits: "limandaan" as 500, "isang
/// libo't dalawang daan" as 1200, "two hundred fifty" as 250.
///
/// A small number on its own, as in "isang kape", stays a word: only one
/// with hundreds or thousands in it, one of twenty or more, or one followed
/// by "pesos" is taken as an amount.
String spokenNumbersToDigits(String text) {
  final tokens = RegExp(r"[A-Za-zÑñ'’]+|\d+").allMatches(text).toList();
  final out = StringBuffer();
  var copied = 0;
  var i = 0;
  while (i < tokens.length) {
    final run = _numberRun(text, tokens, i);
    if (run == null) {
      i++;
      continue;
    }
    out
      ..write(text.substring(copied, tokens[i].start))
      ..write(run.value);
    copied = tokens[run.end - 1].end;
    i = run.end;
  }
  out.write(text.substring(copied));
  return joinSplitNumbers(out.toString());
}

/// A round number and a smaller one after it, as a phone writes "one
/// hundred fifty" said with a pause: "100 50" or "1000-50". Never a count
/// of payments, as in "48,000 12 months".
final _splitNumber = RegExp(
  r'\b(\d{1,3}(?:,\d{3})+|\d+)(?:\s*[-–]\s*|\s+(?:and\s+)?)(\d{1,3})\b'
  r'(?![.,]\d|\s*'
  '$_countWords)',
  caseSensitive: false,
);

final _writtenNumber = RegExp(r'\d{1,3}(?:,\d{3})+|\d+');

/// Numbers the phone glued together. Having first written "80,000", it may
/// write "eighty thousand five hundred" as "80000500" or "80,000,500", and
/// "one hundred fifty" as "10050" after "100". A number that is one of
/// [earlier]'s with a smaller one stuck on its zeros is taken as their sum.
/// [earlier] is what the phone wrote before in the same listen; a number
/// never seen in parts, such as "10,050" said whole, is left as it is.
String unglueNumbers(String text, Iterable<String> earlier) {
  final seen = {
    for (final before in earlier)
      for (final written in [before, spokenNumbersToDigits(before)])
        for (final match in _writtenNumber.allMatches(written))
          match[0]!.replaceAll(',', ''),
  }.toList()..sort((a, b) => b.length.compareTo(a.length));
  return text.replaceAllMapped(_writtenNumber, (match) {
    final digits = match[0]!.replaceAll(',', '');
    for (final part in seen) {
      if (part.length >= digits.length || !digits.startsWith(part)) continue;
      final rest = digits.substring(part.length);
      final round = int.tryParse(part);
      final added = int.tryParse(rest);
      if (round == null || added == null || rest.startsWith('0')) continue;
      var room = 1;
      for (var i = 0; i < rest.length; i++) {
        room *= 10;
      }
      if (round % 100 == 0 && round % room == 0) return '${round + added}';
    }
    return match[0]!;
  });
}

/// "100 50" as 150, "1000 500" as 1500, "2,000 300 50" as 2350. Only a
/// round hundred or thousand takes the number after it, and only one that
/// fits in its zeros, so "100 500" and "150 2" stay apart.
String joinSplitNumbers(String text) {
  while (true) {
    var joined = false;
    text = text.replaceAllMapped(_splitNumber, (match) {
      // Too long to be a number is left as it was.
      final round = int.tryParse(match[1]!.replaceAll(',', '')) ?? 1;
      final small = match[2]!;
      final room = switch (small.length) {
        1 => 10,
        2 => 100,
        _ => 1000,
      };
      if (round % 100 != 0 || round % room != 0 || int.parse(small) == 0) {
        return match[0]!;
      }
      joined = true;
      return '${round + int.parse(small)}';
    });
    if (!joined) return text;
  }
}

const _units = {
  'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6,
  'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'eleven': 11,
  'twelve': 12, 'thirteen': 13, 'fourteen': 14, 'fifteen': 15,
  'sixteen': 16, 'seventeen': 17, 'eighteen': 18, 'nineteen': 19,
  'twenty': 20, 'thirty': 30, 'forty': 40, 'fifty': 50, 'sixty': 60,
  'seventy': 70, 'eighty': 80, 'ninety': 90,
  'isa': 1, 'isang': 1, 'dalawa': 2, 'dalawang': 2, 'tatlo': 3,
  'tatlong': 3, 'apat': 4, 'lima': 5, 'limang': 5, 'anim': 6, 'pito': 7,
  'pitong': 7, 'walo': 8, 'walong': 8, 'siyam': 9, 'sampu': 10,
  'sampung': 10, 'labing': 10, 'labin': 10,
  'dalawampu': 20, 'tatlumpu': 30, 'apatnapu': 40, 'limampu': 50,
  'animnapu': 60, 'pitumpu': 70, 'walumpu': 80, 'siyamnapu': 90,
  // Said the Spanish way, as prices often are.
  'singko': 5, 'diyes': 10, 'dyes': 10, 'onse': 11, 'dose': 12,
  'trese': 13, 'katorse': 14, 'kinse': 15, 'bente': 20, 'beinte': 20,
  'trenta': 30, 'treinta': 30, 'kwarenta': 40, 'kuwarenta': 40,
  'singkwenta': 50, 'sinkwenta': 50, 'sisenta': 60, 'setenta': 70,
  'otsenta': 80, 'nobenta': 90,
};

const _hundreds = {'hundred', 'daan', 'raan', 'siyento', 'syento'};
const _thousands = {'thousand': 1000, 'libo': 1000, 'mil': 1000};
const _millions = {'million', 'milyon'};
const _joins = {'and', 'at', 'y', 'na', 'ng'};
const _currency = {'pesos', 'peso', 'piso', 'php'};

/// What one spoken word is worth, as a number or a multiplier.
({int value, int times})? _wordValue(String word) {
  if (_units[word] case final unit?) return (value: unit, times: 1);
  if (_hundreds.contains(word)) return (value: 0, times: 100);
  if (_thousands[word] case final thousand?) return (value: 0, times: thousand);
  if (_millions.contains(word)) return (value: 0, times: 1000000);
  // "dalawampung", "limampu't", "libo't".
  for (final ending in const ['ng', 't', 'g']) {
    if (word.length > ending.length + 2 && word.endsWith(ending)) {
      final stem = word.substring(0, word.length - ending.length);
      if (_units[stem] case final unit? when unit >= 10) {
        return (value: unit, times: 1);
      }
      if (_thousands.containsKey(stem)) return (value: 0, times: 1000);
    }
  }
  // "labindalawa", "labingisa": ten and one more word.
  for (final start in const ['labing', 'labin']) {
    if (word.startsWith(start) && word.length > start.length) {
      final rest = _units[word.substring(start.length)];
      if (rest != null && rest < 10) return (value: 10 + rest, times: 1);
    }
  }
  // "limandaan", "apatnaraan", "sanlibo": a number and its hundreds or
  // thousands said as one word.
  for (final (ending, times) in const [
    ('daan', 100),
    ('raan', 100),
    ('libo', 1000),
  ]) {
    if (!word.endsWith(ending) || word.length == ending.length) continue;
    var stem = word.substring(0, word.length - ending.length);
    if (stem == 'san' || stem == 'sang') return (value: times, times: 1);
    for (final link in const ['na', 'ng', 'n']) {
      if (_units[stem] != null) break;
      if (stem.endsWith(link)) {
        stem = stem.substring(0, stem.length - link.length);
      }
    }
    if (_units[stem] case final unit? when unit < 10) {
      return (value: unit * times, times: 1);
    }
  }
  return null;
}

/// The number said from token [start] on, and the token after it, or null
/// when no amount starts there.
({int value, int end})? _numberRun(
  String text,
  List<RegExpMatch> tokens,
  int start,
) {
  var total = 0;
  var group = 0;
  var bigWord = false;
  var lastNumber = -1;
  for (var i = start; i < tokens.length; i++) {
    if (i > start) {
      final gap = text.substring(tokens[i - 1].end, tokens[i].start);
      if (!RegExp(r'^[\s-]*$').hasMatch(gap)) break;
    }
    final word = tokens[i][0]!.toLowerCase().replaceAll(RegExp("['’]"), '');
    final digits = int.tryParse(word);
    if (digits != null) {
      // Only as in "2 libo", a digit said with its thousands.
      final next = i + 1 < tokens.length
          ? _wordValue(tokens[i + 1][0]!.toLowerCase())
          : null;
      if (next == null || next.times == 1 || lastNumber >= 0) break;
      group += digits;
      lastNumber = i;
      continue;
    }
    if (_joins.contains(word)) {
      if (lastNumber < 0) break;
      continue;
    }
    final value = _wordValue(word);
    if (value == null) break;
    if (value.times == 1) {
      group += value.value;
    } else if (value.times == 100) {
      group = (group == 0 ? 1 : group) * 100;
      bigWord = true;
    } else {
      total += (group == 0 ? 1 : group) * value.times;
      group = 0;
      bigWord = true;
    }
    lastNumber = i;
  }
  if (lastNumber < 0) return null;
  final value = total + group;
  final end = lastNumber + 1;
  final nextWord = end < tokens.length ? tokens[end][0]!.toLowerCase() : '';
  if (value <= 0 || !(bigWord || value >= 20 || _currency.contains(nextWord))) {
    return null;
  }
  return (value: value, end: end);
}
