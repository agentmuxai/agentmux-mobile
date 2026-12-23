import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_provider.dart';
import '../viewer/device_key_store.dart';
import '../viewer/paired_hosts_repository.dart' show secureStoreProvider;
import '../viewer/secure_store.dart';
import 'push_api.dart';
import 'push_keys.dart';
import 'push_models.dart';
import 'push_platform.dart';
import 'push_seal.dart';

const _appVersion = String.fromEnvironment('APP_VERSION', defaultValue: '0.1.0');

final pushPlatformProvider = Provider<PushPlatform>((_) => MethodChannelPushPlatform());

final pushKeyStoreProvider = Provider<PushKeyStore>(
  (ref) => PushKeyStore(ref.watch(secureStoreProvider)),
);

final pushApiProvider = Provider<PushApi>((ref) => ref.watch(muxbusClientProvider));

/// Where notifications stand on this phone.
enum PushStatus {
  /// This device cannot receive pushes (a desktop test run).
  unsupported,

  /// Not turned on here.
  off,

  /// Asking the system or the service.
  working,

  /// Registered: this phone can receive notes.
  on,

  /// The person said no to the system's permission prompt.
  denied,

  /// This build has no push configuration (no token to register).
  notConfigured,

  /// Something failed; [PushState.error] says what.
  failed,
}

class PushState {
  const PushState({
    this.status = PushStatus.off,
    this.deviceEnabled = true,
    this.prefs = const PushPrefs(),
    this.timeZone = 'UTC',
    this.error,
  });

  final PushStatus status;

  /// This phone's own switch (the person can silence one phone).
  final bool deviceEnabled;
  final PushPrefs prefs;

  /// This phone's zone, for new quiet hours.
  final String timeZone;
  final String? error;

  PushState copyWith({
    PushStatus? status,
    bool? deviceEnabled,
    PushPrefs? prefs,
    String? timeZone,
    String? error,
    bool clearError = false,
  }) =>
      PushState(
        status: status ?? this.status,
        deviceEnabled: deviceEnabled ?? this.deviceEnabled,
        prefs: prefs ?? this.prefs,
        timeZone: timeZone ?? this.timeZone,
        error: clearError ? null : (error ?? this.error),
      );
}

const _notReadMessage = 'Could not read your notification settings. Try again when you are online.';

String _why(Object e) {
  if (e is PushNoToken) return 'Could not reach the push service. Check the connection and try again.';
  if (e is DioException) {
    final code = e.response?.statusCode;
    if (code == 404) return 'Notifications are not available yet';
    if (code == 409) return 'This account has too many phones';
    if (code != null) return 'The service answered $code';
    return 'No connection';
  }
  return 'Something went wrong';
}

/// Turns notifications on and off for this phone and keeps the person's
/// controls. Everything the person sees about it is in [PushState].
class PushController extends Notifier<PushState> {
  StreamSubscription<PushToken>? _refreshes;

  /// The take-over in flight, so nothing runs into the middle of it.
  Future<void>? _takingOver;

  /// Whether [PushState.prefs] came from the service. A write replaces the
  /// whole set, so nothing is written until they have been read: otherwise a
  /// failed read would be followed by a write of the defaults over the person's
  /// real settings.
  bool _prefsLoaded = false;

  /// Counts the times what this phone had was forgotten. Work that was started
  /// before the latest one stops after its next answer.
  int _forgotten = 0;

  /// Registrations on their way to the service.
  int _registering = 0;

  PushPlatform get _platform => ref.read(pushPlatformProvider);
  PushKeyStore get _keys => ref.read(pushKeyStoreProvider);
  PushApi get _api => ref.read(pushApiProvider);

  @override
  PushState build() {
    ref.onDispose(() => _refreshes?.cancel());
    return PushState(status: ref.read(pushPlatformProvider).supported ? PushStatus.off : PushStatus.unsupported);
  }

  /// At sign-in and at launch: when this phone was turned on before, register
  /// again (the token may have changed) and read the controls.
  ///
  /// Called each time Settings opens, so a phone that is already on (or being
  /// turned on) is not registered again and its controls do not turn into a
  /// spinner: it only reads the controls again, quietly. A new token is
  /// registered when the system sends one.
  Future<void> load() async {
    if (!_platform.supported) return;
    if (state.status == PushStatus.working) return;
    if (state.status == PushStatus.on) {
      // It may have been blocked in the system's settings since.
      final started = _forgotten;
      final permission = await _platform.permissionNow();
      if (started != _forgotten) return;
      if (permission == PushPermission.denied) {
        state = state.copyWith(status: PushStatus.denied);
        return;
      }
      await _readControls();
      return;
    }
    final started = _forgotten;
    try {
      final facts = await _platform.deviceFacts();
      if (started != _forgotten) return;
      state = state.copyWith(timeZone: facts.timeZone);
      if (!await _keys.isEnabled()) {
        await _takeOver();
        return;
      }
      final permission = await _platform.permissionNow();
      if (started != _forgotten) return;
      // Never asked, as after a reinstall: the switch asks.
      if (permission == PushPermission.notAsked) {
        state = state.copyWith(status: PushStatus.off, clearError: true);
        return;
      }
      // Android hands out a token whether or not a note may be shown.
      if (permission == PushPermission.denied) {
        state = state.copyWith(status: PushStatus.denied, clearError: true);
        return;
      }
      state = state.copyWith(status: PushStatus.working, clearError: true);
      final token = await _platform.token();
      if (started != _forgotten) return;
      if (token == null) {
        // The build has no push configuration, or the system gave no token.
        state = state.copyWith(status: PushStatus.notConfigured);
        return;
      }
      await _register(token, facts);
      if (started != _forgotten) return _dropLateKey();
      _listenForTokens();
      await _readControls();
      if (started != _forgotten) return;
      state = state.copyWith(status: PushStatus.on);
    } catch (e) {
      if (started != _forgotten) return;
      debugPrint('push: load failed: $e');
      state = state.copyWith(status: PushStatus.failed, error: _why(e));
    }
  }

  /// The person turns notifications on for this phone.
  Future<void> enable() async {
    if (!_platform.supported) return;
    state = state.copyWith(status: PushStatus.working, clearError: true);
    final started = _forgotten;
    try {
      final permission = await _platform.requestPermission();
      if (started != _forgotten) return;
      if (permission == PushPermission.denied) {
        state = state.copyWith(status: PushStatus.denied);
        return;
      }
      if (permission == PushPermission.unavailable) {
        state = state.copyWith(status: PushStatus.notConfigured);
        return;
      }
      final token = await _platform.token();
      if (token == null) {
        state = state.copyWith(status: PushStatus.notConfigured);
        return;
      }
      // One left unfinished runs first, so that it cannot remove this registration.
      await _takeOver();
      final facts = await _platform.deviceFacts();
      if (started != _forgotten) return;
      await _register(token, facts);
      if (started != _forgotten) return _dropLateKey();
      await _keys.setTakeOverPending(false);
      await _keys.setEnabled(true);
      if (started != _forgotten) {
        // Forgotten while this was being saved: nothing else would undo it.
        await _noteTakeOver();
        await _forgetLocally();
        return;
      }
      _listenForTokens();
      state = state.copyWith(timeZone: facts.timeZone);
      await _readControls();
      if (started != _forgotten) return;
      state = state.copyWith(status: PushStatus.on);
    } catch (e) {
      if (started != _forgotten) return;
      debugPrint('push: enable failed: $e');
      state = state.copyWith(status: PushStatus.failed, error: _why(e));
    }
  }

  /// The person stops notifications on this phone: the service forgets it and
  /// its history first, then the key goes. When the service cannot be reached
  /// the phone stays on, so nothing is left half done.
  Future<void> disable() async {
    state = state.copyWith(status: PushStatus.working, clearError: true);
    try {
      await _api.deleteDevice(await _keys.deviceId());
    } catch (e) {
      state = state.copyWith(status: PushStatus.failed, error: _why(e));
      return;
    }
    _forget();
    // One still on its way can land after the removal above.
    if (_registering > 0) await _noteTakeOver();
    await _forgetLocally();
  }

  /// At sign-out: asks the service to forget this phone, as long as that takes
  /// no more than a few seconds, then drops the key whatever the answer. When
  /// the service did not answer, the removal is made at a later [load] with a
  /// sign-in; until then the phone receives only the generic line, which it can
  /// no longer open.
  Future<void> forgetForSignOut() async {
    _forget();
    if (!_platform.supported) return;
    // One still on its way can land after the removal below.
    if (_registering > 0) await _noteTakeOver();
    if (!await _keys.isEnabled()) return;
    // So that nothing registers again while the service is being asked.
    state = state.copyWith(status: PushStatus.working);
    try {
      await _api.deleteDevice(await _keys.deviceId()).timeout(const Duration(seconds: 5));
    } catch (e) {
      debugPrint('push: could not unregister at sign-out: $e');
      await _noteTakeOver();
    }
    await _forgetLocally();
    state = state.copyWith(status: PushStatus.off);
  }

  /// The sign-in ended by itself, so the service can't be asked anything. The
  /// notes shown go; this phone stays turned on, and [load] registers it again
  /// at the next sign-in.
  void pauseForEndedSignIn() {
    _forget();
    if (!_platform.supported) return;
    unawaited(_refreshes?.cancel());
    _refreshes = null;
  }

  /// Another account signed in on a phone still turned on for the last one,
  /// whose sign-in ended by itself. The last account's key goes at once, and the
  /// phone is taken over from it; this account's notifications stay off. Waits
  /// no more than a few seconds: what is left is done at a later [load].
  Future<void> forgetForAnotherAccount() async {
    _forget();
    if (!_platform.supported) return;
    try {
      if (await _keys.isEnabled()) await _noteTakeOver();
    } catch (e) {
      debugPrint('push: could not note the take-over: $e');
    }
    await _forgetLocally();
    await _takeOver().timeout(const Duration(seconds: 5), onTimeout: () {});
  }

  /// The first thing every way of forgetting does, on every platform: work in
  /// flight stops, and nothing read for this account stays.
  void _forget() {
    _forgotten++;
    _prefsLoaded = false;
    _clearHistory();
    state = PushState(
      status: _platform.supported ? PushStatus.off : PushStatus.unsupported,
      timeZone: state.timeZone,
    );
  }

  Future<void> _noteTakeOver() async {
    try {
      await _keys.setTakeOverPending(true);
    } catch (e) {
      debugPrint('push: could not note the take-over: $e');
    }
  }

  /// A registration outlived what it was for: the key it made has no use.
  Future<void> _dropLateKey() async {
    if (!await _keys.isEnabled()) await _forgetLocally();
  }

  Future<void> _takeOver() => _takingOver ??= _runTakeOver().whenComplete(() => _takingOver = null);

  /// The service gives a push token to one account, so registering it ends
  /// another account's registration, and removing that again leaves the phone
  /// to nobody. Also finishes a removal that a sign-out could not make. Stays
  /// pending until both are done. Never throws.
  Future<void> _runTakeOver() async {
    try {
      if (!await _keys.isTakeOverPending()) return;
      try {
        final token = await _platform.token();
        if (token == null) return;
        await _register(token, await _platform.deviceFacts());
        await _api.deleteDevice(await _keys.deviceId());
        await _keys.setTakeOverPending(false);
      } finally {
        // The key made to register with has no use after it.
        if (!await _keys.isEnabled()) await _forgetLocally();
      }
    } catch (e) {
      debugPrint('push: could not take this phone over: $e');
    }
  }

  /// After the account was deleted: there is nothing to ask the service.
  Future<void> forgetAfterAccountDeletion() async {
    _forget();
    if (!_platform.supported) return;
    await _forgetLocally();
  }

  Future<void> setDeviceEnabled(bool enabled) async {
    final was = state.deviceEnabled;
    final started = _forgotten;
    state = state.copyWith(deviceEnabled: enabled, clearError: true);
    try {
      await _api.setDeviceEnabled(await _keys.deviceId(), enabled);
    } catch (e) {
      if (started == _forgotten) state = state.copyWith(deviceEnabled: was, error: _why(e));
    }
  }

  /// Replaces the account's controls. Shown at once, put back when it fails.
  Future<void> setPrefs(PushPrefs prefs) async {
    // `prefs` was built from what the screen showed; when that was not the
    // service's, read first and ask the person to try again.
    if (!_prefsLoaded) {
      final asked = _forgotten;
      await _readPrefs();
      if (!_prefsLoaded && asked == _forgotten) state = state.copyWith(error: _notReadMessage);
      return;
    }
    final was = state.prefs;
    final started = _forgotten;
    state = state.copyWith(prefs: prefs, clearError: true);
    try {
      final kept = await _api.putPrefs(prefs);
      if (started == _forgotten) state = state.copyWith(prefs: kept);
    } catch (e) {
      if (started == _forgotten) state = state.copyWith(prefs: was, error: _why(e));
    }
  }

  Future<void> muteAgent(String agentId) async {
    if (!await _ensurePrefs()) return;
    final id = agentId.toLowerCase();
    if (state.prefs.mutedAgents.contains(id)) return;
    await setPrefs(state.prefs.copyWith(mutedAgents: [...state.prefs.mutedAgents, id]..sort()));
  }

  Future<void> unmuteAgent(String agentId) async {
    if (!await _ensurePrefs()) return;
    await setPrefs(
      state.prefs.copyWith(
        mutedAgents: state.prefs.mutedAgents.where((a) => a != agentId.toLowerCase()).toList(),
      ),
    );
  }

  /// True when the shown preferences are the service's, reading them first
  /// when they were not (and saying so when that fails).
  Future<bool> _ensurePrefs() async {
    final asked = _forgotten;
    if (!_prefsLoaded) await _readPrefs();
    if (_prefsLoaded) return true;
    if (asked == _forgotten) state = state.copyWith(error: _notReadMessage);
    return false;
  }

  Future<void> _register(PushToken token, PushDeviceFacts facts) async {
    _registering++;
    try {
      await _sendRegistration(token, facts);
    } finally {
      _registering--;
    }
  }

  Future<void> _sendRegistration(PushToken token, PushDeviceFacts facts) async {
    final identity = await _keys.identity();
    await _api.registerDevice(
      PushRegistration(
        deviceId: identity.deviceId,
        platform: token.platform,
        token: token.token,
        apnsEnv: token.apnsEnv,
        pushPublic: identity.publicPoint,
        // The key replies will be signed with. Phase 1 sends no replies; the
        // same point is kept so the service has a key on file for the phone.
        signPublic: await _signPublic(),
        name: facts.name,
        appVersion: _appVersion,
      ),
    );
  }

  Future<Uint8List> _signPublic() => ref.read(pushSigningKeyProvider).publicKey();

  void _listenForTokens() {
    _refreshes ??= _platform.tokenRefreshes.listen((token) async {
      final started = _forgotten;
      try {
        final facts = await _platform.deviceFacts();
        if (started != _forgotten) return;
        await _register(token, facts);
      } catch (e) {
        debugPrint('push: re-registering after a new token failed: $e');
      }
    });
  }

  Future<void> _readControls() async {
    final started = _forgotten;
    await _readPrefs();
    try {
      final devices = await _api.listDevices();
      final id = await _keys.deviceId();
      if (started != _forgotten) return;
      final mine = devices.where((d) => d.deviceId == id);
      state = state.copyWith(deviceEnabled: mine.isEmpty ? true : mine.first.enabled);
    } catch (e) {
      // This phone's own switch keeps what it had.
      debugPrint('push: reading the phone list failed: $e');
    }
  }

  /// Reads the account's preferences; [_prefsLoaded] says whether it worked.
  Future<void> _readPrefs() async {
    final started = _forgotten;
    try {
      final prefs = await _api.getPrefs();
      if (started != _forgotten) return;
      state = state.copyWith(prefs: prefs);
      _prefsLoaded = true;
    } catch (e) {
      debugPrint('push: reading the preferences failed: $e');
    }
  }

  /// The opened notes are not kept past the phone's own turning off, a
  /// sign-out or the account's deletion: the next person to sign in must not
  /// see them.
  void _clearHistory() => ref.read(historyControllerProvider.notifier).reset();

  Future<void> _forgetLocally() async {
    // Not awaited: stopping the listener has nothing to wait for.
    unawaited(_refreshes?.cancel());
    _refreshes = null;
    _prefsLoaded = false;
    // Each step on its own: a key store that fails must not keep the person
    // signed in, or leave the rest of the cleanup undone.
    for (final step in <Future<void> Function()>[
      _keys.deleteKey,
      () => ref.read(pushSigningKeyProvider).delete(),
      () => _keys.setEnabled(false),
    ]) {
      try {
        await step();
      } catch (e) {
        debugPrint('push: clearing local state failed: $e');
      }
    }
  }
}

final pushControllerProvider = NotifierProvider<PushController, PushState>(PushController.new);

// ── The reply-signing key ────────────────────────────────────────────────────

/// What the key store said about the reply key.
enum _Key { here, none, unknown }

/// The phone's signing key for notifications, in the platform key store (the
/// same one that holds the paired-computer keys). No reply is signed with it in
/// this version; the service keeps its public half.
///
/// One key lasts from the time notifications are turned on until they are
/// turned off: its public half is kept in secure storage, and every
/// registration sends that same one.
class PushSigningKey {
  PushSigningKey(this._keys, this._saved);
  final DeviceKeyStore _keys;
  final SecureStore _saved;
  static const alias = 'push-reply';
  static const _publicName = 'push.reply_pub';

  Future<Uint8List>? _reading;

  /// The public point of this phone's reply key. A new key is made only when
  /// the key store says it holds none, or when it holds one whose public half
  /// was never kept. A phone that is locked, or any other failure, changes
  /// nothing: the kept half is sent, and with none to send this throws.
  Future<Uint8List> publicKey() =>
      _reading ??= _keptOrNew().whenComplete(() => _reading = null);

  Future<Uint8List> _keptOrNew() async {
    // The key store is asked first: once it has signed, the phone is unlocked,
    // so an empty answer from secure storage can be believed.
    final key = await _ask();
    if (key != _Key.none) {
      final held = _point(await _saved.read(_publicName));
      if (held != null) return held;
      if (key == _Key.unknown) {
        throw const DeviceKeyException('the reply key cannot be read now');
      }
    }
    // Forgotten first, so a failure below never leaves the old public half
    // beside a new key.
    await _saved.delete(_publicName);
    final made = await _keys.create(alias);
    await _saved.write(_publicName, base64.encode(made));
    return made;
  }

  /// Whether the key store has the private half. What is signed is not a reply
  /// and the signature is dropped.
  Future<_Key> _ask() async {
    try {
      await _keys.sign(alias, Uint8List.fromList(utf8.encode('amx-key-check')));
      return _Key.here;
    } on DeviceKeyNotFound {
      return _Key.none;
    } catch (_) {
      return _Key.unknown;
    }
  }

  static Uint8List? _point(String? kept) {
    if (kept == null) return null;
    try {
      final bytes = base64.decode(kept);
      return bytes.length == 65 && bytes[0] == 0x04 ? bytes : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> delete() async {
    await _saved.delete(_publicName);
    await _keys.delete(alias);
  }
}

final pushSigningKeyProvider = Provider<PushSigningKey>(
  (ref) => PushSigningKey(
    ref.watch(deviceKeyStoreProvider),
    ref.watch(secureStoreProvider),
  ),
);

// ── The history ──────────────────────────────────────────────────────────────

/// One line of the history: the row, and what could be read from it.
class HistoryEntry {
  const HistoryEntry(this.item, this.note);
  final InboxItem item;

  /// Null when the note could not be opened on this phone.
  final PushNote? note;
}

class HistoryState {
  const HistoryState({
    this.entries = const [],
    this.cursor,
    this.loading = false,
    this.error,
  });

  final List<HistoryEntry> entries;
  final String? cursor;
  final bool loading;
  final String? error;

  bool get hasMore => cursor != null;

  HistoryState copyWith({
    List<HistoryEntry>? entries,
    String? cursor,
    bool clearCursor = false,
    bool? loading,
    String? error,
    bool clearError = false,
  }) =>
      HistoryState(
        entries: entries ?? this.entries,
        cursor: clearCursor ? null : (cursor ?? this.cursor),
        loading: loading ?? this.loading,
        error: clearError ? null : (error ?? this.error),
      );
}

class HistoryController extends Notifier<HistoryState> {
  PushApi get _api => ref.read(pushApiProvider);
  PushKeyStore get _keys => ref.read(pushKeyStoreProvider);

  @override
  HistoryState build() => const HistoryState();

  /// Bumped by [reset]: a page that was still being read when the history was
  /// cleared is dropped instead of filling it again.
  int _epoch = 0;

  /// Notes deleted here: a page asked for before that may still list them.
  final _deleted = <String>{};

  /// Empties the history, and ends any read in progress.
  void reset() {
    _epoch++;
    _deleted.clear();
    state = const HistoryState();
  }

  /// Reads the newest page again. What is shown stays until it arrives.
  Future<void> refresh() async {
    _epoch++;
    state = state.copyWith(loading: true, clearError: true);
    await _page(null, replace: true);
  }

  Future<void> more() async {
    final c = state.cursor;
    if (c == null || state.loading) return;
    state = state.copyWith(loading: true);
    await _page(c, replace: false);
  }

  Future<void> _page(String? before, {required bool replace}) async {
    final epoch = _epoch;
    try {
      final id = await _keys.deviceId();
      final page = await _api.getInbox(id, before: before);
      final identity = await _keys.existingIdentity();
      final entries = <HistoryEntry>[];
      for (final item in page.items) {
        entries.add(HistoryEntry(item, _open(identity, item)));
        // Opening a note is real work: let the screen draw between them.
        await Future<void>.delayed(Duration.zero);
        if (epoch != _epoch) return;
      }
      if (epoch != _epoch) return;
      state = state.copyWith(
        entries: [
          if (!replace) ...state.entries,
          for (final e in entries)
            if (!_deleted.contains(e.item.id)) e,
        ],
        cursor: page.cursor,
        clearCursor: page.cursor == null,
        loading: false,
        clearError: true,
      );
    } catch (e) {
      if (epoch != _epoch) return;
      state = state.copyWith(loading: false, error: _why(e));
    }
  }

  PushNote? _open(PushIdentity? identity, InboxItem item) {
    if (identity == null) return null;
    try {
      final plain = PushSeal.open(
        privateD: identity.privateD,
        publicPoint: identity.publicPoint,
        sealed: item.sealed,
        deviceId: identity.deviceId,
        kind: item.kind,
      );
      return PushNote.fromPlaintext(plain);
    } catch (_) {
      return null;
    }
  }

  Future<void> delete(String id) async {
    try {
      await _api.deleteInboxItem(await _keys.deviceId(), id);
      _deleted.add(id);
      state = state.copyWith(entries: state.entries.where((e) => e.item.id != id).toList());
    } catch (e) {
      state = state.copyWith(error: _why(e));
    }
  }

  Future<void> clear() async {
    try {
      await _api.clearInbox(await _keys.deviceId());
      reset();
    } catch (e) {
      state = state.copyWith(error: _why(e));
    }
  }
}

final historyControllerProvider = NotifierProvider<HistoryController, HistoryState>(HistoryController.new);
