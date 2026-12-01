import 'package:flutter/material.dart';

import '../utils/constants.dart';
import 'license_generator_page.dart';
import 'server_txt_manager_page.dart';

/// 连续点击版本号并验证管理员密码后进入的后台总览。
class AdminBackendPage extends StatelessWidget {
  final String initialServerUrl;

  const AdminBackendPage({super.key, required this.initialServerUrl});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('管理员后台')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF3CD),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFFFE08A)),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.lock_outline, size: 18, color: Color(0xFF8A6D3B)),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '管理端包含发码私钥，只能自己保留，严禁发给客户。',
                    style: TextStyle(fontSize: 12, color: Color(0xFF8A6D3B)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const CircleAvatar(
                backgroundColor: Color(0xFFE3F2FD),
                child:
                    Icon(Icons.lock_outline, color: AppConstants.primaryColor),
              ),
              title: const Text('注册机'),
              subtitle: const Text('输入客户机器码，生成绑定该手机的注册码'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => const LicenseGeneratorPage(),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              leading: const CircleAvatar(
                backgroundColor: Color(0xFFE8F5E9),
                child: Icon(Icons.dns, color: AppConstants.successColor),
              ),
              title: const Text('服务器文件管理'),
              subtitle: const Text('管理补货服务器 PIC 目录下的文本文件'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => ServerTxtManagerPage(
                    initialServerUrl: initialServerUrl,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
