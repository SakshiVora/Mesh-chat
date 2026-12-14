import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ChatProfileStore {
  static const _identityChannel = MethodChannel('mesh_chat/identity');
  static const _identityKey = 'mesh.chat.identity';
  static const _nameKey = 'mesh.chat.displayName';

  late final _preferences = SharedPreferencesAsync();

  Future<({String id, String name})> load() async {
    final storedName = await _preferences.getString(_nameKey);
    var userId = await _preferences.getString(_identityKey);
    if (userId == null) {
      final random = Random.secure();
      userId = base64UrlEncode(
        List<int>.generate(16, (_) => random.nextInt(256)),
      );
    }
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      userId = await _identityChannel.invokeMethod<String>('resolve', userId);
      if (userId == null) throw StateError('Keychain identity unavailable');
    } else {
      await _preferences.setString(_identityKey, userId);
    }
    return (id: userId, name: storedName ?? 'Peer ${userId.substring(0, 6)}');
  }

  Future<void> saveName(String name) => _preferences.setString(_nameKey, name);
}
