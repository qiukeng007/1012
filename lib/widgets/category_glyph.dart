import 'package:flutter/material.dart';

/// 分类图标：上三角 + 左下方形 + 右下圆形。
///
/// 不用 Icon(Icons.category)：MaterialIcons 字体在 release/tree-shake 或
/// Shorebird 补丁后可能和代码不一致，导致图标变空白。这里直接用 Canvas 画，
/// 任何版本、任何平台都一定显示。
class CategoryGlyph extends StatelessWidget {
  final double size;
  final Color color;

  const CategoryGlyph({
    super.key,
    this.size = 14,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(size, size),
      painter: _CategoryGlyphPainter(color),
    );
  }
}

class _CategoryGlyphPainter extends CustomPainter {
  final Color color;

  _CategoryGlyphPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final paint = Paint()
      ..color = color
      ..isAntiAlias = true
      ..style = PaintingStyle.fill;

    // 顶部三角
    final triangle = Path()
      ..moveTo(w * 0.50, 0)
      ..lineTo(w * 0.04, h * 0.50)
      ..lineTo(w * 0.96, h * 0.50)
      ..close();
    canvas.drawPath(triangle, paint);

    // 左下方形
    final rect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, h * 0.58, w * 0.42, h * 0.42),
      Radius.circular(w * 0.06),
    );
    canvas.drawRRect(rect, paint);

    // 右下圆形
    canvas.drawCircle(
      Offset(w * 0.76, h * 0.79),
      w * 0.21,
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _CategoryGlyphPainter oldDelegate) =>
      oldDelegate.color != color;
}