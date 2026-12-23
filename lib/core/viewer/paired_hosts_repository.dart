import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../logging/app_logger.dart';
import 'device_key_store.dart';
import 'paired_host.dart';
import 'secure_store.dart';

/// Reads and writes the paired hosts, as one JSON list in secure storage
/// (the token is a bearer secret; nothing here goes anywhere else).
class PairedHostsRepository {
  PairedHostsRepository(this._store);

  final SecureStore _store;

  static const storageKey = 'viewer_paired_hosts_v1';

  /// A record that does not parse is dropped (its host only needs pairing
  /// again); a store that does not parse at all reads as empty.
  Future<List<PairedHost>> load() async {
    final raw = await _store.read(storageKey);
    if (raw == null || raw.isEmpty) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const [];
    }
    if (decoded is! List) return const [];
    final hosts = <PairedHost>[];
    for (final record in decoded) {
      // One bad record must not take the others with it: a load that
      // fails reads as empty, and the next save would then overwrite them.
      try {
        final host = PairedHost.fromJson(record);
        if (host != null) hosts.add(host);
      } on Object {
        continue;
      }
    }
    return hosts;
  }

  Future<void> save(List<PairedHost> hosts) async {
    if (hosts.isEmpty) {
      await _store.delete(storageKey);
      return;
    }
    await _store.write(
      storageKey,
      jsonEncode([for (final h in hosts) h.toJson()]),
    );
  }
}

/// The stored pairings could not be read, so nothing was written over them.
class PairingsUnreadable implements Exception {
  const PairingsUnreadable();
}

/// The pairing holds until the app is closed: it could not be written down.
class PairingNotSaved implements Exception {
  const PairingNotSaved();
}

/// The platform keystore; overridden in tests.
final secureStoreProvider = Provider<SecureStore>((_) => FlutterSecureStore());

final pairedHostsRepositoryProvider = Provider<PairedHostsRepository>(
  (ref) => PairedHostsRepository(ref.watch(secureStoreProvider)),
);

final pairedHostsProvider =
    NotifierProvider<PairedHostsNotifier, List<PairedHost>>(
  PairedHostsNotifier.new,
);

/// The paired hosts, loaded from secure storage at start and written back on
/// every change. Empty until the first load finishes ([ready]).
class PairedHostsNotifier extends Notifier<List<PairedHost>> {
  /// Completes once the stored list has been read (or failed to be).
  late Future<void> ready;

  /// The stored list could not be read. Nothing is written until it has been:
  /// a save would replace it with only what this run knows.
  bool _unread = false;
  Future<void>? _rereading;

  /// Writes run one after another, in the order the changes were made.
  Future<void> _writes = Future.value();

  PairedHostsRepository get _repo => ref.read(pairedHostsRepositoryProvider);

  @override
  List<PairedHost> build() {
    ready = _load();
    return const [];
  }

  Future<void> _load() async {
    try {
      final hosts = await _repo.load();
      _unread = false;
      if (hosts.isNotEmpty) state = hosts;
    } catch (e, st) {
      // No keystore (a unit test without a binding) or one not ready yet: no
      // pairings show until it can be read.
      _unread = true;
      AppLogger.log('Could not read paired hosts',
          name: 'PairedHosts', error: e, stackTrace: st);
    }
  }

  /// Reads the stored list again if it couldn't be read before, e.g. when the
  /// app comes back: a key store can be unready at start.
  Future<void> rereadIfUnread() async {
    await ready;
    if (_unread) await (_rereading ??= _load().whenComplete(() => _rereading = null));
  }

  /// Removes the stored list without reading it, for a list that never reads.
  /// Throws when it can't be removed.
  Future<void> forgetAll() async {
    await ready;
    await _writes;
    await _repo.save(const []);
    _unread = false;
    state = const [];
  }

  /// Stores [host], replacing any earlier pairing with the same channel of
  /// the same install. Throws [PairingsUnreadable] or [PairingNotSaved].
  Future<void> add(PairedHost host) async {
    final replaced = <String>[];
    final saved = await _mutate((list) {
      replaced.addAll([for (final h in list) if (h.sameTarget(host) && h.id != host.id) h.id]);
      return [
        for (final h in list)
          if (!h.sameTarget(host)) h,
        host,
      ];
    });
    if (saved == null) throw const PairingsUnreadable();
    if (!saved) throw const PairingNotSaved();
    // The pairings this one replaces had keys of their own. Not before the
    // save: the stored list names them until then.
    replaced.forEach(_deleteKey);
  }

  /// Unpair: forgets the record on this device. (The grant on the computer
  /// stays until revoked there.)
  Future<void> remove(String id) => _mutate((list) {
        _deleteKey(id);
        return [for (final h in list) if (h.id != id) h];
      });

  /// Removes the pairing's device key; the key store's failure is only logged.
  void _deleteKey(String id) {
    unawaited(ref.read(deviceKeyStoreProvider).delete(deviceKeyAlias(id)).catchError((Object e) {
      AppLogger.log('Could not remove a device key: ${e.runtimeType}', name: 'PairedHosts');
    }));
  }

  /// The computer refused the token.
  Future<void> markInvalid(String id) => _mutate((list) => [
        for (final h in list) h.id == id ? h.copyWith(invalid: true) : h,
      ]);

  /// Discovery found the viewer listener somewhere else.
  Future<void> updateEndpoint(String id, String host, int port) =>
      _mutate((list) => [
            for (final h in list)
              h.id == id ? h.copyWith(host: host, port: port) : h,
          ]);

  /// Whether the change was written; null when it was not made at all, the
  /// stored list being still unreadable.
  Future<bool?> _mutate(
    List<PairedHost> Function(List<PairedHost>) change,
  ) async {
    await rereadIfUnread();
    if (_unread) return null;
    final next = List<PairedHost>.unmodifiable(change(state));
    state = next;
    // A failed write is logged, not thrown: the change already holds for
    // this session, and the next change writes the whole list again.
    var saved = true;
    _writes = _writes
        .then((_) => _repo.save(next))
        .catchError((Object e, StackTrace st) {
      saved = false;
      AppLogger.log('Could not save paired hosts',
          name: 'PairedHosts', error: e, stackTrace: st);
    });
    await _writes;
    return saved;
  }
}
