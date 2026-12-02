import 'package:connectivity_plus/connectivity_plus.dart';

bool _anyNetwork(List<ConnectivityResult> results) =>
    results.any((result) => result != ConnectivityResult.none);

/// Whether the phone is on Wi-Fi or mobile data right now. That says the
/// internet may be reachable, not that it is. Taken as yes when the phone
/// can't tell, so nothing is turned off by mistake.
Future<bool> deviceIsOnline() async {
  try {
    return _anyNetwork(await Connectivity().checkConnectivity());
  } catch (_) {
    return true;
  }
}

/// Whether the phone has a network connection, now and on every change.
Stream<bool> deviceOnlineStatus() async* {
  yield await deviceIsOnline();
  yield* Connectivity().onConnectivityChanged.map(_anyNetwork);
}
