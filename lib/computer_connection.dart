import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'profile.dart';

typedef ComputerRoute = ({String host, int port, bool local});

Future<List<LanEndpoint>?> discoverComputer(HostProfile profile) async {
  if (!Platform.isAndroid) return [];
  try {
    final found = await const MethodChannel('worldlinebox/local-computers')
        .invokeListMethod<dynamic>('find', profile.discoveryName)
        .timeout(const Duration(seconds: 3));
    if (found == null) return null; // No active LAN.
    return [
      for (final item in found.whereType<Map>())
        if (validLanHost(item['host']) && validPort(item['port']))
          (host: item['host'] as String, port: item['port'] as int),
    ];
  } on Exception {
    return []; // Cached addresses and the public route can still work.
  }
}

Future<T> connectComputer<T>(
  HostProfile profile,
  Future<T> Function(ComputerRoute) dial, {
  bool localOnly = false,
  Future<List<LanEndpoint>?> Function(HostProfile) discover = discoverComputer,
  Future<String?> Function()? recover,
  Future<void> Function(T)? discard,
  Duration localLead = const Duration(milliseconds: 800),
}) async {
  final found = await discover(profile);
  final endpoints =
      (found == null
              ? const <LanEndpoint>[]
              : {...found, ...profile.localRoutes})
          .take(8)
          .iterator;
  final winner = Completer<T>();
  final startRemote = Completer<void>();
  final timer = Timer(localLead, startRemote.complete);
  Object? lastError;
  Future<void> attempt(ComputerRoute route) async {
    if (winner.isCompleted) return;
    try {
      final result = await dial(route);
      if (winner.isCompleted) {
        await discard?.call(result);
      } else {
        winner.complete(result);
      }
    } catch (error) {
      lastError = error;
    }
  }

  // Two bounded LAN lanes share the iterator. An obsolete adapter must not
  // delay a reachable public route by eight successive connection timeouts.
  Future<void> nearby() async {
    while (!winner.isCompleted && endpoints.moveNext()) {
      final address = endpoints.current;
      await attempt((host: address.host, port: address.port, local: true));
    }
  }

  Future<void> away() async {
    if (localOnly) return;
    await startRemote.future;
    if (winner.isCompleted) return;
    final saved = profile.remoteHost;
    final cached = saved == null
        ? Future<void>.value()
        : attempt((host: saved, port: 443, local: false));
    if (recover == null) return cached;
    // DNS for an expired tunnel can stall. Give the cached address a head
    // start, then look it up in parallel, keeping a slow working route alive.
    await cached.timeout(const Duration(seconds: 2), onTimeout: () {});
    if (winner.isCompleted) return;
    try {
      final fresh = await recover();
      if (validRemoteHost(fresh) && fresh != saved) {
        await attempt((host: fresh!, port: 443, local: false));
      }
    } catch (error) {
      lastError ??= error;
    }
    await cached;
  }

  void releaseRemote() {
    timer.cancel();
    if (!startRemote.isCompleted) startRemote.complete();
  }

  final lanes = Future.wait([nearby(), nearby()]).whenComplete(releaseRemote);
  unawaited(
    Future.wait<void>([lanes, away()]).then((_) {
      if (!winner.isCompleted) {
        winner.completeError(
          lastError ??
              const SocketException(
                'No available connection to the paired computer',
              ),
        );
      }
    }),
  );
  return winner.future.whenComplete(releaseRemote);
}
