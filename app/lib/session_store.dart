import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'ecovacs/account_crypto.dart';
import 'ecovacs/cloud.dart';

/// Guarda la sesión en el almacén seguro del sistema. La contraseña no se
/// guarda nunca: alcanza con el token para renovar.
class SessionStore {
  const SessionStore([this._storage = const FlutterSecureStorage()]);
  final FlutterSecureStorage _storage;

  /// Id estable de esta instalación, para no verificar el equipo cada vez.
  Future<String> deviceId() async {
    final saved = await _storage.read(key: 'deviceId');
    if (saved != null) return saved;
    final random = Random.secure();
    final id = md5Hex('${List.generate(8, (_) => random.nextInt(1 << 32))}');
    await _storage.write(key: 'deviceId', value: id);
    return id;
  }

  Future<({Account account, String country})?> load() async {
    final userId = await _storage.read(key: 'userId');
    final token = await _storage.read(key: 'accessToken');
    final country = await _storage.read(key: 'country');
    if (userId == null || token == null || country == null) return null;
    return (
      account: Account(userId: userId, accessToken: token),
      country: country,
    );
  }

  Future<void> save(Account account, String country) async {
    await _storage.write(key: 'userId', value: account.userId);
    await _storage.write(key: 'accessToken', value: account.accessToken);
    await _storage.write(key: 'country', value: country);
  }

  Future<void> clear() async {
    for (final key in ['userId', 'accessToken', 'country']) {
      await _storage.delete(key: key);
    }
  }
}
