import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// iOS：用系统 WebView（WebKit）的原生画布把图片编成 JPEG。
///
/// 为什么：在这台 iPhone 上实测 Dart 逐像素编码 800x800 JPEG 要 ~2 秒
/// （package:image 要 4 秒），而系统 WebKit 的 canvas.toDataURL('image/jpeg')
/// 走原生编码，只要几十毫秒。做法：
///   ui.Image --(引擎原生 PNG 编码)--> PNG 字节 --base64--> WKWebView canvas
///   --> toDataURL('image/jpeg', quality) --> base64 解码得到 JPEG。
/// 用 HeadlessInAppWebView 在后台预热（打开裁剪页时就开始），点确认时直接可用。
/// 任何一步失败都返回 null，调用方退回 Dart 编码器，不影响功能。
class NativeJpegEncoder {
  NativeJpegEncoder._();

  static HeadlessInAppWebView? _headless;
  static InAppWebViewController? _ctrl;
  static Completer<void>? _ready;
  static bool _starting = false;

  /// 提前预热。打开裁剪页时调用，到用户点确认时通常已经就绪。
  static void warmUp() {
    if (_ctrl != null || _starting) return;
    _starting = true;
    _ready = Completer<void>();
    final completer = _ready!;
    final h = HeadlessInAppWebView(
      initialData: InAppWebViewInitialData(
          data: '<!DOCTYPE html><html><body></body></html>'),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
      ),
      onWebViewCreated: (controller) {
        _ctrl = controller;
      },
      onLoadStop: (controller, url) {
        if (!completer.isCompleted) completer.complete();
      },
    );
    _headless = h;
    unawaited(h.run().catchError((_) {
      _starting = false;
      if (!completer.isCompleted) completer.complete();
    }));
  }

  static Future<InAppWebViewController?> _ensureReady() async {
    if (!_starting) warmUp();
    final r = _ready;
    if (r != null && !r.isCompleted) {
      try {
        await r.future.timeout(const Duration(seconds: 6));
      } catch (_) {}
    }
    return _ctrl;
  }

  /// 把 [img] 编成 JPEG 字节；失败返回 null（调用方退回 Dart 编码）。
  static Future<Uint8List?> encode(ui.Image img, {double quality = 0.85}) async {
    try {
      final ctrl = await _ensureReady();
      if (ctrl == null) return null;
      // 引擎原生 PNG 编码（很快）
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) return null;
      final pngB64 = base64Encode(
          png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes));
      final res = await ctrl.callAsyncJavaScript(
        functionBody: r'''
          const url = await new Promise((resolve, reject) => {
            const image = new Image();
            image.onload = () => {
              const canvas = document.createElement('canvas');
              canvas.width = image.width;
              canvas.height = image.height;
              const ctx = canvas.getContext('2d');
              ctx.drawImage(image, 0, 0);
              resolve(canvas.toDataURL('image/jpeg', q));
            };
            image.onerror = () => reject(new Error('image decode failed'));
            image.src = 'data:image/png;base64,' + pngB64;
          });
          return url.substring(url.indexOf(',') + 1);
        ''',
        arguments: {'pngB64': pngB64, 'q': quality},
      );
      final v = res?.value;
      if (v is String && v.isNotEmpty) {
        return base64Decode(v);
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
