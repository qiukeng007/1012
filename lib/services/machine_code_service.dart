import 'dart:math';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 本机机器码（原版 FULL 也带机器码，用于使用记录和 user_status.txt 登记）。
///
/// 优先走原生通道；在线补丁无法携带原生代码，取不到时退化为本机稳定随机码，
/// 保证补丁版也能正常记录和登记。
class MachineCodeService {
  MachineCodeService._();

  static final MachineCodeService instance = MachineCodeService._();

  static const _channel = MethodChannel('com.example.pospal_stock_app/license');
  static const _fallbackKey = 'full_fallback_machine_id';

  String? _cached;

  Future<String> get({bool forceRefresh = false}) async {
    if (!forceRefresh && _cached != null) return _cached!;
    try {
      final code = await _channel.invokeMethod<String>('getMachineCode') ?? '';
      final normalized = _normalize(code);
      if (normalized.length == 20) {
        _cached = _format(normalized);
        return _cached!;
      }
    } catch (_) {}
    _cached = await _fallback();
    return _cached!;
  }

  Future<String> _fallback() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      var id = (prefs.getString(_fallbackKey) ?? '').toUpperCase();
      if (id.length != 20 || !RegExp(r'^[0-9A-F]{20}$').hasMatch(id)) {
        final r = Random.secure();
        id = List.generate(20, (_) => r.nextInt(16).toRadixString(16))
            .join()
            .toUpperCase();
        await prefs.setString(_fallbackKey, id);
      }
      return _format(id);
    } catch (_) {
      return '';
    }
  }

  static String _normalize(String input) =>
      input.trim().toUpperCase().replaceAll(RegExp(r'[\s\-]'), '');

  static String _format(String compact) => compact
      .replaceAllMapped(RegExp(r'.{4}'), (m) => '${m.group(0)}-')
      .replaceFirst(RegExp(r'-$'), '');
}