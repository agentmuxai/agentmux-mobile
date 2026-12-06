import 'push_models.dart';

/// What the app asks the relay about notifications. The relay client
/// implements it; tests use a fake.
abstract class PushApi {
  /// Registers this phone, or refreshes its token and keys.
  Future<void> registerDevice(PushRegistration registration);

  /// Removes this phone and its history. Removing one that is gone is fine.
  Future<void> deleteDevice(String deviceId);

  /// Turns notifications on or off for this one phone.
  Future<void> setDeviceEnabled(String deviceId, bool enabled);

  /// The person's phones.
  Future<List<PushDeviceInfo>> listDevices();

  Future<PushPrefs> getPrefs();

  Future<PushPrefs> putPrefs(PushPrefs prefs);

  /// This phone's history, newest first.
  Future<InboxPage> getInbox(String deviceId, {String? before, int limit = 30});

  Future<void> deleteInboxItem(String deviceId, String id);

  /// Deletes this phone's whole history; returns how many were removed.
  Future<int> clearInbox(String deviceId);
}
