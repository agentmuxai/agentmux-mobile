import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../push/push_service.dart';
import 'auth_repository.dart';
import 'token_storage.dart';

final tokenStorageProvider = Provider<TokenStorage>((ref) => TokenStorage());

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(ref.watch(tokenStorageProvider));
});

/// Which sign-in of this run the app is on: it changes at every sign-in and
/// sign-out. What is kept for the signed-in person is keyed by it or watches
/// it, so none of one person's reaches the next.
final sessionProvider = StateProvider<int>((ref) => 0);

// AuthState — simple enum; screens redirect on unauthenticated.
enum AuthStatus { loading, authenticated, unauthenticated }

/// True after the sign-in ended by itself, for the app to say so. The next
/// sign-in or sign-out clears it.
final signInEndedProvider = StateProvider<bool>((ref) => false);

class AuthNotifier extends AsyncNotifier<AuthStatus> {
  @override
  Future<AuthStatus> build() async {
    final auth = ref.watch(authRepositoryProvider);
    var ended = false;
    final subscription = auth.sessionEnded.listen((_) {
      ended = true;
      _onSessionEnded();
    });
    ref.onDispose(subscription.cancel);
    final ok = await auth.isAuthenticated();
    return ok && !ended
        ? AuthStatus.authenticated
        : AuthStatus.unauthenticated;
  }

  /// The service no longer accepts the session, and it is already dropped.
  void _onSessionEnded() {
    ref.read(pushControllerProvider.notifier).pauseForEndedSignIn();
    ref.read(signInEndedProvider.notifier).state = true;
    ref.read(sessionProvider.notifier).state++;
    state = const AsyncValue.data(AuthStatus.unauthenticated);
  }

  /// Signs in. The state changes only on success; a failure (including
  /// [AuthCancelled]) is thrown to the caller, the sign-in page, which shows
  /// it. Not passing through a loading state keeps the app's router (rebuilt
  /// on every auth change) from leaving the sign-in page mid-flow.
  Future<void> signIn({SignInMethod method = SignInMethod.email}) async {
    final auth = ref.read(authRepositoryProvider);
    // Stored here only after a session that ended by itself.
    final before = await auth.getUserSub();
    await auth.signIn(method: method);
    // Another account must not inherit the last one's notifications.
    if (before != null && await auth.getUserSub() != before) {
      await ref
          .read(pushControllerProvider.notifier)
          .forgetAfterAccountDeletion();
    }
    ref.read(signInEndedProvider.notifier).state = false;
    ref.read(sessionProvider.notifier).state++;
    state = const AsyncValue.data(AuthStatus.authenticated);
  }

  Future<void> signOut() async {
    // The service forgets this phone while the session can still ask it to.
    await ref.read(pushControllerProvider.notifier).forgetForSignOut();
    await ref.read(authRepositoryProvider).signOut();
    ref.read(signInEndedProvider.notifier).state = false;
    ref.read(sessionProvider.notifier).state++;
    state = const AsyncValue.data(AuthStatus.unauthenticated);
  }

  /// The account was deleted (or the service says the session is gone): clear it
  /// here and become signed out.
  Future<void> endSessionAfterDeletion() async {
    await ref.read(pushControllerProvider.notifier).forgetAfterAccountDeletion();
    await ref.read(authRepositoryProvider).clearSession();
    ref.read(signInEndedProvider.notifier).state = false;
    ref.read(sessionProvider.notifier).state++;
    state = const AsyncValue.data(AuthStatus.unauthenticated);
  }
}

final authProvider = AsyncNotifierProvider<AuthNotifier, AuthStatus>(
  AuthNotifier.new,
);

/// The signed-in account's email; null when signed out or unknown.
final accountEmailProvider = FutureProvider<String?>((ref) async {
  final status = ref.watch(authProvider).valueOrNull;
  if (status != AuthStatus.authenticated) return null;
  try {
    return await ref.read(authRepositoryProvider).getAccountEmail();
  } catch (_) {
    return null;
  }
});
