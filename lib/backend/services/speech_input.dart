import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:speech_to_text/speech_to_text.dart' as speech;

import '../models/voice_command.dart';
import 'connection_status.dart';

/// Why voice entry could not listen.
enum SpeechProblem {
  /// The microphone is not allowed for FinAssist.
  noPermission,

  /// The phone's speech recognition is missing, turned off or not working,
  /// or has nothing for its language.
  unavailable,

  /// Speech recognition needed the internet and couldn't reach it: there is
  /// no connection, and the phone hasn't downloaded this language for
  /// offline use.
  offline,

  /// Anything else. Trying again usually works.
  failed,
}

/// The phone's own speech recognition, used for voice entry.
///
/// Kept apart from the voice screen so tests can stand in for the microphone.
class SpeechInput {
  SpeechInput({speech.SpeechToText? engine, Future<bool> Function()? isOnline})
    : _given = engine,
      _isOnline = isOnline ?? deviceIsOnline;

  final speech.SpeechToText? _given;

  /// Whether the phone has a connection. Tests give their own answer.
  final Future<bool> Function() _isOnline;

  // The plugin is one shared object for the whole app, unless a test gives
  // its own.
  speech.SpeechToText get _engine => _given ?? speech.SpeechToText();

  /// Counts listens, so a message from an earlier one is never taken as news
  /// about this one.
  static int _listens = 0;

  /// Shuts down the listen in progress, timers and all, when the user stops
  /// or a new listen starts.
  static void Function()? _dropCurrent;

  /// Listening never runs longer than this, whatever the plugin reports.
  static const limit = Duration(seconds: 35);

  /// Starts listening. [onWords] gets the words heard so far. [onStopped]
  /// runs once listening ends, with the problem if there was one; it may run
  /// again if the problem is only reported after the end.
  ///
  /// Returns why listening could not start, or null once it has.
  /// [stopOnSilence] ends the listen after a short pause, which suits a
  /// listen the user did not start by holding the mic. While the mic is held
  /// the user says when they are done by letting go, so pausing for thought
  /// must not cut them off.
  ///
  /// [localeId] is the language to listen for, such as 'fil-PH'; null
  /// listens in the phone's own language.
  Future<SpeechProblem?> start({
    required ValueChanged<String> onWords,
    required ValueChanged<SpeechProblem?> onStopped,
    bool stopOnSilence = true,
    String? localeId,
  }) async {
    final engine = _engine;
    _dropCurrent?.call();
    _dropCurrent = null;
    final listen = ++_listens;
    var dropped = false;
    bool current() => listen == _listens && !dropped;

    // Asks for the microphone the first time.
    final bool ready;
    try {
      ready = await engine.initialize(debugLogging: kDebugMode);
    } on PlatformException catch (error) {
      // A phone with no speech recognition, or with it turned off, is
      // reported as an error rather than as a plain "no".
      return error.code == 'recognizerNotAvailable'
          ? SpeechProblem.unavailable
          : SpeechProblem.failed;
    }
    if (!ready) {
      return await engine.hasPermission
          ? SpeechProblem.unavailable
          : SpeechProblem.noPermission;
    }

    // Offline, the phone can turn speech into text only in a language it has
    // downloaded for offline use.
    final offline = !await _isOnline();

    // An earlier listen that is still shutting down would send its last
    // messages into this one, so it is ended first, with no one listening.
    engine
      ..statusListener = null
      ..errorListener = null;
    await engine.cancel();
    if (!current()) return null;

    SpeechProblem? problem;
    // Whether this listen has shown a sign of life yet.
    var active = false;
    var stopped = false;
    Timer? lastWords;
    Timer? tooLong;
    // Offline, the phone clears its words at each pause and hears the next
    // ones afresh, so what came before the clearing is kept and added to.
    var earlier = '';
    var shown = '';
    // Everything the phone has written in this listen, so a number it glues
    // together from parts it showed before can be pulled apart again.
    final written = <String>[];

    void end() {
      if (stopped || !current()) return;
      stopped = true;
      lastWords?.cancel();
      tooLong?.cancel();
      onStopped(problem);
    }

    // Once words are heard, the plugin can hold back "done" for good while
    // it waits for a final result that never comes. After the phone stops
    // listening, the last words get a moment to arrive, then it ends.
    void windDown() {
      lastWords ??= Timer(const Duration(milliseconds: 800), end);
    }

    // The plugin keeps the listeners from its first start, so every listen
    // sets its own. Otherwise a second visit never hears that it stopped.
    engine.statusListener = (status) {
      if (!current()) return;
      if (status == speech.SpeechToText.listeningStatus) {
        active = true;
      } else if (!active) {
        // Before this listen began: the end of an earlier one.
        return;
      } else if (status == speech.SpeechToText.doneStatus) {
        end();
      } else if (status == speech.SpeechToText.notListeningStatus) {
        windDown();
      }
    };
    engine.errorListener = (error) {
      if (!current()) return;
      final found = problemFor(error.errorMsg);
      // Offline, a language the phone can't handle is one not downloaded.
      problem = offline && found == SpeechProblem.unavailable
          ? SpeechProblem.offline
          : found;
      if (stopped) {
        // Android can say it has stopped before it says why.
        if (problem != null) onStopped(problem);
      } else if (!active) {
        // It never began listening, so nothing else will follow.
        problem ??= SpeechProblem.failed;
        end();
      } else {
        windDown();
      }
    };

    tooLong = Timer(limit, end);
    _dropCurrent = () {
      dropped = true;
      lastWords?.cancel();
      tooLong?.cancel();
    };
    try {
      await engine.listen(
        onResult: (result) {
          if (!current() || stopped) return;
          active = true;
          final said = result.recognizedWords.trim();
          final words = unglueNumbers(said, written);
          written.add(said);
          if (words.isEmpty) {
            earlier = shown;
          } else {
            shown = earlier.isEmpty ? words : '$earlier $words';
            onWords(shown);
          }
          if (result.finalResult) end();
        },
        listenOptions: speech.SpeechListenOptions(
          // Offline, phones have no English (Philippines) or Filipino, only
          // English (US), so voice entry listens in that whatever was picked.
          localeId: offline ? 'en-US' : localeId,
          // Never the phone's separate offline-only engine (onDevice): on a
          // real phone it refused every listen after the first. The usual
          // engine uses the downloaded English (US) by itself when offline.
          onDevice: false,
          partialResults: true,
          cancelOnError: true,
          pauseFor: stopOnSilence
              ? const Duration(seconds: 3)
              : const Duration(seconds: 30),
          listenFor: const Duration(seconds: 30),
        ),
      );
    } catch (_) {
      // The screen reports it; this listen is over.
      stopped = true;
      tooLong.cancel();
      rethrow;
    }
    return null;
  }

  /// Stops listening. The screen keeps whatever was heard; nothing more is
  /// reported for this listen.
  Future<void> stop() {
    _dropCurrent?.call();
    _dropCurrent = null;
    return _engine.stop();
  }
}

/// What a speech recognition error means for the user. Hearing nothing is not
/// a problem, just an empty result.
@visibleForTesting
SpeechProblem? problemFor(String errorMsg) {
  switch (errorMsg) {
    case 'error_no_match':
    case 'error_speech_timeout':
      return null;
    case 'error_permission':
      return SpeechProblem.noPermission;
    case 'error_network':
    case 'error_network_timeout':
    case 'error_server':
    case 'error_server_disconnected':
      return SpeechProblem.offline;
    case 'error_language_not_supported':
    case 'error_language_unavailable':
    // Android's code when it cannot reach the phone's speech service, as
    // when that service is turned off or broken.
    case 'error_too_many_requests':
      return SpeechProblem.unavailable;
    default:
      return SpeechProblem.failed;
  }
}
