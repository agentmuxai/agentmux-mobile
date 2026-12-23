import 'dart:async';
import 'dart:convert';

import 'package:agentmux_mobile/core/push/push_api.dart';
import 'package:agentmux_mobile/core/push/push_models.dart';
import 'package:agentmux_mobile/core/push/push_platform.dart';
import 'package:agentmux_mobile/core/push/push_seal.dart';
import 'package:dio/dio.dart';

import '../viewer/viewer_fakes.dart';

/// The vector's device id and keys (the private scalar is 1): a phone whose
/// identity opens the note sealed in `push_seal_test.dart`.
const vectorDeviceId = '11111111-aaaa-bbbb-cccc-222222222222';
const vectorPublicB64 =
    'BGsX0fLhLEJH+Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT+NC4v4af5uO5+tKfA+eFivOM1drMV7Oy7ZAaDe/UfU=';

const vectorBlob = {
  'v': 1,
  'epk':
      'BHzyexiNA09-ilI4AwS1GsPAiWnid_IbNaYLSPxHZpl4B3dVENuO0EApPZrGn3Qw27p9reY86YIpngS3nSJ4c9E',
  'nonce': 'AAECAwQFBgcICQoL',
  'ct':
      'AZSCr8_2S3P9s4pX06HOTnq5Hl1ODTIF8Dy-UdOrPnW3UHcI3uqe9Chb4vYGwT08xMb4_gTWu2fxIgIb1VHVB8LaZygidxsDPZ5rb59OlKs1hi6exagwNoCHqXFBtXvQ32qRUhbZyX0h_aBntSrZ7SOmpG1_s80HGIJuxio6qzbWjkqK7zvXk5XOU0CZ03Mj_i5skIKIGJJPjkFPWRJDwZbCLE18x8ggadtO_KP3KSy3UVvRiX2X0EItOtCqcq0WHs3a_s-7OdqwnsnZpDyE3ZIqXceuGxuof_eHwoW3d4-p7iQOivnfGTqLdBgtFaJwr3GvhYbnAGhM8xeIk1p6Ozak89ZOUBarcik42QigNVk',
};

/// Puts the vector's identity (id and key) in [store], as if this phone had
/// turned notifications on before.
void seedVectorIdentity(InMemorySecureStore store, {bool enabled = true}) {
  store.values['push.device_id'] = vectorDeviceId;
  final d = base64.encode(List<int>.filled(31, 0) + [1]);
  store.values['push.key'] = jsonEncode({'d': d, 'p': vectorPublicB64});
  if (enabled) store.values['push.enabled'] = '1';
}

InboxItem inboxItem(String id, int at, {PushItemState state = PushItemState.sent, String? reason, bool vector = true}) =>
    InboxItem(
      id: id,
      at: DateTime.fromMillisecondsSinceEpoch(at),
      agentId: 'loap',
      from: 'loap@narko',
      kind: 'info',
      priority: 'normal',
      state: state,
      heldReason: reason,
      sealed: SealedBlob.fromJson(vector ? vectorBlob : {...vectorBlob, 'nonce': 'AAAAAAAAAAAAAAAA'}),
    );

/// Records every call, in order, and answers from what it was given.
class FakePushApi implements PushApi {
  final log = <String>[];
  final registrations = <PushRegistration>[];

  /// The body of every write of the preferences, as sent.
  final puts = <Map<String, dynamic>>[];
  var prefs = const PushPrefs();
  var devices = <PushDeviceInfo>[];
  var inbox = <InboxItem>[];
  Object? failWith;
  Object? failRegisterWith;
  Object? failGetPrefsWith;
  Completer<void>? holdDelete;
  Completer<void>? holdRegister;
  Completer<void>? holdGetPrefs;
  Completer<void>? holdDeviceEnabled;
  Completer<void>? holdInbox;

  void _maybeFail() {
    final e = failWith;
    if (e != null) throw e;
  }

  @override
  Future<void> registerDevice(PushRegistration registration) async {
    log.add('register');
    final e = failRegisterWith;
    if (e != null) throw e;
    await holdRegister?.future;
    registrations.add(registration);
  }

  @override
  Future<void> deleteDevice(String deviceId) async {
    log.add('delete-device $deviceId');
    _maybeFail();
    await holdDelete?.future;
  }

  @override
  Future<void> setDeviceEnabled(String deviceId, bool enabled) async {
    log.add('device-enabled $enabled');
    await holdDeviceEnabled?.future;
    _maybeFail();
  }

  @override
  Future<List<PushDeviceInfo>> listDevices() async {
    log.add('devices');
    return devices;
  }

  @override
  Future<PushPrefs> getPrefs() async {
    log.add('get-prefs');
    final e = failGetPrefsWith;
    if (e != null) throw e;
    await holdGetPrefs?.future;
    return prefs;
  }

  @override
  Future<PushPrefs> putPrefs(PushPrefs p) async {
    log.add('put-prefs');
    _maybeFail();
    puts.add(p.toJson());
    return prefs = p;
  }

  @override
  Future<InboxPage> getInbox(String deviceId, {String? before, int limit = 30}) async {
    log.add('inbox ${before ?? 'first'}');
    _maybeFail();
    // Pages of two, newest first, the cursor being the last id.
    final start = before == null ? 0 : inbox.indexWhere((i) => i.id == before) + 1;
    final page = inbox.skip(start).take(2).toList();
    final more = start + page.length < inbox.length;
    final answer = InboxPage(page, more ? page.last.id : null);
    await holdInbox?.future;
    return answer;
  }

  @override
  Future<void> deleteInboxItem(String deviceId, String id) async {
    log.add('delete-item $id');
    _maybeFail();
    inbox = inbox.where((i) => i.id != id).toList();
  }

  @override
  Future<int> clearInbox(String deviceId) async {
    log.add('clear');
    _maybeFail();
    final n = inbox.length;
    inbox = [];
    return n;
  }
}

class FakePushPlatform implements PushPlatform {
  FakePushPlatform({this.supported = true});

  @override
  final bool supported;
  PushPermission permission = PushPermission.granted;
  PushToken? current = const PushToken(platform: 'ios', token: 'aa11', apnsEnv: 'sandbox');
  final refreshes = StreamController<PushToken>.broadcast();
  final taps = StreamController<void>.broadcast();
  var permissionAsks = 0;
  var launchOpen = false;
  Completer<void>? holdFacts;

  @override
  Future<PushPermission> requestPermission() async {
    permissionAsks++;
    return permission;
  }

  @override
  Future<PushPermission> permissionNow() async => permission;

  /// Thrown by [token] when set.
  Object? tokenFailure;

  @override
  Future<PushToken?> token() async {
    final failure = tokenFailure;
    if (failure != null) throw failure;
    return current;
  }

  @override
  Stream<PushToken> get tokenRefreshes => refreshes.stream;

  @override
  Stream<void> get opened => taps.stream;

  @override
  Future<bool> takeLaunchOpen() async => launchOpen;

  @override
  Future<PushDeviceFacts> deviceFacts() async {
    await holdFacts?.future;
    return const PushDeviceFacts(name: "Asaf's iPhone", timeZone: 'America/Los_Angeles');
  }
}

DioException offline() => DioException.connectionError(
      requestOptions: RequestOptions(path: '/push'),
      reason: 'offline',
    );
