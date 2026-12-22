import '../fleet/fleet_snapshot.dart';
import '../fleet/fleet_transport.dart';
import 'paired_host_source.dart';
import 'pinned_tls.dart';
import 'viewer_client.dart';

/// [FleetTransport] for a paired computer found on the local network: its
/// agents' names and states are read over the encrypted, pinned connection
/// (`GET /agentmux/viewer/hello` and `/agentmux/viewer/agents`), at the
/// session's polling intervals.
class PairedFleetTransport implements FleetTransport {
  PairedFleetTransport(this._read);

  /// One read of the computer. Throws [ViewerUnauthorized] on a 401.
  final Future<PairedSnapshot> Function() _read;

  @override
  Stream<FleetSnapshot?> events({String? lastEventId}) =>
      Stream.error(const FleetFeedUnsupported('paired'));

  @override
  Future<FleetPoll> poll({String? etag}) async =>
      throw const FleetFeedUnsupported('paired');

  @override
  Future<LegacyFleetInfo> legacy() async {
    final PairedSnapshot snapshot;
    try {
      snapshot = await _read();
    } on ViewerUnauthorized {
      throw const FleetPairingRefused();
    } on ViewerStopped {
      throw const FleetViewingStopped();
    } catch (e) {
      if (isCertificateRefusal(e)) throw const FleetCertificateChanged();
      rethrow;
    }
    // Hostname and channel stay as discovery has them: they are what ties the
    // channel to its pairing.
    return (
      hostname: '',
      version: snapshot.hello.version ?? 'unknown',
      channel: null,
      agents: snapshot.agents,
    );
  }
}
