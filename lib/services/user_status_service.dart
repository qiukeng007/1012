import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'update_service.dart';

/// 操作员停用状态（服务器 PIC/user_status.txt）
class UserStatusResult {
  final bool enabled;
  final String reason;

  const UserStatusResult({required this.enabled, this.reason = ''});
}

/// 从补货服务器读取用户状态：
///   旧格式：操作员|1  或  操作员|0|停用原因
///   新格式：操作员|机器码|1|启用
///   *|0 表示「没写到的操作员默认停用」（白名单模式）
/// 文件不存在 / 网络失败 → 默认允许，避免误锁人。
class UserStatusService {
  static const String _fixedServerUrl = 'https://wenzi778899.dpdns.org';

  static Future<UserStatusResult> check(
      String serverUrl, String operator,
      {String fileBase = ''}) async {
    final url = UpdateService.normalizeUrl(serverUrl);
    final name = operator.trim();
    if (url.isEmpty || name.isEmpty) {
      return const UserStatusResult(enabled: true);
    }
    try {
      final uri = Uri.parse(
          '$url/PIC/FULL_status.txt?t=${DateTime.now().millisecondsSinceEpoch}');
      final resp = await http.get(uri).timeout(const Duration(seconds: 5));
      if (resp.statusCode != 200) {
        return const UserStatusResult(enabled: true);
      }
      // 服务器一般不带 charset，按 UTF-8 解（中文操作员名）
      final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
      return _parse(body, name, fileBase);
    } catch (_) {
      return const UserStatusResult(enabled: true);
    }
  }

  static UserStatusResult _parse(String raw, String name, String fileBase) {
    var defaultEnabled = true;
    var defaultReason = '';
    bool? explicit;
    var explicitReason = '';

    for (final line in raw.split(RegExp(r'\r?\n'))) {
      final s = line.trim();
      if (s.isEmpty || s.startsWith('#')) continue;
      final parts = s.split('|');
      if (parts.length < 2) continue;
      final who = parts[0].trim();
      // 4 段新格式：操作员|机器码|1|启用 → flag 在第 3 段
      final isFull = parts.length >= 4;
      final flag = (isFull ? parts[2] : parts[1]).trim().toLowerCase();
      final enabled = flag == '1' || flag == 'true' || flag == 'yes';
      final reason = isFull
          ? (parts.length > 3 ? parts.sublist(3).join('|').trim() : '')
          : (parts.length > 2 ? parts.sublist(2).join('|').trim() : '');
      if (who == '*') {
        defaultEnabled = enabled;
        defaultReason = reason;
      }
      if (who == name || (fileBase.isNotEmpty && who == fileBase)) {
        explicit = enabled;
        explicitReason = reason;
      }
    }

    if (explicit != null) {
      return UserStatusResult(enabled: explicit, reason: explicitReason);
    }
    return UserStatusResult(enabled: defaultEnabled, reason: defaultReason);
  }

  static String _norm(String s) =>
      s.replaceAll('-', '').replaceAll(' ', '').trim().toUpperCase();

  static const String _registeredKey = 'full_status_registered_mc';
  static const String _lastVerKey = 'full_status_last_ver';

  /// 自动登记本机：状态名单里没有这个机器码时追加
  /// `操作员|机器码|1|启用`，然后整份回传。
  ///
  /// 只在首次登记时写一次；GET 失败或返回异常页时绝不覆盖服务器文件，
  /// 避免把别的用户记录整份冲掉。
  static Future<String> _appVersionLabel() async {
    try {
      final info = await PackageInfo.fromPlatform();
      var v = info.version.trim();
      if (v.isEmpty) v = info.buildNumber.trim();
      final prefs = await SharedPreferences.getInstance();
      final saved = (prefs.getString(_lastVerKey) ?? '').trim();
      int? bestPatch;
      try {
        final updater = ShorebirdUpdater();
        if (updater.isAvailable) {
          // 取「当前已安装」和「已下载待重启」里较大的补丁号，
          // 保证刚更新完、还没重启时也能写入最新版本。
          final current = await updater.readCurrentPatch();
          final next = await updater.readNextPatch();
          if (current != null) bestPatch = current.number;
          if (next != null && (bestPatch == null || next.number > bestPatch)) {
            bestPatch = next.number;
          }
        }
      } catch (_) {}
      if (bestPatch != null) {
        final label = '$v.${bestPatch.toString().padLeft(2, '0')}';
        await prefs.setString(_lastVerKey, label);
        return label;
      }
      // 补丁号暂时读不到时，沿用上一次写过的版本号，避免把文件里的版本写回旧值
      if (saved.isNotEmpty) return saved;
      return v.isEmpty ? '未知' : v;
    } catch (_) {
      return '未知';
    }
  }

  static Future<void> syncRegistry(String operator, String machineCode) async {
    final op = operator.trim();
    final code = _norm(machineCode);
    if (op.isEmpty || code.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      // v2 标记：旧设备升级后会重新登记一次，把旧格式改写成新格式
      final ver = await _appVersionLabel();
      final mark = 'v2|$code|$ver';
      if ((prefs.getString(_registeredKey) ?? '') == mark) return;

      final uri = Uri.parse(
          '$_fixedServerUrl/PIC/FULL_status.txt?t=${DateTime.now().millisecondsSinceEpoch}');
      final resp = await http.get(uri).timeout(const Duration(seconds: 6));
      String body;
      if (resp.statusCode == 200) {
        body = utf8.decode(resp.bodyBytes, allowMalformed: true);
        if (body.toLowerCase().contains('<html')) return;
      } else if (resp.statusCode == 404) {
        body = '';
      } else {
        return;
      }
      final lines = body.split(RegExp(r'\r?\n'));
      String? ourLine;
      for (final line in lines) {
        final parts = line.split('|');
        if (parts.length >= 4 && _norm(parts[1]) == code) {
          ourLine = line;
          break;
        }
      }
      // 已经是新格式：用户名|机器码|1|版本号|启用
      // 版本升级后必须重写本机这一行，否则文件里永远停在旧版本。
      if (ourLine != null && ourLine.split('|').length >= 5) {
        final old = ourLine.split('|');
        final oldVer = old[3].trim();
        final oldOp = old[0].trim();
        if (oldVer == ver && oldOp == op) {
          await prefs.setString(_registeredKey, mark);
          return;
        }
      }
      final entry = '$op|${machineCode.trim()}|1|$ver|启用';
      String content;
      if (ourLine != null) {
        // 旧格式：删掉本机旧行，用新格式替换
        final kept = lines
            .where((l) => l.trim().isNotEmpty && l != ourLine)
            .join('\r\n');
        content = '${kept.isEmpty ? '' : '$kept\r\n'}$entry\r\n';
      } else {
        final head = body.trimRight();
        content = '${head.isEmpty ? '' : '$head\r\n'}$entry\r\n';
      }
      if (await _uploadText(content)) {
        await prefs.setString(_registeredKey, mark);
      }
    } catch (_) {}
  }

  static Future<bool> _uploadText(String text) async {
    try {
      final bytes = utf8.encode(text);
      final boundary = '----cashcarry${DateTime.now().millisecondsSinceEpoch}';
      final body = BytesBuilder();
      void w(List<int> b) => body.add(b);
      void line(String s) => w(utf8.encode('$s\r\n'));
      line('--$boundary');
      line('Content-Disposition: form-data; name="user"');
      line('');
      w(utf8.encode('FULL_status'));
      w(const [13, 10]);
      line('--$boundary');
      line('Content-Disposition: form-data; name="image"; filename="log.txt"');
      line('Content-Type: text/plain');
      line('');
      w(bytes);
      if (bytes.isEmpty || bytes.last != 0x0A) w(const [13, 10]);
      line('--$boundary--');
      line('');
      final payload = body.toBytes();
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 8);
      try {
        final req =
            await client.postUrl(Uri.parse('$_fixedServerUrl/index.esp?uploadlog'));
        req.headers.set(HttpHeaders.contentTypeHeader,
            'multipart/form-data; boundary=$boundary');
        req.contentLength = payload.length;
        req.add(payload);
        await req.close().timeout(const Duration(seconds: 10));
      } finally {
        client.close();
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}
