import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/store_config.dart';
import 'query_service.dart';

/// 修改类操作的离线队列任务（修改供货商…）。
class ModifyJob {
  final String id;
  final String type; // supplier
  final String barcode;
  final String? productUid;
  final String newValue;
  final String oldValue;
  final String opName;
  final List<StoreConfig> stores;
  final DateTime createdAt;
  int attempts;
  int nextAttemptAt;
  String status; // pending / done / failed
  String? lastError;

  ModifyJob({
    required this.id,
    required this.type,
    required this.barcode,
    this.productUid,
    required this.newValue,
    required this.oldValue,
    required this.opName,
    required this.stores,
    required this.createdAt,
    this.attempts = 0,
    this.nextAttemptAt = 0,
    this.status = 'pending',
    this.lastError,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'barcode': barcode,
        'productUid': productUid,
        'newValue': newValue,
        'oldValue': oldValue,
        'opName': opName,
        'stores': stores.map((e) => e.toJson()).toList(),
        'createdAt': createdAt.toIso8601String(),
        'attempts': attempts,
        'nextAttemptAt': nextAttemptAt,
        'status': status,
        'lastError': lastError,
      };

  factory ModifyJob.fromJson(Map<String, dynamic> json) => ModifyJob(
        id: json['id'] as String? ?? '',
        type: json['type'] as String? ?? 'supplier',
        barcode: json['barcode'] as String? ?? '',
        productUid: json['productUid'] as String?,
        newValue: json['newValue'] as String? ?? '',
        oldValue: json['oldValue'] as String? ?? '',
        opName: json['opName'] as String? ?? '',
        stores: ((json['stores'] as List?) ?? const [])
            .map((e) => StoreConfig.fromJson(e as Map<String, dynamic>))
            .toList(),
        createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ??
            DateTime.now(),
        attempts: (json['attempts'] as num?)?.toInt() ?? 0,
        nextAttemptAt: (json['nextAttemptAt'] as num?)?.toInt() ?? 0,
        status: json['status'] as String? ?? 'pending',
        lastError: json['lastError'] as String?,
      );
}

/// 修改类操作的后台队列（思路同照片队列）：
/// 改供货商等操作本地立即生效、立即返回；后台按顺序同步到银豹各门店，
/// 失败自动重试（未登录不算失败次数，等登录后再试）。
class ModifyQueueService {
  ModifyQueueService._();
  static final ModifyQueueService instance = ModifyQueueService._();

  /// 界面可监听它（值变大 = 队列有变化）
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  QueryService? _qs;
  List<ModifyJob> _jobs = [];
  bool _loaded = false;
  bool _running = false;
  Timer? _timer;

  /// 查询页把自己的 QueryService（同一登录会话）注册进来
  void attach(QueryService qs) {
    _qs = qs;
    unawaited(_kick());
  }

  Future<File> _file() async {
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}${Platform.pathSeparator}modify_queue');
    if (!await d.exists()) await d.create(recursive: true);
    return File('${d.path}${Platform.pathSeparator}queue.json');
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final raw = await f.readAsString();
      if (raw.trim().isEmpty) return;
      final list = jsonDecode(raw) as List;
      _jobs = list
          .map((e) => ModifyJob.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      _jobs = [];
    }
  }

  Future<void> _save() async {
    try {
      final f = await _file();
      await f.writeAsString(
          jsonEncode(_jobs.map((e) => e.toJson()).toList()),
          flush: true);
    } catch (_) {}
  }

  /// 入队一项修改（持久化）。调用方应已做本地乐观更新。
  Future<ModifyJob> enqueue({
    required String type,
    required String barcode,
    String? productUid,
    required String newValue,
    required String oldValue,
    required String opName,
    required List<StoreConfig> stores,
  }) async {
    await _load();
    final now = DateTime.now();
    // 同一商品同一类型还在排队、且改成同一个新值 → 不重复加
    _jobs.removeWhere((j) =>
        j.status == 'pending' &&
        j.type == type &&
        j.barcode == barcode &&
        j.newValue == newValue);
    final job = ModifyJob(
      id: '${now.millisecondsSinceEpoch}_${_jobs.length}',
      type: type,
      barcode: barcode,
      productUid: productUid,
      newValue: newValue,
      oldValue: oldValue,
      opName: opName,
      stores: stores,
      createdAt: now,
    );
    _jobs.add(job);
    // 历史任务只留最近 100 条
    if (_jobs.length > 100) {
      _jobs.removeRange(0, _jobs.length - 100);
    }
    await _save();
    revision.value++;
    unawaited(_kick());
    return job;
  }

  /// 还有多少条未完成的修改
  int get pendingCount => _jobs.where((j) => j.status == 'pending').length;

  Future<void> _kick() async {
    if (_running) return;
    final qs = _qs;
    if (qs == null) return;
    await _load();
    _running = true;
    try {
      while (true) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final pending = _jobs
            .where((j) => j.status == 'pending' && j.nextAttemptAt <= nowMs)
            .toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
        if (pending.isEmpty) break;
        final job = pending.first;
        final err = await _runJob(qs, job);
        if (err == null) {
          job.status = 'done';
          job.lastError = null;
        } else if (err == '未登录') {
          job.attempts += 1;
          job.lastError = err;
          job.nextAttemptAt = DateTime.now().millisecondsSinceEpoch + 60000;
        } else {
          job.attempts += 1;
          job.lastError = err;
          final backoffSec = (job.attempts * 30).clamp(10, 300).toInt();
          job.nextAttemptAt =
              DateTime.now().millisecondsSinceEpoch + backoffSec * 1000;
          if (job.attempts >= 8) job.status = 'failed';
        }
        await _save();
        revision.value++;
      }
    } finally {
      _running = false;
    }
    if (_jobs.any((j) => j.status == 'pending')) {
      _timer?.cancel();
      _timer = Timer(const Duration(seconds: 30), () => unawaited(_kick()));
    }
  }

  Future<String?> _runJob(QueryService qs, ModifyJob job) async {
    switch (job.type) {
      case 'supplier':
        return _runSupplier(qs, job);
      default:
        return '未知的修改类型';
    }
  }

  Future<String?> _runSupplier(QueryService qs, ModifyJob job) async {
    var okCount = 0;
    final errors = <String>[];
    for (final store in job.stores) {
      try {
        final err = await qs.updateProductSupplier(
          store,
          job.barcode,
          job.newValue,
          productUid: job.productUid,
        );
        if (err == null) {
          okCount++;
        } else if (err != '未登录') {
          errors.add('${store.name}：$err');
        }
      } catch (e) {
        errors.add('${store.name}：$e');
      }
    }
    if (okCount == 0 && errors.isEmpty) return '未登录';
    if (errors.isNotEmpty) return errors.join('；');
    // 操作记录描述（失败不阻断）
    for (final store in job.stores) {
      try {
        await qs.updateProductOperationNote(
          store,
          job.barcode,
          job.opName,
          '更新供货商${job.newValue}（原供货商${job.oldValue}）',
          productUid: job.productUid,
          matchLabel: '更新供货商',
        );
      } catch (_) {}
    }
    return null;
  }
}
