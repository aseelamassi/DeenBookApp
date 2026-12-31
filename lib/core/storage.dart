import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class Storage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class DeviceStorage implements Storage, CacheKeySource {
  @override
  Future<Iterable<String>> storedKeys() async =>
      (await _storage.readAll()).keys.toList();
  final _storage = const FlutterSecureStorage();
  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class PendingOperation {
  PendingOperation(this.storage, this.shopId, {this.userId});
  final Storage storage;
  final String shopId;
  final String? userId;
  String get key =>
      userId == null ? 'pending.$shopId' : 'pending.$shopId.$userId';
  Future<Map<String, dynamic>?> read() async {
    final s = await storage.read(key);
    return s == null ? null : Map<String, dynamic>.from(jsonDecode(s));
  }

  // The editor and sync worker construct separate handles over one store.
  // Serialize draft writes so a late receipt cannot erase a newer draft.
  static final _writes = Expando<Future<void>>();
  Future<void> _write(Future<void> Function() action) {
    final next = (_writes[storage] ?? Future<void>.value())
        .catchError((_) {})
        .then((_) => action());
    _writes[storage] = next;
    return next;
  }

  Future<void> save(Map<String, dynamic> value) {
    final json = jsonEncode(value);
    return _write(() => writeDurably(storage, key, json));
  }

  Future<void> clear() => _write(() => storage.delete(key));
  Future<void> clearIfConfirmed(String operationId) => _write(() async {
    final raw = await storage.read(key);
    if (raw == null) return;
    try {
      final draft = jsonDecode(raw);
      if (draft is Map && draft['operationId'] == operationId) {
        await storage.delete(key);
      }
    } on FormatException {
      // Retain an unreadable draft for explicit review.
    }
  });
}

/// Implemented by device storage only for the one-time cleanup of legacy GETs.
abstract interface class CacheKeySource {
  Future<Iterable<String>> storedKeys();
}

/// Only server responses which can be downloaded again enter this registry.
/// Durable payment data, draft images, indexes and identity are never eligible.
/// Use one queue for all API and editor handles pointing at a device store.
class ReadCache {
  ReadCache(this.storage, {DateTime Function()? now})
    : _now = now ?? DateTime.now;
  final Storage storage;
  final DateTime Function() _now;
  static const _registry = 'cache.v5.registry';
  static const _legacyDone = 'cache.v5.legacyClean';
  static const maxPhotos = 12;
  static const maxQueries = 48;
  static const lifetime = Duration(days: 14);
  static final _locks = Expando<Future<void>>();

  Future<T> _serial<T>(Future<T> Function() task) {
    final next = (_locks[storage] ?? Future<void>.value()).then((_) => task());
    _locks[storage] = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  static String key(String shop, String user, String id, {bool photo = false}) {
    final scope = base64Url.encode(utf8.encode(jsonEncode([shop, user])));
    final item = base64Url.encode(utf8.encode(id));
    return 'cache.v5.${photo ? 'photo' : 'query'}.$scope.$item';
  }

  static bool _allowed(String key) =>
      key.startsWith('cache.v5.photo.') || key.startsWith('cache.v5.query.');

  Future<Map<String, int>> _entries() async {
    final data = await storage.read(_registry);
    if (data == null) return {};
    final raw = jsonDecode(data) as Map;
    return {
      for (final e in raw.entries)
        if (e.key is String && _allowed(e.key) && e.value is int)
          e.key as String: e.value as int,
    };
  }

  bool _expired(int date) =>
      _now().millisecondsSinceEpoch - date >= lifetime.inMilliseconds;

  Future<String?> read(String key) => _serial(() async {
    try {
      final entries = await _entries();
      final stamp = entries[key];
      if (stamp == null) return null;
      if (_expired(stamp)) {
        await storage.delete(key);
        entries.remove(key);
        await storage.write(_registry, jsonEncode(entries));
        return null;
      }
      return await storage.read(key);
    } catch (_) {
      return null;
    }
  });

  Future<void> put(String key, String value) => _serial(() async {
    if (!_allowed(key)) throw ArgumentError('Invalid cache key');
    try {
      final entries = await _entries();
      entries.remove(key);
      entries[key] = _now().millisecondsSinceEpoch;
      for (final group in ['photo', 'query']) {
        final keys = entries.keys
            .where((k) => k.startsWith('cache.v5.$group.'))
            .toList();
        final limit = group == 'photo' ? maxPhotos : maxQueries;
        for (var i = 0; i < keys.length; i++) {
          final candidate = keys[i];
          if (i < keys.length - limit || _expired(entries[candidate]!)) {
            await storage.delete(candidate);
            entries.remove(candidate);
          }
        }
      }
      // Register before writing so interruption cannot orphan a large image.
      await storage.write(_registry, jsonEncode(entries));
      try {
        await storage.write(key, value);
      } catch (_) {
        await storage.delete(key);
      }
    } catch (_) {
      // A cache write must not turn a successful response into a failed action.
    }
  });

  static bool temporary(String path, Map<String, dynamic>? query) =>
      (query?.isNotEmpty ?? false) ||
      path.startsWith('/api/parties/') ||
      path.startsWith('/api/reports/') ||
      path == '/api/backup/export';

  static bool _legacyCopy(String key) {
    if (key.startsWith('invoice.photo.')) return true;
    if (!key.startsWith('snapshot.')) return false;
    try {
      final decoded = utf8.decode(base64Url.decode(key.split('.').last));
      final separator = decoded.indexOf('|');
      if (separator < 0) return false;
      final path = decoded.substring(0, separator);
      final query = jsonDecode(decoded.substring(separator + 1));
      return path.startsWith('/api/') &&
          query is Map<String, dynamic> &&
          temporary(path, query);
    } catch (_) {
      return false;
    }
  }

  Future<void> prune({bool all = false, bool legacy = false}) =>
      _serial(() async {
        try {
          final entries = await _entries();
          final stale = entries.keys
              .where((k) => all || _expired(entries[k]!))
              .toList();
          for (final key in stale) {
            await storage.delete(key);
            entries.remove(key);
          }
          if (stale.isNotEmpty) {
            if (entries.isEmpty) {
              await storage.delete(_registry);
            } else {
              await storage.write(_registry, jsonEncode(entries));
            }
          }
          final source = storage;
          if (legacy &&
              source is CacheKeySource &&
              await storage.read(_legacyDone) == null) {
            for (final key in await (source as CacheKeySource).storedKeys()) {
              if (_legacyCopy(key)) await storage.delete(key);
            }
            await storage.write(_legacyDone, '1');
          }
        } catch (_) {
          // Retry later. Never broaden the set of deletable keys on failure.
        }
      });
}

/// Reclaim only replaceable downloads when a critical write runs out of space.
/// Propagate the second failure so that the UI cannot report a false success.
Future<void> writeDurably(Storage storage, String key, String value) async {
  try {
    await storage.write(key, value);
  } catch (_) {
    await ReadCache(storage).prune(all: true);
    await storage.write(key, value);
  }
}
