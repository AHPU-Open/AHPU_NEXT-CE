import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:pointycastle/export.dart';

import '../config/campus_config.dart';

/// 金智教育（Wisedu）统一身份认证密码加密器（AES-128-CBC + PKCS7）。
abstract final class WiseduCrypto {
  static const String _alphabet =
      'ABCDEFGHJKMNPQRSTWXYZabcdefhijkmnprstwxyz2345678';
  static final Random _random = Random.secure();

  /// 使用服务端下发的 16 字节 [salt] 加密明文密码；若 [salt] 为空则原样返回。
  static String encryptPassword(String password, String salt) {
    final String trimmed = salt.trim();
    if (trimmed.isEmpty) return password;
    return encryptWithFixedRandom(
      password: password,
      salt: trimmed,
      prefix64: _randomString(64),
      iv16: _randomString(16),
    );
  }

  /// 单测注入固定随机前缀与 IV，校验加密结果与官方 JS 逐字节一致。
  @visibleForTesting
  static String encryptWithFixedRandom({
    required String password,
    required String salt,
    required String prefix64,
    required String iv16,
  }) {
    final Uint8List keyBytes = Uint8List.fromList(utf8.encode(salt));
    final Uint8List ivBytes = Uint8List.fromList(utf8.encode(iv16));
    if (keyBytes.length != 16 &&
        keyBytes.length != 24 &&
        keyBytes.length != 32) {
      throw ArgumentError.value(
        keyBytes.length,
        'salt',
        'Wisedu AES 密钥长度必须为 16/24/32 字节',
      );
    }
    if (ivBytes.length != 16) {
      throw ArgumentError.value(ivBytes.length, 'iv16', 'AES-CBC IV 必须为 16 字节');
    }

    final Uint8List plain = Uint8List.fromList(
      utf8.encode('$prefix64$password'),
    );
    final PaddedBlockCipherImpl cipher = PaddedBlockCipherImpl(
      PKCS7Padding(),
      CBCBlockCipher(AESEngine()),
    )..init(
        true,
        PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
          ParametersWithIV<KeyParameter>(KeyParameter(keyBytes), ivBytes),
          null,
        ),
      );
    return base64Encode(cipher.process(plain));
  }

  static String _randomString(int length) {
    final StringBuffer buf = StringBuffer();
    for (int i = 0; i < length; i++) {
      buf.write(_alphabet[_random.nextInt(_alphabet.length)]);
    }
    return buf.toString();
  }
}

/// AHPU Next 跨设备通行密钥（`ahpukey1:` 凭据载荷 / `ahpukey2:` 可选附带 `CASTGC` 会话票根）。
///
/// 采用随机 16 字节 IV + AES-128-CBC + PKCS7 加密导出，支持扫码或剪贴板迁移。
abstract final class AhpuPasskeyVault {
  static const String prefix = 'ahpukey1:';
  static const String prefixV2 = 'ahpukey2:';
  static final Random _random = Random.secure();

  /// 将学号、密码（以及可选的已过风控 `CASTGC` 会话票根）打包为加密通行密钥字符串。
  ///
  /// - 未附带 `castgc` 时输出 `ahpukey1:`，保持与旧版 100% 互通；
  /// - 附带 `castgc` 时输出 `ahpukey2:`，供 Android ↔ iOS 跨设备免重过风控迁移。
  static String encode({
    required String studentId,
    required String password,
    String? displayName,
    String? castgc,
    String? vaultKey,
  }) {
    final Uint8List keyBytes = Uint8List.fromList(
      utf8.encode(vaultKey ?? kPasskeyVaultKey),
    );
    final Uint8List ivBytes = Uint8List.fromList(
      List<int>.generate(16, (_) => _random.nextInt(256)),
    );
    final String cleanTgc = (castgc ?? '').trim();
    final bool isV2 = cleanTgc.isNotEmpty;
    final String jsonText = jsonEncode(<String, Object?>{
      'v': isV2 ? 2 : 1,
      'sid': studentId,
      'pwd': password,
      if (displayName != null && displayName.isNotEmpty) 'name': displayName,
      if (isV2) 'tgc': cleanTgc,
      'ts': DateTime.now().millisecondsSinceEpoch,
    });
    final Uint8List encrypted = _cipher(
      keyBytes,
      ivBytes,
      encrypt: true,
    ).process(Uint8List.fromList(utf8.encode(jsonText)));

    final Uint8List combined = Uint8List(16 + encrypted.length)
      ..setRange(0, 16, ivBytes)
      ..setRange(16, 16 + encrypted.length, encrypted);
    return '${isV2 ? prefixV2 : prefix}${base64UrlEncode(combined)}';
  }

  /// 解析并校验 `ahpukey1:` / `ahpukey2:` 通行密钥，失败返回 `null`。
  static ({
    String studentId,
    String password,
    String? displayName,
    String? castgc,
  })?
  decode(
    String raw, {
    String? vaultKey,
  }) {
    final String trimmed = raw.trim();
    final String matchedPrefix;
    if (trimmed.startsWith(prefixV2)) {
      matchedPrefix = prefixV2;
    } else if (trimmed.startsWith(prefix)) {
      matchedPrefix = prefix;
    } else {
      return null;
    }
    try {
      final Uint8List combined = base64Url.decode(
        base64Url.normalize(trimmed.substring(matchedPrefix.length)),
      );
      if (combined.length < 32) return null;
      final Uint8List ivBytes = combined.sublist(0, 16);
      final Uint8List cipherBytes = combined.sublist(16);
      final Uint8List keyBytes = Uint8List.fromList(
        utf8.encode(vaultKey ?? kPasskeyVaultKey),
      );
      final Uint8List plain = _cipher(
        keyBytes,
        ivBytes,
        encrypt: false,
      ).process(cipherBytes);
      final Object? decoded = jsonDecode(utf8.decode(plain));
      if (decoded is! Map) return null;
      final String sid = '${decoded['sid'] ?? ''}'.trim();
      final String pwd = '${decoded['pwd'] ?? ''}';
      final String? name = decoded['name']?.toString().trim();
      final String? tgc = decoded['tgc']?.toString().trim();
      final bool hasTgc = tgc != null && tgc.isNotEmpty;
      if (sid.isEmpty || (pwd.isEmpty && !hasTgc)) return null;
      return (
        studentId: sid,
        password: pwd,
        displayName: (name == null || name.isEmpty) ? null : name,
        castgc: hasTgc ? tgc : null,
      );
    } catch (_) {
      return null;
    }
  }

  static PaddedBlockCipherImpl _cipher(
    Uint8List keyBytes,
    Uint8List ivBytes, {
    required bool encrypt,
  }) {
    return PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
      ..init(
        encrypt,
        PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
          ParametersWithIV<KeyParameter>(KeyParameter(keyBytes), ivBytes),
          null,
        ),
      );
  }
}
