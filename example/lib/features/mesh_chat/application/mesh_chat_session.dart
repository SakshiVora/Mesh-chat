import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart';
import 'package:geolocator/geolocator.dart';

import '../data/chat_archive.dart';
import '../data/chat_profile.dart';
import 'nearby_history_sync.dart';
import 'mesh_distances.dart';

/// Owns the local profile, mesh connection, and conversation data for the chat page.
class MeshChatSession extends ChangeNotifier {
  MeshChatSession() {
    _subscriptions
      ..add(_mesh.onMessage.listen(_receive))
      ..add(
        _mesh.onNeighborDiscovered.listen((_) {
          if (!_disposed) unawaited(_announce(repeatIfBusy: true));
        }),
      )
      ..add(
        _mesh.onNodeChanged.listen((node) {
          if (!_disposed) _update(() => _peers[node.id] = node.name);
        }),
      )
      ..add(
        _mesh.onActiveTransportsChanged.listen((transports) {
          if (_disposed) return;
          notifyListeners();
          if (transports.isNotEmpty) unawaited(_announce());
        }),
      )
      ..add(
        MeshNetwork.radioState.listen((radio) {
          if (_disposed) return;
          _update(() => _radio = radio);
          if (radio == RadioState.on) unawaited(_ensureJoined());
        }),
      );
    unawaited(_initialize());
  }

  // Public demo key shared by all installs. Use an out-of-band team key in
  // an app that carries sensitive messages.
  static final _demoKey = List<int>.generate(32, (i) => i * 37 % 256);

  final _mesh = MeshNetwork(
    config: MeshConfig(
      serviceName: 'mesh-demo',
      networkKey: _demoKey,
      bleContinuousDiscovery: true,
      strategy: TransportStrategy.maxPerformance,
    ),
  );
  final _archive = ChatArchive();
  final distances = MeshDistances();
  bool sharingLocation = false;
  String? locationError;
  final _profiles = ChatProfileStore();
  late final _historySync = NearbyHistorySync(_mesh);
  bool _disposed = false;
  final _messages = <String, MeshMessage>{};
  final _peers = <String, String>{};
  final _unreadPeers = <String>{};
  final _subscriptions = <StreamSubscription<Object?>>[];
  Timer? _heartbeat;
  RadioState? _radio;
  String? _userId;
  String? _displayName;
  String? _peerId;
  String? _error;
  bool _busy = false;
  bool _loadingHistory = false;
  bool _historyReady = false;
  bool _clearingNearby = false;
  int? _nearbyCutoff;
  bool _announcing = false;
  bool _announceAgain = false;
  bool _permissionDenied = false;

  String? get displayName => _displayName;
  String? get userId => _userId;
  String? get peerId => _peerId;
  String? get error => _error;
  bool get busy => _busy;
  bool get canClearNearby => _historyReady && !_clearingNearby;

  Future<bool> clearNearby() async {
    if (!canClearNearby) return false;
    _update(() => _clearingNearby = true);
    try {
      final cutoff = await _archive.clearNearby(DateTime.now());
      if (_disposed) return false;
      _update(() {
        _nearbyCutoff = cutoff;
        _messages.removeWhere(
          (_, message) => ChatArchive.isCleared(message, cutoff),
        );
        _error = null;
      });
      return true;
    } catch (_) {
      if (!_disposed) reportError('Could not clear Nearby Chat.');
      return false;
    } finally {
      if (!_disposed) _update(() => _clearingNearby = false);
    }
  }

  bool get isRunning => _mesh.isRunning;
  bool get hasActiveTransport => _mesh.activeTransports.isNotEmpty;
  int get meshPeerCount => _mesh.meshPeerCount;

  List<({MeshNode node, int? relayCount, int? rssi})> get meshPeers =>
      _mesh.meshPeers..sort((a, b) {
        final byName = a.node.name.toLowerCase().compareTo(
          b.node.name.toLowerCase(),
        );
        return byName == 0 ? a.node.id.compareTo(b.node.id) : byName;
      });
  bool get permissionDenied => _permissionDenied;
  bool get hasUnreadPeers => _unreadPeers.isNotEmpty;
  bool isUnread(String peer) => _unreadPeers.contains(peer);
  String? peerName(String? peer) => _peers[peer];

  List<MapEntry<String, String>> get peers =>
      _peers.entries.where((peer) => peer.key != _userId).toList()
        ..sort((a, b) => a.value.compareTo(b.value));

  List<MeshMessage> get conversationMessages =>
      _messages.values.where(_inConversation).toList()..sort((a, b) {
        final byTime = b.createdAt.compareTo(a.createdAt);
        return byTime == 0 ? b.id.compareTo(a.id) : byTime;
      });

  void selectConversation(String? peer) {
    _peerId = peer;
    _unreadPeers.remove(peer);
    reportError(null);
  }

  bool fitsMessage(String text) =>
      utf8.encode(jsonEncode(text)).length + 1024 <=
      _mesh.config.maxPayloadBytes;

  Future<MeshMessage> sendText(String text, {String? targetId}) =>
      _mesh.sendText(text, targetId: targetId, waitForTransport: false);

  void reportError(String? error) => _update(() => _error = error);

  void retryPermission() {
    _update(() => _permissionDenied = false);
    unawaited(_ensureJoined());
  }

  void _mergeHistory(List<MeshMessage> messages) {
    if (_disposed) return;
    final added = messages.where(_remember).toList();
    if (added.isEmpty) return;
    notifyListeners();
    unawaited(_saveHistory(added));
  }

  Future<void> _initialize() async {
    await _loadHistory();
    if (!_disposed) await _ensureJoined();
  }

  Future<void> _loadHistory() async {
    if (_loadingHistory) return;
    _loadingHistory = true;
    try {
      final profile = await _profiles.load();
      if (_disposed) return;
      _update(() {
        _userId = profile.id;
        _displayName = profile.name;
      });
      final history = await _mesh.getMessages(
        limit: 1000,
        types: [MessageType.text],
      );
      final archived = await _archive.load();
      final nodes = await _mesh.getNodes();
      if (_disposed) return;
      final migrated = <MeshMessage>[];
      _update(() {
        _error = null;
        for (final node in nodes) {
          _peers.putIfAbsent(node.id, () => node.name);
        }
        _nearbyCutoff = archived.cutoff;
        _historyReady = true;
        for (final message in archived.messages) {
          _remember(message);
        }
        for (final message in history.reversed) {
          if (_remember(message)) migrated.add(message);
        }
      });
      if (migrated.isNotEmpty) await _archive.save(migrated);
    } catch (_) {
      if (_disposed) return;
      _update(() => _error = 'Could not load local chat data.');
    } finally {
      _loadingHistory = false;
    }
  }

  void _receive(MeshMessage message) {
    if (_disposed) return;
    switch (message.type) {
      case MessageType.presence:
        if (message.senderId != _userId && message.hopCount == 0) {
          unawaited(
            _historySync.request(
              message.senderId,
              _messages.values,
              after: _nearbyCutoff,
            ),
          );
        }
      case MessageType.command:
        if (message.senderId != _userId && message.targetId == _userId) {
          unawaited(
            _historySync.handle(message, _messages.values, _mergeHistory),
          );
        }
      case MessageType.sharedPosition:
        distances.update(message, DateTime.now());
        notifyListeners();
      case MessageType.text:
        if (_remember(message)) {
          _update(() {
            if (message.targetId == _userId && message.senderId != _peerId) {
              _unreadPeers.add(message.senderId);
            }
          });
          unawaited(_saveHistory([message]));
        }
      default:
        break;
    }
  }

  Future<void> shareLocation() async {
    if (sharingLocation || !_mesh.isRunning) return;
    _update(() {
      sharingLocation = true;
      locationError = null;
    });
    try {
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (_disposed) return;
      if (permission != LocationPermission.always &&
          permission != LocationPermission.whileInUse) {
        _update(
          () => locationError =
              'Allow location access in Settings to share your position.',
        );
        return;
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 15),
        ),
      );
      if (_disposed) return;
      await _mesh.sharePosition(
        latitude: position.latitude,
        longitude: position.longitude,
        accuracyMeters: position.accuracy,
      );
    } catch (_) {
      if (!_disposed) {
        _update(
          () => locationError =
              'Could not share your location. Check that Location Services is on.',
        );
      }
    } finally {
      if (!_disposed) _update(() => sharingLocation = false);
    }
  }

  Future<void> _saveHistory(List<MeshMessage> messages) async {
    try {
      await _archive.save(messages);
    } catch (_) {
      if (!_disposed) _update(() => _error = 'Could not save chat history.');
    }
  }

  bool _remember(MeshMessage message) {
    final mine = message.senderId == _userId;
    if (ChatArchive.isCleared(message, _nearbyCutoff) ||
        (!message.isBroadcast && !mine && message.targetId != _userId) ||
        _messages.containsKey(message.id)) {
      return false;
    }
    _messages[message.id] = message;
    if (!mine) _peers.putIfAbsent(message.senderId, () => message.senderName);
    final target = message.targetId;
    if (mine && target != null) {
      _peers.putIfAbsent(
        target,
        () => 'Peer ${target.substring(0, min(6, target.length))}',
      );
    }
    return true;
  }

  void resumeDiscovery() {
    if (_mesh.isRunning) {
      _mesh.refreshDiscovery();
      unawaited(_announce());
    } else {
      unawaited(_ensureJoined());
    }
  }

  Future<void> _ensureJoined() async {
    final userId = _userId;
    final name = _displayName;
    if (_disposed ||
        _busy ||
        _loadingHistory ||
        _permissionDenied ||
        _mesh.isRunning ||
        userId == null ||
        name == null) {
      return;
    }
    _update(() => _busy = true);
    try {
      if (!await MeshNetwork.requestPermissions()) {
        if (!_disposed) _update(() => _permissionDenied = true);
        return;
      }
      if (_disposed) return;
      await _mesh.start(userId: userId, userName: name);
      if (_disposed) return;
      _heartbeat = Timer.periodic(const Duration(seconds: 30), (_) {
        if (_disposed) return;
        notifyListeners();
        unawaited(_announce());
      });
      unawaited(_announce());
    } catch (_) {
      if (!_disposed) _update(() => _error = 'Could not start the mesh.');
    } finally {
      if (!_disposed) _update(() => _busy = false);
    }
  }

  Future<void> _announce({bool repeatIfBusy = false}) async {
    if (!_mesh.isRunning || _mesh.activeTransports.isEmpty) return;
    if (_announcing) {
      if (repeatIfBusy) _announceAgain = true;
      return;
    }
    _announcing = true;
    try {
      await _mesh.announcePresence(relay: true);
    } catch (_) {
      // The heartbeat retries when the radio is available.
    } finally {
      _announcing = false;
      if (!_disposed && _announceAgain) {
        _announceAgain = false;
        unawaited(_announce());
      }
    }
  }

  Future<void> rename(String updated) async {
    if (_disposed ||
        updated.isEmpty ||
        updated == _displayName ||
        updated.length > 128) {
      return;
    }
    try {
      await _profiles.saveName(updated);
      if (_disposed) return;
      _update(() => _displayName = updated);
      if (_mesh.isRunning) {
        _mesh.updateUserName(updated);
        unawaited(_announce(repeatIfBusy: true));
      } else {
        unawaited(_ensureJoined());
      }
    } catch (_) {
      if (!_disposed) {
        _update(() => _error = 'Could not save your display name.');
      }
    }
  }

  String get connectionStatus {
    if (_busy) return 'Updating connection…';
    if (_permissionDenied) return 'Allow Bluetooth to connect automatically';
    if (!_mesh.isRunning && _radio == null) return 'Getting Bluetooth ready…';
    if (hasActiveTransport) return 'Bluetooth active';
    return switch (_radio) {
      RadioState.off => 'Turn on Bluetooth to sync',
      RadioState.unauthorized => 'Allow Bluetooth in Settings to sync',
      RadioState.unavailable => 'Bluetooth unavailable',
      _ => 'Getting Bluetooth ready…',
    };
  }

  bool _inConversation(MeshMessage message) {
    final peer = _peerId;
    if (peer == null) return message.isBroadcast;
    return (message.senderId == _userId && message.targetId == peer) ||
        (message.senderId == peer && message.targetId == _userId);
  }

  @override
  void dispose() {
    _disposed = true;
    _heartbeat?.cancel();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_mesh.dispose());
    unawaited(_archive.close());
    super.dispose();
  }

  void _update(VoidCallback change) {
    change();
    notifyListeners();
  }
}
