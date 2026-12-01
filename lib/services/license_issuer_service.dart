import 'dart:convert';

import 'package:cryptography/cryptography.dart';

class LicenseIssuerException implements Exception {
  final String message;
  const LicenseIssuerException(this.message);

  @override
  String toString() => message;
}

/// 管理端离线发码。
///
/// 发码种子以代码形式进入 D:\APP_DEMO\1012 管理端，保证 Shorebird
/// 在线补丁不依赖新增资源文件；出售版只包含公钥。
/// 因此管理端不能发给客户。
class LicenseIssuerService {
  LicenseIssuerService._();

  static final LicenseIssuerService instance = LicenseIssuerService._();

  static const String packageId = 'com.qiukeng.pospalstock.sell';
  static const String _privateSeedBase64Url =
      'DFLI3Nm0XAse-ABLnlZfxovI9LZzrUQs-G7wFgI09Kk';
  static const String _publicKeyBase64Url =
      'cXK7bl5AuD7363rtUQRzu_KlUxNhcwDzJOAyeexrnPg';

  final Ed25519 _algorithm = Ed25519();
  SimpleKeyPair? _keyPair;

  Future<String> generate(String machineCodeInput) async {
    final machineCode = normalizeMachineCode(machineCodeInput);
    final payload = <String, dynamic>{
      'v': 1,
      'pkg': packageId,
      'machine': machineCode,
    };
    final payloadBytes = utf8.encode(jsonEncode(payload));
    final keyPair = await _loadKeyPair();
    final signature = await _algorithm.sign(
      payloadBytes,
      keyPair: keyPair,
    );

    final publicKey = SimplePublicKey(
      base64Url.decode(base64Url.normalize(_publicKeyBase64Url)),
      type: KeyPairType.ed25519,
    );
    final valid = await _algorithm.verify(
      payloadBytes,
      signature: Signature(signature.bytes, publicKey: publicKey),
    );
    if (!valid) {
      throw const LicenseIssuerException('生成后验签失败，请检查管理端私钥');
    }

    return 'PSS1.${_base64UrlNoPadding(payloadBytes)}.'
        '${_base64UrlNoPadding(signature.bytes)}';
  }

  Future<SimpleKeyPair> _loadKeyPair() async {
    if (_keyPair != null) return _keyPair!;
    final seed = base64Url.decode(
      base64Url.normalize(_privateSeedBase64Url),
    );
    _keyPair = await _algorithm.newKeyPairFromSeed(seed);
    return _keyPair!;
  }

  static String normalizeMachineCode(String input) {
    final compact =
        input.trim().toUpperCase().replaceAll(RegExp(r'[\s\-]'), '');
    if (!RegExp(r'^[0-9A-F]{20}$').hasMatch(compact)) {
      throw const LicenseIssuerException(
        '机器码应为 20 位十六进制，例如 ABCD-EF01-2345-6789-ABCD',
      );
    }
    return compact
        .replaceAllMapped(RegExp(r'.{4}'), (match) => '${match.group(0)}-')
        .replaceFirst(RegExp(r'-$'), '');
  }

  static String _base64UrlNoPadding(List<int> bytes) {
    return base64Url.encode(bytes).replaceAll('=', '');
  }
}
