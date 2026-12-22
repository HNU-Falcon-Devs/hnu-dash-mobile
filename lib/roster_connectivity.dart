import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'offline_roster_metadata.dart';

/// Shared Android default-network validation events; no periodic probes.
/// A validated network is only a trigger, never proof of Backend authority.
final Stream<bool> rosterConnectivity = Platform.isAndroid
    ? const EventChannel('dev.hnudash.mobile/roster_connectivity')
          .receiveBroadcastStream()
          .where((value) => value is bool)
          .cast<bool>()
          .distinct()
    : const Stream<bool>.empty();

/// One in-flight read and at most one follow-up restoration while it drains.
/// A confirmed denial or completed download never triggers an automatic retry.
class RosterReconnectRevalidator {
  bool _running = false;
  Future<RosterDownloadOutcome> Function()? _queued;

  Future<void> trigger(Future<RosterDownloadOutcome> Function() action) async {
    if (_running) {
      _queued = action;
      return;
    }
    _running = true;
    try {
      final outcome = await action();
      final queued = _queued;
      _queued = null;
      if (outcome == RosterDownloadOutcome.transportOrInterrupted &&
          queued != null) {
        await queued();
      }
    } catch (_) {
      // Optional metadata must never fail or interrupt capture.
    } finally {
      _queued = null;
      _running = false;
    }
  }

  void cancelQueued() => _queued = null;
}
