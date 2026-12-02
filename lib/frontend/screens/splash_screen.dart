import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../../backend/services/launch_screen.dart';
import '../../backend/services/user_profile_service.dart';
import '../theme/app_buttons.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../widgets/app_logo.dart';
import 'financial_setup_screen.dart';
import 'email_verification_screen.dart';
import 'login_screen.dart';
import 'main_shell.dart';

/// Where the app should go after checking for a saved session.
enum StartDestination { signedOut, verifyEmail, setup, home }

/// How long the start waits for the server to refresh the saved session
/// before going on with the copy saved on this phone.
const sessionRefreshLimit = Duration(seconds: 5);

/// Checks for a signed-in user and whether they finished financial setup.
///
/// Without a connection the session saved on this phone is used as it is,
/// so the app still opens offline. It is refreshed again on the next start
/// with a connection.
Future<StartDestination> resolveStartDestination({FirebaseAuth? auth}) async {
  final session = auth ?? FirebaseAuth.instance;
  final user = await session.authStateChanges().first;

  if (user == null) return StartDestination.signedOut;
  try {
    await user.reload().timeout(sessionRefreshLimit);
  } on TimeoutException {
    // A connection too slow to answer: the same as none.
  } on FirebaseAuthException catch (error) {
    // Firebase can clear an invalid session while refreshing it.
    if (session.currentUser == null) return StartDestination.signedOut;
    if (error.code != 'network-request-failed') rethrow;
  }
  final refreshedUser = session.currentUser;
  if (refreshedUser == null) return StartDestination.signedOut;
  if (!refreshedUser.emailVerified) return StartDestination.verifyEmail;

  final setupCompleted = await UserProfileService.isSetupCompleted();
  return setupCompleted ? StartDestination.home : StartDestination.setup;
}

/// The app's first screen. Behind Android's launch screen it checks for a
/// saved session, then shows Log In, financial setup or the dashboard. If the
/// check fails it offers Try Again and Log Out.
class SplashScreen extends StatefulWidget {
  const SplashScreen({
    this.resolveDestination = resolveStartDestination,
    super.key,
  });

  /// How long the launch screen waits for the session check. After that the
  /// app shows the same logo with a loading ring, so a slow connection never
  /// looks frozen.
  static const launchScreenLimit = Duration(seconds: 2);

  final Future<StartDestination> Function() resolveDestination;

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  Timer? _limit;
  StartDestination? _destination;
  bool _hasError = false;

  @override
  void initState() {
    super.initState();
    _limit = Timer(SplashScreen.launchScreenLimit, LaunchScreen.release);
    _checkSession();
  }

  @override
  void dispose() {
    _limit?.cancel();
    LaunchScreen.release();
    super.dispose();
  }

  Future<void> _checkSession() async {
    setState(() {
      _destination = null;
      _hasError = false;
    });

    try {
      final destination = await widget.resolveDestination();
      if (!mounted) return;
      setState(() => _destination = destination);
    } catch (_) {
      if (!mounted) return;
      setState(() => _hasError = true);
    }

    // The first real screen is built, so it takes over from the launch screen.
    _limit?.cancel();
    LaunchScreen.release();
  }

  Future<void> _logOut() async {
    await FirebaseAuth.instance.signOut();
    if (!mounted) return;
    setState(() {
      _hasError = false;
      _destination = StartDestination.signedOut;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_hasError) {
      return _StartError(onRetry: _checkSession, onLogOut: _logOut);
    }

    return switch (_destination) {
      null => const _Loading(),
      StartDestination.signedOut => const LoginScreen(),
      StartDestination.verifyEmail => EmailVerificationScreen(
        email: FirebaseAuth.instance.currentUser?.email,
        user: FirebaseAuth.instance.currentUser,
      ),
      StartDestination.setup => const FinancialSetupScreen(),
      StartDestination.home => const MainShell(),
    };
  }
}

/// The launch screen redrawn by the app, with a loading ring under the logo.
/// Seen only when starting takes longer than usual, or after Try Again.
class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.appColors.card,
      body: const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // As tall as the ring and its gap below, so the logo stays in the
            // middle of the screen, where the launch screen had it.
            SizedBox(height: 60),
            _LaunchLogo(),
            SizedBox(height: 28),
            SizedBox(
              width: 32,
              height: 32,
              child: CircularProgressIndicator(
                color: appPrimaryBlue,
                semanticsLabel: 'Loading',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The logo as the launch screen shows it: the artwork 160 wide, in the
/// exact middle.
class _LaunchLogo extends StatelessWidget {
  const _LaunchLogo();

  @override
  Widget build(BuildContext context) {
    // The logo files are 600 x 548 with the artwork from (96, 129) to
    // (496, 344). At 240 wide the artwork is 160 wide, and its centre sits
    // 1.6 left of and 15 above the image's centre, so the image moves by that.
    return Transform.translate(
      offset: const Offset(1.6, 15),
      child: const AppLogo(width: 240, height: 219.2),
    );
  }
}

/// Shown when the saved session could not be checked.
class _StartError extends StatelessWidget {
  const _StartError({required this.onRetry, required this.onLogOut});

  final VoidCallback onRetry;
  final VoidCallback onLogOut;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;

    return Scaffold(
      backgroundColor: colors.card,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 30),
          child: Column(
            children: [
              const Spacer(),
              ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: const AppLogo(
                  width: 240,
                  height: 160,
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'We could not load your profile',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Check your connection and try again.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 15, color: context.appColors.textMuted, height: 1.4),
              ),
              const Spacer(),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: _ErrorActions(onRetry: onRetry, onLogOut: onLogOut),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ErrorActions extends StatelessWidget {
  const _ErrorActions({required this.onRetry, required this.onLogOut});

  final VoidCallback onRetry;
  final VoidCallback onLogOut;

  @override
  Widget build(BuildContext _) {
    return Row(
      children: [
        Expanded(
          child: ElevatedButton(
            onPressed: onLogOut,
            style: dangerButtonStyle(height: 52),
            child: const Text('Log Out'),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: ElevatedButton(
            onPressed: onRetry,
            style: openButtonStyle(height: 52),
            child: const Text('Try Again'),
          ),
        ),
      ],
    );
  }
}
