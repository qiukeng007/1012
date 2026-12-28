import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/printer_config.dart';
import '../models/product_result.dart';
import '../models/store_config.dart';
import '../services/query_service.dart';
import '../utils/constants.dart';
import '../widgets/scanner_view.dart';
import '../widgets/barcode_icon.dart';

String _numberToChinese(double value) {
  const digits = ['零', '一', '二', '三', '四', '五', '六', '七', '八', '九'];
  final parts = value.toStringAsFixed(2).split('.');
  final intPart = parts[0];
  final decPart = parts[1];
  final buffer = StringBuffer();
  for (var i = 0; i < intPart.length; i++) {
    buffer.write(digits[intPart.codeUnitAt(i) - 0x30]);
  }
  buffer.write('.');
  for (var i = 0; i < decPart.length; i++) {
    buffer.write(digits[decPart.codeUnitAt(i) - 0x30]);
  }
  return buffer.toString();
}
class BatchLabelItem {
  final String barcode;
  final String name;
  final String price;
  final String unit;
  final String supplier;
  final double? buyPrice;
  int quantity;

  BatchLabelItem({
    required this.barcode,
    required this.name,
    required this.price,
    this.unit = '',
    this.supplier = '',
    this.buyPrice,
    this.quantity = 1,
  });
}

/// 批量打印大价签：连续扫码/输入商品，最后一次发送到电脑打印。
class BatchLabelPrintPage extends StatefulWidget {
  final QueryService queryService;
  final List<StoreConfig> configs;
  final List<PrinterConfig> printerConfigs;

  const BatchLabelPrintPage({
    super.key,
    required this.queryService,
    required this.configs,
    required this.printerConfigs,
  });

  @override
  State<BatchLabelPrintPage> createState() => _BatchLabelPrintPageState();
}

class _BatchLabelPrintPageState extends State<BatchLabelPrintPage> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  final List<BatchLabelItem> _items = [];
  bool _busy = false;
  String _status = '扫码或输入条码，逐个添加商品';

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final barcode = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => ScannerView(
          onDetect: (b) => Navigator.pop(context, b),
          onClose: () => Navigator.pop(context),
        ),
      ),
    );
    if (barcode != null && barcode.isNotEmpty) {
      _ctrl.text = barcode;
      await _add(barcode);
    }
  }

  Future<void> _add(String raw) async {
    final code = raw.trim();
    if (code.isEmpty || _busy) return;
    final enabled = widget.configs.where((c) => c.enabled).toList();
    if (enabled.isEmpty) {
      setState(() => _status = '没有勾选任何搜索门店，请先到配置页勾选门店');
      return;
    }
    // 已经存在的条码：再扫一次数量 +1，不再重复查询
    final existing = _items.where((e) => e.barcode == code).firstOrNull;
    if (existing != null) {
      setState(() {
        existing.quantity++;
        _status = '${existing.name} 数量 +1（共 ${existing.quantity}）';
        _ctrl.clear();
      });
      _focus.requestFocus();
      return;
    }
    setState(() {
      _busy = true;
      _status = '正在查询 $code …';
    });
    try {
      final r = await widget.queryService.queryAllStores(enabled, code);
      ProductData? data;
      for (final s in r.stores.values) {
        if (s.data != null) {
          data = s.data;
          break;
        }
      }
      if (data == null) {
        if (mounted) setState(() => _status = '未找到商品：$code');
        return;
      }
      final item = BatchLabelItem(
        barcode: data.barcode.isNotEmpty ? data.barcode : code,
        name: data.name,
        price: data.sellPrice?.toStringAsFixed(2) ?? '',
        unit: data.unit.trim() == '无' ? '' : data.unit.trim(),
        supplier: data.supplier,
        buyPrice: data.buyPrice,
      );
      if (!mounted) return;
      setState(() {
        _items.add(item);
        _status = '已添加：${item.name}';
        _ctrl.clear();
      });
      _focus.requestFocus();
    } catch (e) {
      if (mounted) setState(() => _status = '查询失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _printAll() async {
    if (_items.isEmpty || _busy) return;
    final p1 = widget.printerConfigs
        .where((p) => p.id == 'p1' && p.ip.trim().isNotEmpty)
        .firstOrNull;
    if (p1 == null) {
      setState(() => _status = '请先在配置页设置「大价签」打印机的电脑 IP');
      return;
    }
    HapticFeedback.mediumImpact();
    setState(() {
      _busy = true;
      _status = '正在发送批量文件…';
    });
    String clean(String s) => s
        .replaceAll('|', ' ')
        .replaceAll('\r', ' ')
        .replaceAll('\n', ' ')
        .trim();
    final lines = _items
        .map((e) => '${clean(e.barcode)}|${clean(e.name)}|${clean(e.price)}|${e.quantity}|${clean(e.unit)}')
        .join('\r\n');
    final body = 'BATCH\r\n$lines\r\n';
    final err = await _postRaw('${p1.ip.trim()}:18888', body);
    if (!mounted) return;
    if (err != null) {
      setState(() => _status = '发送失败：$err');
    } else {
      final count = _items.length;
      setState(() {
        _items.clear();
        _status = '已发送 $count 个商品，正在打印…';
      });
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<String?> _postRaw(String addr, String text) async {
    try {
      final parts = addr.split(':');
      final ip = parts[0];
      final port = int.tryParse(parts.length > 1 ? parts[1] : '18888') ?? 18888;
      final body = utf8.encode(text);
      final all = utf8.encode('POST /batch HTTP/1.1\r\n'
              'Host: $addr\r\n'
              'Content-Type: text/plain; charset=utf-8\r\n'
              'Content-Length: ${body.length}\r\n'
              'Connection: close\r\n'
              '\r\n') +
          body;
      final socket =
          await Socket.connect(ip, port, timeout: const Duration(seconds: 5));
      socket.add(all);
      await socket.flush();
      await socket.close();
      return null;
    } catch (e) {
      return '连接失败: $e';
    }
  }

  Future<String?> _postJson(String addr, String json) async {
    try {
      final parts = addr.split(':');
      final ip = parts[0];
      final port = int.tryParse(parts.length > 1 ? parts[1] : '18888') ?? 18888;
      final body = utf8.encode(json);
      final all = utf8.encode('POST / HTTP/1.1\r\n'
              'Host: $addr\r\n'
              'Content-Type: application/json\r\n'
              'Content-Length: ${body.length}\r\n'
              'Connection: close\r\n'
              '\r\n') +
          body;
      final socket =
          await Socket.connect(ip, port, timeout: const Duration(seconds: 5));
      socket.add(all);
      await socket.flush();
      await socket.close();
      return null;
    } catch (e) {
      return '连接失败: $e';
    }
  }

  Widget _qtyBtn(String symbol, VoidCallback? onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(17),
      child: SizedBox(
        width: 34,
        height: 34,
        child: Center(
          child: Text(
            symbol,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.bold,
              color: onTap == null
                  ? Colors.grey.shade600
                  : AppConstants.primaryColor,
            ),
          ),
        ),
      ),
    );
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('批量打印价签')),
      body: Column(
        children: [
          Expanded(
            child: _items.isEmpty
                ? const Center(
                    child: Text('还没有添加商品',
                        style: TextStyle(
                            fontSize: 13,
                            color: AppConstants.textSecondary)),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: _items.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final e = _items[i];
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('${e.barcode}  ${e.name}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600)),
                                  const SizedBox(height: 4),
                                  Text(
                                      '进价：${e.buyPrice == null ? "无" : _numberToChinese(e.buyPrice!)}  售价：${e.price}  单位：${e.unit.isEmpty ? "无" : e.unit}',
                                      style: const TextStyle(fontSize: 12)),
                                  const SizedBox(height: 4),
                                  Text(
                                      '供货商：${e.supplier.isEmpty ? "无" : e.supplier}',
                                      style: const TextStyle(fontSize: 12)),
                                ],
                              ),
                            ),
                            SizedBox(
                              width: 150,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  _qtyBtn(
                                      '−',
                                      _busy || e.quantity <= 1
                                          ? null
                                          : () =>
                                              setState(() => e.quantity--)),
                                  const SizedBox(width: 4),
                                  Text('${e.quantity}',
                                      style: const TextStyle(fontSize: 14)),
                                  const SizedBox(width: 4),
                                  _qtyBtn(
                                      '+',
                                      _busy
                                          ? null
                                          : () =>
                                              setState(() => e.quantity++)),
                                  const SizedBox(width: 8),
                                  _qtyBtn(
                                      '×',
                                      _busy
                                          ? null
                                          : () => setState(
                                              () => _items.removeAt(i))),
                                ],
                              ),

                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _ctrl,
                          focusNode: _focus,
                          keyboardType: AppConstants.numberKeyboard(),
                          textInputAction: TextInputAction.done,
                          decoration: InputDecoration(
                            hintText: '扫码或输入条码',
                            isDense: true,
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: '搜索',
                              onPressed:
                                  _busy ? null : () => _add(_ctrl.text),
                              icon: const Icon(Icons.search, size: 26),
                            ),
                          ),
                          onSubmitted: _add,
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        height: 42,
                        child: ElevatedButton(
                          onPressed: _busy ? null : _scan,
                          style: ElevatedButton.styleFrom(
                            backgroundColor:
                                AppConstants.primaryColor.withValues(alpha: 0.82),
                            foregroundColor: Colors.white,
                            elevation: 2,
                            shadowColor:
                                AppConstants.primaryColor.withValues(alpha: 0.35),
                            side: BorderSide(
                                color: Colors.white.withValues(alpha: 0.7)),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          child:
                              const BarcodeIcon(size: 22, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _status,
                      style: const TextStyle(
                          fontSize: 12, color: AppConstants.textSecondary),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: (_items.isEmpty || _busy)
                              ? null
                              : () => setState(() => _items.clear()),
                          child: const Text('清空'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: FilledButton.icon(
                          onPressed: (_items.isEmpty || _busy)
                              ? null
                              : _printAll,
                          icon: const Icon(Icons.print, size: 18),
                          label: Text('批量打印大价签（${_items.length}）'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
