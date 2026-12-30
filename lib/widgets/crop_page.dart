import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import '../utils/fast_jpeg.dart';
import '../utils/native_jpeg.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/image_quality.dart';
import '../services/config_service.dart';
import '../services/mode_service.dart';
import '../services/usage_log_service.dart';

/// 裁剪 — 拖动选框，等比映射
class CropPage extends StatefulWidget {
  /// 诊断用：上一次加载+确认各步耗时（毫秒），给换图后顶部提示显示
  static String lastTiming = '';
  final String imagePath;
  const CropPage({super.key, required this.imagePath});
  @override
  State<CropPage> createState() => _CropPageState();
}

class _CropPageState extends State<CropPage> {
  bool _busy = false;
  double _cropW = 0, _cropX = -1, _cropY = -1;
  double _scale = 1.0;
  double _baseScale = 1.0;
  img.Image? _src;
  Rect _imgRect = Rect.zero;
  bool _loaded = false;
  String? _failReason;
  /// 旋转后显示的是新写出来的临时文件（裁剪计算仍按 _src，保持一致）
  String? _displayPath;
  /// iOS：原生解码得到的当前图（旋转后被替换）
  ui.Image? _uiSrc;
  /// iOS：旋转后的预览 PNG（没旋转时为空 → 显示原图）
  Uint8List? _displayBytes;
  int _loadMs = 0;
  bool _rotating = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _uiSrc?.dispose();
    super.dispose();
  }

  /// iOS：用 Flutter 原生图像引擎解码（快）。Dart 的 img.decodeImage 在 iPhone 上实测 9.5 秒！
  Future<void> _loadIos() async {
    // 提前预热系统 WebKit 编码器（到点确认时已就绪）
    NativeJpegEncoder.warmUp();
    final swL = Stopwatch()..start();
    String? failReason;
    try {
      final bytes = await File(widget.imagePath).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      _uiSrc = frame.image;
    } catch (e) {
      failReason = '解码时出错：$e';
    }
    _loadMs = swL.elapsedMilliseconds;
    _failReason = failReason;
    if (mounted) setState(() => _loaded = true);
  }

  /// iOS：原生画布旋转 90°（不走 Dart copyRotate/encodeJpg，那俩在 iPhone 上很慢）。
  Future<void> _rotateIos(int dir) async {
    final cur = _uiSrc;
    if (_busy || _rotating || cur == null) return;
    setState(() => _rotating = true);
    try {
      final rad = dir * 90 * math.pi / 180;
      final outW = dir.isOdd ? cur.height : cur.width;
      final outH = dir.isOdd ? cur.width : cur.height;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.translate(outW / 2, outH / 2);
      canvas.rotate(rad);
      canvas.drawImage(cur, Offset(-cur.width / 2, -cur.height / 2),
          Paint()..filterQuality = FilterQuality.high);
      final picture = recorder.endRecording();
      final rotated = await picture.toImage(outW, outH);
      picture.dispose();
      final data = await rotated.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('旋转图片编码失败');
      final png = Uint8List.fromList(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
      if (!mounted) {
        rotated.dispose();
        return;
      }
      final old = _uiSrc;
      setState(() {
        _uiSrc = rotated;
        _displayBytes = png;
        _scale = 1.0;
        _baseScale = 1.0;
        _cropX = -1;
        _cropY = -1;
      });
      old?.dispose();
    } catch (e) {
      if (mounted) await _showRotateFailed(e);
    } finally {
      if (mounted) setState(() => _rotating = false);
    }
  }

  bool get _hasImg => Platform.isIOS ? _uiSrc != null : _src != null;
  int get _curW => Platform.isIOS ? (_uiSrc?.width ?? 0) : (_src?.width ?? 0);
  int get _curH => Platform.isIOS ? (_uiSrc?.height ?? 0) : (_src?.height ?? 0);


  Future<void> _load() async {
    if (Platform.isIOS) {
      await _loadIos();
      return;
    }
    final swL = Stopwatch()..start();
    img.Image? decoded;
    List<int> bytes = const [];
    String? failReason;
    try {
      bytes = await File(widget.imagePath).readAsBytes();
    } catch (e) {
      failReason = '读不到这张照片的文件：$e';
    }
    if (failReason == null) {
      try {
        decoded = ImageQuality.tryDecode(bytes);
      } catch (e) {
        decoded = null;
        failReason = '解码时出错：$e';
      }
      if (decoded == null && failReason == null) {
        failReason = ImageQuality.unreadableReason(bytes, label: '这张照片');
      }
    }
    _src = decoded;
    _loadMs = swL.elapsedMilliseconds;
    _failReason = failReason;
    if (mounted) setState(() => _loaded = true);
  }

  /// 照片在本机解不开时的提示：文字可一键复制，并且不会卡死在裁剪页。
  Future<void> _showUnreadable() async {
    final detail =
        '${_failReason ?? '这张照片在本机解不开。'}\n\n文件：${widget.imagePath}';
    final back = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('这张照片打不开', style: TextStyle(fontSize: 16)),
        content: SingleChildScrollView(
          child: SelectableText(detail, style: const TextStyle(fontSize: 13)),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: detail));
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('返回重选'),
          ),
        ],
      ),
    );
    if (back == true && mounted) Navigator.pop(context);
  }

  /// 旋转 90°：[dir] = 1 右转、-1 左转。
  /// 直接把像素转过去（而不是只转显示），这样裁剪框的坐标换算完全不用改。
  Future<void> _rotate(int dir) async {
    if (Platform.isIOS) {
      await _rotateIos(dir);
      return;
    }
    if (_busy || _rotating || _src == null) return;
    setState(() => _rotating = true);
    try {
      final rotated = img.copyRotate(_src!, dir * 90);
      final jpg = img.encodeJpg(rotated, quality: 92);
      final out = File(
          '${Directory.systemTemp.path}/rot_${DateTime.now().millisecondsSinceEpoch}.jpg');
      await out.writeAsBytes(jpg);
      final old = _displayPath;
      if (!mounted) return;
      setState(() {
        _src = rotated;
        _displayPath = out.path;
        // 旋转后尺寸变了：缩放复位、裁剪框重新居中
        _scale = 1.0;
        _baseScale = 1.0;
        _cropX = -1;
        _cropY = -1;
      });
      // 清掉上一张旋转出来的临时文件
      if (old != null) {
        try {
          File(old).delete();
        } catch (_) {}
      }
    } catch (e) {
      if (mounted) await _showRotateFailed(e);
    } finally {
      if (mounted) setState(() => _rotating = false);
    }
  }

  /// 旋转出错：原因可一键复制（旋转失败不改动照片）
  Future<void> _showRotateFailed(Object e) async {
    final detail = '旋转这张照片时出错（照片没有改动）。\n\n'
        '照片：${widget.imagePath}\n'
        '错误：$e';
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('旋转失败', style: TextStyle(fontSize: 16)),
        content: SingleChildScrollView(
          child: SelectableText(detail, style: const TextStyle(fontSize: 13)),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: detail));
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('复制'),
          ),
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('知道了')),
        ],
      ),
    );
  }

  double get _topPad => MediaQuery.of(context).padding.top + kToolbarHeight;

  Rect _computeImgRect(double bw, double bh) {
    if (_curW <= 0 || _curH <= 0) return Rect.zero;
    final a = _curW / _curH;
    final va = bw / bh.clamp(1, double.infinity);
    double iw, ih;
    if (a > va) { iw = bw; ih = iw / a; }
    else { ih = bh; iw = ih * a; }
    return Rect.fromLTWH((bw - iw) / 2, (bh - ih) / 2, iw, ih);
  }

  Future<void> _done() async {
    if (Platform.isIOS) {
      await _doneIos();
      return;
    }
    if (_busy || _src == null) return;
    setState(() => _busy = true);
    try {
      final bw = MediaQuery.of(context).size.width;
      final bh = MediaQuery.of(context).size.height - _topPad;
      final ir = _computeImgRect(bw, bh);
      // 缩放后图片显示区域
      final scaledW = ir.width * _scale;
      final scaledH = ir.height * _scale;
      final scaledLeft = ir.left - (scaledW - ir.width) / 2;
      final scaledTop = ir.top - (scaledH - ir.height) / 2;
      final sx = ((_cropX - scaledLeft) / scaledW * _src!.width).round().clamp(0, _src!.width - 1);
      final sy = ((_cropY - scaledTop) / scaledH * _src!.height).round().clamp(0, _src!.height - 1);
      final sw = (_cropW / scaledW * _src!.width).round().clamp(1, _src!.width - sx);
      final sh = (_cropW / scaledH * _src!.height).round().clamp(1, _src!.height - sy);

      final swD = Stopwatch()..start();
      final cropped = img.copyCrop(_src!, sx, sy, sw, sh);
      final tCrop = swD.elapsedMilliseconds;
      final resized = img.copyResize(cropped, width: 800, height: 800);
      final tResize = swD.elapsedMilliseconds;
      final jpg = img.encodeJpg(resized, quality: 85);
      final tEnc = swD.elapsedMilliseconds;
      // 空白照片就地拦下：这种图提交上去，会把银豹里原本正常的商品照片覆盖成空白。
      // 注意：这里直接判断内存里的图，不再解码刚编码出来的 JPEG
      // （个别机型上重新解码自己的 JPEG 会失败，导致误报「无法解析」）。
      final blank = ImageQuality.blankImageReason(resized,
          label: '裁剪后的照片', byteSize: jpg.length);
      final tBlank = swD.elapsedMilliseconds;
      if (blank != null) {
        final useAnyway = mounted ? await _showBlankDialog(blank) : false;
        if (!useAnyway) {
          if (mounted) setState(() => _busy = false);
          return;
        }
      }
      final out = File('${Directory.systemTemp.path}/crop_${DateTime.now().millisecondsSinceEpoch}.jpg');
      await out.writeAsBytes(jpg);
      final tWrite = swD.elapsedMilliseconds;
      CropPage.lastTiming =
          '载${_loadMs} 裁$tCrop 缩${tResize - tCrop} 码${tEnc - tResize} 空${tBlank - tEnc} 写${tWrite - tBlank} 共${_loadMs + tWrite}ms';
      // 同时把耗时当作一条使用记录传到服务器（动作：「裁剪诊断 …」），远程可直接读
      unawaited(_reportTiming(CropPage.lastTiming));
      if (mounted) Navigator.pop(context, out.path);
    } catch (e, st) {
      // 裁剪本来就没成功过：以前这里会悄悄拿「没裁剪的原图」去提交，
      // 现在改成把原因原样摆出来（可复制），不做静默替换。
      if (!mounted) return;
      setState(() => _busy = false);
      await _showCropFailed(e, st);
    }
  }

  /// 裁剪出错：原因可一键复制，留在裁剪页让用户重选或返回。
  /// iOS 确认：原生画布裁剪 → 原生读回像素 → 自研快速 JPEG 编码（不走 package:image）。
  Future<void> _doneIos() async {
    if (_busy || _uiSrc == null) return;
    setState(() => _busy = true);
    try {
      final bw = MediaQuery.of(context).size.width;
      final bh = MediaQuery.of(context).size.height - _topPad;
      final ir = _computeImgRect(bw, bh);
      final src = _uiSrc!;
      final scaledW = ir.width * _scale;
      final scaledH = ir.height * _scale;
      final scaledLeft = ir.left - (scaledW - ir.width) / 2;
      final scaledTop = ir.top - (scaledH - ir.height) / 2;
      final sx = ((_cropX - scaledLeft) / scaledW * src.width)
          .round()
          .clamp(0, src.width - 1);
      final sy = ((_cropY - scaledTop) / scaledH * src.height)
          .round()
          .clamp(0, src.height - 1);
      final sw = (_cropW / scaledW * src.width).round().clamp(1, src.width - sx);
      final sh =
          (_cropW / scaledH * src.height).round().clamp(1, src.height - sy);
      final swD = Stopwatch()..start();
      const outSize = 800;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final paint = Paint()..filterQuality = FilterQuality.high;
      canvas.scale(outSize / sw, outSize / sh);
      canvas.translate(-sx.toDouble(), -sy.toDouble());
      canvas.drawImage(src, Offset.zero, paint);
      final picture = recorder.endRecording();
      final cropped = await picture.toImage(outSize, outSize);
      picture.dispose();
      final tCanvas = swD.elapsedMilliseconds;
      final rgbaData = await cropped.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgbaData == null) {
        cropped.dispose();
        throw StateError('裁剪图片生成失败');
      }
      final rgba = rgbaData.buffer
          .asUint8List(rgbaData.offsetInBytes, rgbaData.lengthInBytes);
      final tRead = swD.elapsedMilliseconds;
      // 先试系统 WebKit 原生 JPEG 编码（快）；拿不到就退回 Dart 编码器（约 2 秒）
      final nativeJpg = await NativeJpegEncoder.encode(cropped, quality: 0.85);
      cropped.dispose();
      Uint8List jpg;
      String encKind;
      if (nativeJpg != null && nativeJpg.length > 1000) {
        jpg = nativeJpg;
        encKind = 'N';
      } else {
        encKind = 'D';
        jpg = encodeJpegFast(rgba, outSize, outSize, quality: 85);
        // 超过 512KB（入队压缩阈值）→ 当场降质重编，保证后面入队时不用再压（不用再解码）
        if (jpg.length >= 512 * 1024) {
          for (final q in const [75, 65, 55, 45]) {
            jpg = encodeJpegFast(rgba, outSize, outSize, quality: q);
            if (jpg.length < 512 * 1024) break;
          }
        }
      }
      final tEnc = swD.elapsedMilliseconds;
      final blank = blankRgbaReason(rgba, outSize, outSize,
          label: '裁剪后的照片', byteSize: jpg.length);
      final tBlank = swD.elapsedMilliseconds;
      if (blank != null) {
        final useAnyway = mounted ? await _showBlankDialog(blank) : false;
        if (!useAnyway) {
          if (mounted) setState(() => _busy = false);
          return;
        }
      }
      final out = File(
          '${Directory.systemTemp.path}/crop_${DateTime.now().millisecondsSinceEpoch}.jpg');
      await out.writeAsBytes(jpg);
      final tWrite = swD.elapsedMilliseconds;
      CropPage.lastTiming =
          '载${_loadMs} 画$tCanvas 读${tRead - tCanvas} 码$encKind${tEnc - tRead} 空${tBlank - tEnc} 写${tWrite - tBlank} 共${_loadMs + tWrite}ms';
      unawaited(_reportTiming(CropPage.lastTiming));
      if (mounted) Navigator.pop(context, out.path);
    } catch (e, st) {
      if (!mounted) return;
      setState(() => _busy = false);
      await _showCropFailed(e, st);
    }
  }

  /// 诊断：把「载/裁/缩/码/空/写」耗时写成一条使用记录上传到服务器，方便远程读取真实耗时。
  Future<void> _reportTiming(String timing) async {
    // 只 iOS 上报（给远程诊断 iOS 卡顿用）；安卓不往使用记录里写诊断行
    if (!Platform.isIOS) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await ModeService.instance.ensureLoaded();
      final cfg = await ConfigService().loadRestockConfig();
      final operator = cfg.operatorName.trim();
      if (operator.isEmpty) return;
      String account = '';
      String employee = '';
      String password = '';
      String method = 'job';
      if (ModeService.instance.isStoreMode) {
        final configs = await ConfigService().loadConfigs();
        final c =
            configs.where((e) => e.enabled).firstOrNull ?? configs.firstOrNull;
        if (c == null) return;
        account = c.account.trim();
        employee = c.cashierJobNumber.trim();
        password = c.password;
        method = c.loginMethod;
      } else {
        account = (prefs.getString('login_account') ?? '').trim();
        employee = (prefs.getString('login_employee') ?? '').trim();
        password = prefs.getString('login_password') ?? '';
        method = prefs.getString('login_method') ?? 'job';
      }
      if (account.isEmpty) return;
      await UsageLogService.instance.report(
        account: account,
        employee: employee,
        password: password,
        operator: operator,
        event: '裁剪诊断 $timing',
        loginMethod: method,
        registerDevice: false,
      );
    } catch (_) {}
  }

  Future<void> _showCropFailed(Object e, StackTrace st) async {
    final detail = '裁剪这张照片时出错，没有生成新照片（也没有提交任何东西）。\n\n'
        '照片：${widget.imagePath}\n'
        '裁剪框：x=${_cropX.toStringAsFixed(0)} y=${_cropY.toStringAsFixed(0)} '
        '边长=${_cropW.toStringAsFixed(0)} 缩放=${_scale.toStringAsFixed(2)}\n'
        '原图尺寸：${_curW <= 0 ? '未加载' : '${_curW}x${_curH}'}\n'
        '错误：$e\n'
        '位置：${st.toString().split('\n').take(3).join(' | ')}\n\n'
        '可以先返回，重新拍一张或换一张相册里的图片再试。';
    final back = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('裁剪失败', style: TextStyle(fontSize: 16)),
        content: SingleChildScrollView(
          child: SelectableText(detail, style: const TextStyle(fontSize: 13)),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: detail));
              if (ctx.mounted) Navigator.pop(ctx, false);
            },
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('返回重选'),
          ),
        ],
      ),
    );
    if (back == true && mounted) Navigator.pop(context);
  }

  /// 空白照片提示：取证文字可一键复制。
  /// 返回 true = 用户选择「仍然使用这张图」，false = 回裁剪页重拍/重选（默认不提交）。
  Future<bool> _showBlankDialog(String detail) async {
    final use = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('这张照片是空白的', style: TextStyle(fontSize: 16)),
        content: SingleChildScrollView(
          child: SelectableText(detail, style: const TextStyle(fontSize: 13)),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: detail));
              if (ctx.mounted) Navigator.pop(ctx, false);
            },
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('返回重拍'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('仍然使用'),
          ),
        ],
      ),
    );
    return use == true;
  }

  @override
  Widget build(BuildContext context) {
    final sw = MediaQuery.of(context).size.width;
    final bh = MediaQuery.of(context).size.height - _topPad;
    if (_cropW == 0) _cropW = sw - 80;
    _imgRect = _computeImgRect(sw, bh);
    if (_cropX < 0) { _cropX = (sw - _cropW) / 2; _cropY = (bh - _cropW) / 2; }

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black, foregroundColor: Colors.white,
        title: const Text('裁剪 (拖动选框)'),
        actions: [
          IconButton(
            tooltip: '向左转 90°',
            onPressed: (_busy || _rotating || !_loaded || !_hasImg)
                ? null
                : () => _rotate(-1),
            icon: const Icon(Icons.rotate_left),
            color: Colors.white,
          ),
          IconButton(
            tooltip: '向右转 90°',
            onPressed: (_busy || _rotating || !_loaded || !_hasImg)
                ? null
                : () => _rotate(1),
            icon: const Icon(Icons.rotate_right),
            color: Colors.white,
          ),
          TextButton(
            onPressed: (_busy || !_loaded) ? null : _done,
            child: Text(_busy ? '…' : '确认 ✓',
                style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : (!_hasImg
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.broken_image_outlined,
                          color: Colors.white70, size: 56),
                      const SizedBox(height: 12),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 24),
                        child: Text('这张照片在本机打不开，不能裁剪',
                            style: TextStyle(color: Colors.white, fontSize: 15)),
                      ),
                      const SizedBox(height: 12),
                      FilledButton(
                        onPressed: _showUnreadable,
                        child: const Text('查看原因 / 复制'),
                      ),
                    ],
                  ),
                )
              : LayoutBuilder(builder: (_, c) {
              return GestureDetector(
                onScaleStart: (_) => _baseScale = _scale,
                onScaleUpdate: (d) {
                  setState(() {
                    if (d.pointerCount >= 2) {
                      _scale = (_baseScale * d.scale).clamp(0.5, 4.0);
                    } else {
                      _cropX = (_cropX + d.focalPointDelta.dx).clamp(0.0, c.maxWidth - _cropW);
                      _cropY = (_cropY + d.focalPointDelta.dy).clamp(0.0, c.maxHeight - _cropW);
                    }
                  });
                },
                child: Stack(
                  children: [
                    Transform.scale(
                      scale: _scale,
                      alignment: Alignment.center,
                      child: _displayBytes != null
                          ? Image.memory(_displayBytes!,
                              fit: BoxFit.contain,
                              width: c.maxWidth,
                              height: c.maxHeight,
                              gaplessPlayback: true)
                          : Image.file(File(_displayPath ?? widget.imagePath),
                              fit: BoxFit.contain,
                              width: c.maxWidth,
                              height: c.maxHeight),
                    ),
                    CustomPaint(
                      size: Size(c.maxWidth, c.maxHeight),
                      painter: _Mask(Rect.fromLTWH(_cropX, _cropY, _cropW, _cropW)),
                    ),
                    if (_busy || _rotating)
                      const Center(
                          child:
                              CircularProgressIndicator(color: Colors.white)),
                  ],
                ),
              );
            })),
    );
  }
}

class _Mask extends CustomPainter {
  final Rect crop;
  _Mask(this.crop);
  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTWH(0, 0, size.width, size.height);
    canvas.drawPath(Path.combine(PathOperation.difference, Path()..addRect(r), Path()..addRect(crop)), Paint()..color = Colors.black54);
    canvas.drawRect(crop, Paint()..color = Colors.white..style = PaintingStyle.stroke..strokeWidth = 2.0);
  }
  @override
  bool shouldRepaint(_Mask old) => old.crop != crop;
}
