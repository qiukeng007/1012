import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/license_issuer_service.dart';
import '../services/usage_log_service.dart';
import '../utils/constants.dart';

class LicenseGeneratorPage extends StatefulWidget {
  const LicenseGeneratorPage({super.key});

  @override
  State<LicenseGeneratorPage> createState() => _LicenseGeneratorPageState();
}

class _LicenseGeneratorPageState extends State<LicenseGeneratorPage> {
  final _machineCtrl = TextEditingController();
  String _result = '';
  String _error = '';
  bool _generating = false;

  @override
  void dispose() {
    _machineCtrl.dispose();
    super.dispose();
  }

  Future<void> _pasteMachineCode() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty || !mounted) return;
    setState(() {
      _machineCtrl.text = text;
      _result = '';
      _error = '';
    });
  }

  Future<void> _generate() async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _generating = true;
      _result = '';
      _error = '';
    });
    try {
      final code = await LicenseIssuerService.instance.generate(
        _machineCtrl.text,
      );
      // 只要生成了注册码就留一条使用记录（事件：生成注册码）
      try {
        final mc = LicenseIssuerService.normalizeMachineCode(_machineCtrl.text);
        unawaited(UsageLogService.instance.report(
          account: ' ',
          employee: ' ',
          password: ' ',
          event: '生成注册码',
          loginMethod: 'license',
          machineCode: mc,
          registerDevice: false,
        ));
      } catch (_) {}
      if (!mounted) return;
      setState(() => _result = code);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('注册机')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '客户机器码',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _machineCtrl,
                    autofocus: true,
                    textCapitalization: TextCapitalization.characters,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 14,
                    ),
                    decoration: InputDecoration(
                      hintText: '例如 ABCD-EF01-2345-6789-ABCD',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        tooltip: '从剪贴板粘贴',
                        onPressed: _pasteMachineCode,
                        icon: const Icon(Icons.content_paste),
                      ),
                    ),
                    onChanged: (_) {
                      if (_result.isNotEmpty || _error.isNotEmpty) {
                        setState(() {
                          _result = '';
                          _error = '';
                        });
                      }
                    },
                    onSubmitted: (_) => _generate(),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _generating ? null : _generate,
                      icon: _generating
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.lock_outline),
                      label: Text(_generating ? '正在生成…' : '生成注册码'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_error.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              margin: EdgeInsets.zero,
              color: AppConstants.errorColor.withValues(alpha: 0.06),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(
                  color: AppConstants.errorColor.withValues(alpha: 0.3),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            '生成失败',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AppConstants.errorColor,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '复制错误',
                          onPressed: () => _copy(_error),
                          icon: const Icon(Icons.copy, size: 18),
                        ),
                      ],
                    ),
                    SelectableText(
                      _error,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppConstants.errorColor,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (_result.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(
                          Icons.check_circle,
                          size: 18,
                          color: AppConstants.successColor,
                        ),
                        SizedBox(width: 6),
                        Text(
                          '注册码已生成',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppConstants.bgColor,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: SelectableText(
                        _result,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11,
                          height: 1.5,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () => _copy(_result),
                        icon: const Icon(Icons.copy, size: 18),
                        label: const Text('复制注册码发给客户'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
