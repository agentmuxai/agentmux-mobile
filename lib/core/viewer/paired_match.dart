import '../discovery/host_tree.dart';
import 'paired_host.dart';

/// Which of [paired] is [channel]'s pairing, and where its viewer listener
/// is now (`SPEC_AGENT_STATUS_AND_LIVE_PANE_FEED_2026_10_07.md` 13.4).
///
/// Matched by install id when both sides know it, else by hostname and
/// channel name. A cloud-only channel is never matched: it has no LAN
/// endpoint, and its agents keep the cloud screen. [used] holds pairings
/// already given to another channel; each pairing belongs to one channel.
/// [atSaved] holds pairings that last answered at their saved address rather
/// than at discovery's: those are reached there. [nameIsShared] says another
/// computer has this hostname and channel name too: a pairing that names no
/// install then matches only the one at its address.
PairingMatch? matchPairing(
  ChannelNode channel,
  List<PairedHost> paired, {
  Set<String> used = const {},
  Set<String> atSaved = const {},
  bool nameIsShared = false,
}) {
  if (channel.cloudOnly || paired.isEmpty) return null;
  final via = channel.via;
  // A channel only a sibling reported carries the sibling's instance in
  // [ChannelNode.via]: same machine, so the same address, but that
  // instance's install id and viewer port are the sibling's, not this
  // channel's.
  final own = channelLabel(via) == channel.name;
  final installId = own ? via.installId : null;
  final candidates = [
    for (final p in paired)
      if (!used.contains(p.id)) p,
  ];

  PairedHost? hit;
  if (installId != null) {
    for (final p in candidates) {
      if (p.installId == installId) {
        hit = p;
        break;
      }
    }
  }
  if (hit == null) {
    final hostname = via.hostname.toLowerCase();
    for (final p in candidates) {
      // Two known, different install ids are two installs, whatever the
      // names say.
      if (installId != null && p.installId != null) continue;
      if (nameIsShared && p.installId == null && p.host != via.address) continue;
      if (p.channel != null &&
          p.channel == channel.name &&
          hostname.isNotEmpty &&
          p.hostname.toLowerCase() == hostname) {
        hit = p;
        break;
      }
    }
  }
  if (hit == null) return null;
  if (atSaved.contains(hit.id)) {
    return PairingMatch(paired: hit, host: hit.host, port: hit.port);
  }
  return PairingMatch(
    paired: hit,
    host: via.address.isNotEmpty ? via.address : hit.host,
    port: own ? (via.viewerPort ?? hit.port) : hit.port,
  );
}

/// The pairing a fleet session sends its viewer token from: the one for the
/// install (install id) the session reads, else the same hostname and
/// channel name. The same rules as [matchPairing], on what the session
/// knows about its endpoint; two known, different install ids are two
/// installs whatever the names say.
PairedHost? pairedHostFor({
  required String? installId,
  required String hostname,
  required String? channel,
  required List<PairedHost> paired,
  bool nameIsShared = false,
  String address = '',
}) {
  if (paired.isEmpty) return null;
  if (installId != null) {
    for (final p in paired) {
      if (p.installId == installId) return p;
    }
  }
  final name = hostname.toLowerCase();
  if (name.isEmpty || channel == null) return null;
  for (final p in paired) {
    if (installId != null && p.installId != null) continue;
    if (nameIsShared && p.installId == null && p.host != address) continue;
    if (p.channel == channel && p.hostname.toLowerCase() == name) return p;
  }
  return null;
}

/// [hosts] with each channel's pairing filled in.
///
/// A channel read from a pairing ([ChannelNode.pairedId], a paired computer
/// discovery has not found) carries that pairing, at its stored address;
/// every other channel is matched by [matchPairing].
List<HostNode> applyPairings(
  List<HostNode> hosts,
  List<PairedHost> paired, {
  Set<String> atSaved = const {},
}) {
  if (paired.isEmpty) return hosts;
  final byId = {for (final p in paired) p.id: p};
  final used = <String>{
    for (final h in hosts)
      for (final c in h.channels)
        if (c.pairedId != null && byId.containsKey(c.pairedId)) c.pairedId!,
  };
  ChannelNode pair(ChannelNode c, List<ChannelNode> onHost) {
    final own = byId[c.pairedId];
    if (own != null) {
      return c.withPairing(
        PairingMatch(paired: own, host: own.host, port: own.port),
      );
    }
    // Read from a pairing since removed: it is no other pairing's.
    if (c.pairedId != null) return c;
    final m = matchPairing(
      c,
      paired,
      used: used,
      atSaved: atSaved,
      nameIsShared: onHost
              .where((o) => !o.cloudOnly && o.pairedId == null && o.name == c.name)
              .length >
          1,
    );
    if (m == null) return c;
    used.add(m.paired.id);
    return c.withPairing(m);
  }

  return [
    for (final h in hosts)
      h.withChannels([for (final c in h.channels) pair(c, h.channels)]),
  ];
}

/// Where [opened]'s computer is now, for a screen that stays open: the address
/// saved since it opened, when discovery has found the computer somewhere
/// else, and otherwise the one it was opened with.
PairingMatch atSavedAddress(PairingMatch opened, List<PairedHost> saved) {
  for (final h in saved) {
    if (h.id != opened.paired.id) continue;
    if (h.host == opened.paired.host && h.port == opened.paired.port) break;
    return PairingMatch(paired: opened.paired, host: h.host, port: h.port);
  }
  return opened;
}
