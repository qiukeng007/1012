/// 纯 Dart 的轻量基线 JPEG 编码器（YCbCr 4:2:0、标准霍夫曼表、JFIF）。
///
/// 为什么要自己写：`package:image` 的 `encodeJpg` 在 iPhone 上要 4 秒多
/// （逐像素用对象 / List 访问，AOT 下分配开销极大）；这个实现只用
/// Uint8List / Float64List / Int32List 预分配缓冲，800x800 的图几十毫秒就编完。
/// 另附 `blankRgbaReason`：直接对 RGBA 像素做空白照片判断（不建 Image 对象）。
/// 输出是标准 baseline JPEG，兼容所有常见解码器。
library;

import 'dart:math' as math;
import 'dart:typed_data';

const List<int> _ZZ = [
  0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, //
  12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28, //
  35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, //
  58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63, //
];

const List<int> _YQT = [
  16, 11, 10, 16, 24, 40, 51, 61, //
  12, 12, 14, 19, 26, 58, 60, 55, //
  14, 13, 16, 24, 40, 57, 69, 56, //
  14, 17, 22, 29, 51, 87, 80, 62, //
  18, 22, 37, 56, 68, 109, 103, 77, //
  24, 35, 55, 64, 81, 104, 113, 92, //
  49, 64, 78, 87, 103, 121, 120, 101, //
  72, 92, 95, 98, 112, 100, 103, 99, //
];

const List<int> _UVQT = [
  17, 18, 24, 47, 99, 99, 99, 99, //
  18, 21, 26, 66, 99, 99, 99, 99, //
  24, 26, 56, 99, 99, 99, 99, 99, //
  47, 66, 99, 99, 99, 99, 99, 99, //
  99, 99, 99, 99, 99, 99, 99, 99, //
  99, 99, 99, 99, 99, 99, 99, 99, //
  99, 99, 99, 99, 99, 99, 99, 99, //
  99, 99, 99, 99, 99, 99, 99, 99, //
];

const List<double> _AASF = [
  1.0, 1.387039845, 1.306562965, 1.175875602, //
  1.0, 0.785694958, 0.541196100, 0.275899379, //
];

const List<int> _STD_DC_LUM_NR = [
  0, 0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0 //
];
const List<int> _STD_DC_LUM_VAL = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
const List<int> _STD_AC_LUM_NR = [
  0, 0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d //
];
const List<int> _STD_AC_LUM_VAL = [
  0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, //
  0x13, 0x51, 0x61, 0x07, 0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, //
  0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0, 0x24, 0x33, 0x62, 0x72, //
  0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28, //
  0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, //
  0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, //
  0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, //
  0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, //
  0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, //
  0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, //
  0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, //
  0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2, //
  0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, //
  0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa, //
];
const List<int> _STD_DC_CHR_NR = [
  0, 0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0 //
];
const List<int> _STD_DC_CHR_VAL = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
const List<int> _STD_AC_CHR_NR = [
  0, 0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77 //
];
const List<int> _STD_AC_CHR_VAL = [
  0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, //
  0x51, 0x07, 0x61, 0x71, 0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, //
  0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0, 0x15, 0x62, 0x72, 0xd1, //
  0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26, //
  0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, //
  0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, //
  0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, //
  0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87, //
  0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, //
  0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, //
  0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7, //
  0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, //
  0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, //
  0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa, //
];

class _BitWriter {
  Uint8List _buf;
  int _pos = 0;
  int _bitBuf = 0;
  int _bitCnt = 0;

  _BitWriter(int initialCapacity) : _buf = Uint8List(initialCapacity);

  void _grow(int need) {
    var cap = _buf.length * 2;
    while (cap < _pos + need) {
      cap *= 2;
    }
    final nb = Uint8List(cap);
    nb.setRange(0, _pos, _buf);
    _buf = nb;
  }

  void byte(int b) {
    if (_pos >= _buf.length) _grow(1);
    _buf[_pos++] = b;
  }

  void bytes(List<int> b) {
    if (_pos + b.length > _buf.length) _grow(b.length);
    _buf.setRange(_pos, _pos + b.length, b);
    _pos += b.length;
  }

  void bits(int value, int len) {
    if (len == 0) return;
    _bitBuf = (_bitBuf << len) | (value & ((1 << len) - 1));
    _bitCnt += len;
    while (_bitCnt >= 8) {
      _bitCnt -= 8;
      final b = (_bitBuf >> _bitCnt) & 0xFF;
      if (_pos >= _buf.length) _grow(1);
      _buf[_pos++] = b;
      if (b == 0xFF) {
        if (_pos >= _buf.length) _grow(1);
        _buf[_pos++] = 0;
      }
    }
    _bitBuf &= (1 << _bitCnt) - 1;
  }

  void flushBits() {
    if (_bitCnt > 0) {
      bits((1 << (8 - _bitCnt)) - 1, 8 - _bitCnt);
    }
  }

  Uint8List toBytes() {
    final out = Uint8List(_pos);
    out.setRange(0, _pos, _buf);
    return out;
  }
}

/// 把 RGBA 像素（每像素 4 字节，长度 = width*height*4）编码成 JPEG 字节。
/// width/height 不要求是 16 的倍数（边缘自动取最近像素补齐）。
Uint8List encodeJpegFast(
  Uint8List rgba,
  int width,
  int height, {
  int quality = 85,
}) {
  final q = quality.clamp(1, 100).toInt();
  final sf = q < 50 ? (5000 ~/ q) : (200 - 2 * q);

  final fdtY = Float64List(64);
  final fdtUV = Float64List(64);
  final qtY = Uint8List(64); // 自然顺序量化表
  final qtUV = Uint8List(64);
  for (var i = 0; i < 64; i++) {
    var y = ((_YQT[i] * sf + 50) / 100).floor();
    if (y < 1) {
      y = 1;
    } else if (y > 255) {
      y = 255;
    }
    qtY[i] = y;
    var u = ((_UVQT[i] * sf + 50) / 100).floor();
    if (u < 1) {
      u = 1;
    } else if (u > 255) {
      u = 255;
    }
    qtUV[i] = u;
  }
  for (var row = 0; row < 8; row++) {
    for (var col = 0; col < 8; col++) {
      final k = row * 8 + col;
      fdtY[k] = 1.0 / (qtY[k] * _AASF[row] * _AASF[col] * 8.0);
      fdtUV[k] = 1.0 / (qtUV[k] * _AASF[row] * _AASF[col] * 8.0);
    }
  }

  // 霍夫曼码表（扁平数组：symbol -> code / len）
  final dcCodeY = Int32List(16), dcLenY = Int32List(16);
  final acCodeY = Int32List(256), acLenY = Int32List(256);
  final dcCodeUV = Int32List(16), dcLenUV = Int32List(16);
  final acCodeUV = Int32List(256), acLenUV = Int32List(256);
  _buildHuff(_STD_DC_LUM_NR, _STD_DC_LUM_VAL, dcCodeY, dcLenY);
  _buildHuff(_STD_AC_LUM_NR, _STD_AC_LUM_VAL, acCodeY, acLenY);
  _buildHuff(_STD_DC_CHR_NR, _STD_DC_CHR_VAL, dcCodeUV, dcLenUV);
  _buildHuff(_STD_AC_CHR_NR, _STD_AC_CHR_VAL, acCodeUV, acLenUV);

  // RGB -> YUV 定点表（和标准 libjpeg 一致）
  final t = Int32List(2048);
  for (var i = 0; i < 256; i++) {
    t[i] = 19595 * i;
    t[i + 256] = 38470 * i;
    t[i + 512] = 7471 * i + 0x8000;
    t[i + 768] = -11059 * i;
    t[i + 1024] = -21709 * i;
    t[i + 1280] = 32768 * i + 0x807FFF;
    t[i + 1536] = -27439 * i;
    t[i + 1792] = -5329 * i;
  }

  final out = _BitWriter((width * height) ~/ 2 + 8192);

  // ---- 头部 ----
  // SOI
  out.byte(0xFF);
  out.byte(0xD8);
  // APP0 JFIF
  out.bytes(const [
    0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, //
    0x00, 0x01, 0x00, 0x01, 0x00, 0x00, //
  ]);
  // DQT（两张表，按 zigzag 顺序写）
  out.byte(0xFF);
  out.byte(0xDB);
  out.byte(0x00);
  out.byte(0x84); // 长度 132
  out.byte(0x00); // 表 0 (Y)
  for (var z = 0; z < 64; z++) {
    out.byte(qtY[_ZZ[z]]);
  }
  out.byte(0x01); // 表 1 (UV)
  for (var z = 0; z < 64; z++) {
    out.byte(qtUV[_ZZ[z]]);
  }
  // SOF0：3 个分量，Y 2x2 采样（4:2:0），UV 1x1
  out.byte(0xFF);
  out.byte(0xC0);
  out.byte(0x00);
  out.byte(0x11);
  out.byte(0x08);
  out.byte((height >> 8) & 0xFF);
  out.byte(height & 0xFF);
  out.byte((width >> 8) & 0xFF);
  out.byte(width & 0xFF);
  out.byte(0x03);
  out.byte(0x01);
  out.byte(0x22);
  out.byte(0x00);
  out.byte(0x02);
  out.byte(0x11);
  out.byte(0x01);
  out.byte(0x03);
  out.byte(0x11);
  out.byte(0x01);
  // DHT
  out.byte(0xFF);
  out.byte(0xC4);
  out.byte(0x01);
  out.byte(0xA2);
  _writeDht(out, 0x00, _STD_DC_LUM_NR, _STD_DC_LUM_VAL);
  _writeDht(out, 0x10, _STD_AC_LUM_NR, _STD_AC_LUM_VAL);
  _writeDht(out, 0x01, _STD_DC_CHR_NR, _STD_DC_CHR_VAL);
  _writeDht(out, 0x11, _STD_AC_CHR_NR, _STD_AC_CHR_VAL);
  // SOS
  out.bytes(const [
    0xFF, 0xDA, 0x00, 0x0C, 0x03, 0x01, 0x00, 0x02, 0x11, 0x03, 0x11, 0x00, //
    0x3F, 0x00, //
  ]);

  // ---- 扫描数据 ----
  final blk = Float64List(64);
  final zz = Int32List(64);
  final blkU = Float64List(64);
  final blkV = Float64List(64);
  var dcY = 0, dcU = 0, dcV = 0;

  final mcuCols = (width + 15) >> 4;
  final mcuRows = (height + 15) >> 4;
  final maxX = width - 1;
  final maxY = height - 1;

  for (var my = 0; my < mcuRows; my++) {
    final y0 = my << 4;
    for (var mx = 0; mx < mcuCols; mx++) {
      final x0 = mx << 4;
      // 4 个 Y 块：(0,0) (8,0) (0,8) (8,8)
      for (var b = 0; b < 4; b++) {
        final by = y0 + ((b >= 2) ? 8 : 0);
        final bx = x0 + ((b & 1) == 1 ? 8 : 0);
        for (var row = 0; row < 8; row++) {
          var yy = by + row;
          if (yy > maxY) yy = maxY;
          final off = row << 3;
          final rowBase = yy * width;
          for (var col = 0; col < 8; col++) {
            var xx = bx + col;
            if (xx > maxX) xx = maxX;
            final i = (rowBase + xx) << 2;
            final r = rgba[i], g = rgba[i + 1], bl = rgba[i + 2];
            blk[off + col] =
                ((t[r] + t[g + 256] + t[bl + 512]) >> 16) - 128.0;
          }
        }
        dcY = _encodeBlock(out, blk, zz, dcY, fdtY, dcCodeY, dcLenY, acCodeY,
            acLenY);
      }

      // 色度：16x16 区域做 2x2 平均 → 8x8 Cb / Cr
      for (var cy = 0; cy < 8; cy++) {
        final yy0 = (y0 + (cy << 1));
        final yy1 = yy0 + 1 <= maxY ? yy0 + 1 : maxY;
        final ya = (yy0 > maxY ? maxY : yy0);
        for (var cx = 0; cx < 8; cx++) {
          final xx0 = (x0 + (cx << 1));
          final xx1 = xx0 + 1 <= maxX ? xx0 + 1 : maxX;
          final xa = (xx0 > maxX ? maxX : xx0);
          final i00 = (ya * width + xa) << 2;
          final i10 = (ya * width + xx1) << 2;
          final i01 = (yy1 * width + xa) << 2;
          final i11 = (yy1 * width + xx1) << 2;
          var su = 0, sv = 0;
          for (var k = 0; k < 4; k++) {
            final i = k == 0 ? i00 : (k == 1 ? i10 : (k == 2 ? i01 : i11));
            final r = rgba[i], g = rgba[i + 1], bl = rgba[i + 2];
            su += (t[r + 768] + t[g + 1024] + t[bl + 1280]) >> 16;
            sv += (t[r + 1280] + t[g + 1536] + t[bl + 1792]) >> 16;
          }
          final off = (cy << 3) + cx;
          blkU[off] = (su >> 2) - 128.0;
          blkV[off] = (sv >> 2) - 128.0;
        }
      }
      dcU = _encodeBlock(out, blkU, zz, dcU, fdtUV, dcCodeUV, dcLenUV,
          acCodeUV, acLenUV);
      dcV = _encodeBlock(out, blkV, zz, dcV, fdtUV, dcCodeUV, dcLenUV,
          acCodeUV, acLenUV);
    }
  }

  out.flushBits();
  out.byte(0xFF);
  out.byte(0xD9); // EOI
  return out.toBytes();
}

void _buildHuff(List<int> nrCodes, List<int> values, Int32List code,
    Int32List len) {
  var codeValue = 0;
  var pos = 0;
  for (var k = 1; k <= 16; k++) {
    for (var j = 0; j < nrCodes[k]; j++) {
      final symbol = values[pos++];
      code[symbol] = codeValue;
      len[symbol] = k;
      codeValue++;
    }
    codeValue <<= 1;
  }
}

void _writeDht(_BitWriter out, int tableClassId, List<int> nrCodes,
    List<int> values) {
  out.byte(tableClassId);
  for (var i = 1; i <= 16; i++) {
    out.byte(nrCodes[i]);
  }
  for (final v in values) {
    out.byte(v);
  }
}

/// AAN 正变换 + 量化（按 zigzag 顺序写入 zz），并做 DC/AC 霍夫曼编码。
/// 返回本块的 DC 值（给下一块做差分）。
int _encodeBlock(
  _BitWriter out,
  Float64List d,
  Int32List zz,
  int dcPrev,
  Float64List fdt,
  Int32List dcCode,
  Int32List dcLen,
  Int32List acCode,
  Int32List acLen,
) {
  // ---- FDCT：先行后列 ----
  for (var i = 0; i < 8; i++) {
    final o = i << 3;
    final d0 = d[o], d1 = d[o + 1], d2 = d[o + 2], d3 = d[o + 3];
    final d4 = d[o + 4], d5 = d[o + 5], d6 = d[o + 6], d7 = d[o + 7];
    final tmp0 = d0 + d7, tmp7 = d0 - d7;
    final tmp1 = d1 + d6, tmp6 = d1 - d6;
    final tmp2 = d2 + d5, tmp5 = d2 - d5;
    final tmp3 = d3 + d4, tmp4 = d3 - d4;
    var tmp10 = tmp0 + tmp3;
    final tmp13 = tmp0 - tmp3;
    var tmp11 = tmp1 + tmp2;
    var tmp12 = tmp1 - tmp2;
    d[o] = tmp10 + tmp11;
    d[o + 4] = tmp10 - tmp11;
    final z1 = (tmp12 + tmp13) * 0.707106781;
    d[o + 2] = tmp13 + z1;
    d[o + 6] = tmp13 - z1;
    tmp10 = tmp4 + tmp5;
    tmp11 = tmp5 + tmp6;
    tmp12 = tmp6 + tmp7;
    final z5 = (tmp10 - tmp12) * 0.382683433;
    final z2 = 0.541196100 * tmp10 + z5;
    final z4 = 1.306562965 * tmp12 + z5;
    final z3 = tmp11 * 0.707106781;
    final z11 = tmp7 + z3;
    final z13 = tmp7 - z3;
    d[o + 5] = z13 + z2;
    d[o + 3] = z13 - z2;
    d[o + 1] = z11 + z4;
    d[o + 7] = z11 - z4;
  }
  for (var i = 0; i < 8; i++) {
    final d0 = d[i], d1 = d[i + 8], d2 = d[i + 16], d3 = d[i + 24];
    final d4 = d[i + 32], d5 = d[i + 40], d6 = d[i + 48], d7 = d[i + 56];
    final tmp0 = d0 + d7, tmp7 = d0 - d7;
    final tmp1 = d1 + d6, tmp6 = d1 - d6;
    final tmp2 = d2 + d5, tmp5 = d2 - d5;
    final tmp3 = d3 + d4, tmp4 = d3 - d4;
    var tmp10 = tmp0 + tmp3;
    final tmp13 = tmp0 - tmp3;
    var tmp11 = tmp1 + tmp2;
    var tmp12 = tmp1 - tmp2;
    d[i] = tmp10 + tmp11;
    d[i + 32] = tmp10 - tmp11;
    final z1 = (tmp12 + tmp13) * 0.707106781;
    d[i + 16] = tmp13 + z1;
    d[i + 48] = tmp13 - z1;
    tmp10 = tmp4 + tmp5;
    tmp11 = tmp5 + tmp6;
    tmp12 = tmp6 + tmp7;
    final z5 = (tmp10 - tmp12) * 0.382683433;
    final z2 = 0.541196100 * tmp10 + z5;
    final z4 = 1.306562965 * tmp12 + z5;
    final z3 = tmp11 * 0.707106781;
    final z11 = tmp7 + z3;
    final z13 = tmp7 - z3;
    d[i + 40] = z13 + z2;
    d[i + 24] = z13 - z2;
    d[i + 8] = z11 + z4;
    d[i + 56] = z11 - z4;
  }

  // ---- 量化 + 按 zigzag 顺序重排 ----
  for (var i = 0; i < 64; i++) {
    final nat = _ZZ[i];
    final v = d[nat] * fdt[nat];
    zz[i] = v > 0 ? (v + 0.5).toInt() : (v - 0.5).toInt();
  }

  // ---- DC 系数（差分）----
  final diff = zz[0] - dcPrev;
  final dcNow = zz[0];
  if (diff == 0) {
    out.bits(dcCode[0], dcLen[0]);
  } else {
    final cat = (diff < 0 ? -diff : diff).bitLength;
    out.bits(dcCode[cat], dcLen[cat]);
    final bitsVal = diff > 0 ? diff : diff + ((1 << cat) - 1);
    out.bits(bitsVal, cat);
  }

  // ---- AC 系数 ----
  var end0 = 63;
  while (end0 > 0 && zz[end0] == 0) {
    end0--;
  }
  if (end0 == 0) {
    out.bits(acCode[0x00], acLen[0x00]); // EOB
    return dcNow;
  }
  var i = 1;
  while (i <= end0) {
    var zeroRun = 0;
    while (i <= end0 && zz[i] == 0) {
      zeroRun++;
      i++;
    }
    while (zeroRun >= 16) {
      out.bits(acCode[0xF0], acLen[0xF0]); // ZRL
      zeroRun -= 16;
    }
    final v = zz[i];
    final cat = (v < 0 ? -v : v).bitLength;
    final sym = (zeroRun << 4) | cat;
    out.bits(acCode[sym], acLen[sym]);
    final bitsVal = v > 0 ? v : v + ((1 << cat) - 1);
    out.bits(bitsVal, cat);
    i++;
  }
  if (end0 != 63) {
    out.bits(acCode[0x00], acLen[0x00]); // EOB
  }
  return dcNow;
}

/// 直接对 RGBA 像素做空白照片判断（逻辑与 ImageQuality.blankImageReason 一致，
/// 但不构造 Image 对象，iPhone 上也是毫秒级）。返回 null 表示正常。
String? blankRgbaReason(
  Uint8List rgba,
  int w,
  int h, {
  String label = '照片',
  int? byteSize,
}) {
  final sizeText =
      byteSize == null ? '' : '，文件 ${(byteSize / 1024).toStringAsFixed(1)} KB';
  if (w < 50 || h < 50) {
    return '$label 尺寸过小（${w}x$h$sizeText），不能作为商品图。\n'
        '请重新拍照或换一张图片后再试。';
  }
  final step = math.max(1, math.sqrt((w * h) / 12000).ceil());
  var n = 0;
  double sum = 0, sumSq = 0, rSum = 0, gSum = 0, bSum = 0;
  for (var y = 0; y < h; y += step) {
    final rowBase = y * w;
    for (var x = 0; x < w; x += step) {
      final i = (rowBase + x) << 2;
      final r = rgba[i].toDouble();
      final g = rgba[i + 1].toDouble();
      final b = rgba[i + 2].toDouble();
      rSum += r;
      gSum += g;
      bSum += b;
      final lum = 0.299 * r + 0.587 * g + 0.114 * b;
      sum += lum;
      sumSq += lum * lum;
      n++;
    }
  }
  if (n == 0) return null;
  final mean = sum / n;
  final variance = (sumSq / n) - mean * mean;
  final std = variance <= 0 ? 0.0 : math.sqrt(variance);
  String hex(double v) =>
      v.round().clamp(0, 255).toRadixString(16).padLeft(2, '0').toUpperCase();
  final avg = '#${hex(rSum / n)}${hex(gSum / n)}${hex(bSum / n)}';
  if (std < 4.0) {
    return '$label 是空白照片：整张图几乎纯色。\n'
        '取证：平均色 $avg，亮度标准差 ${std.toStringAsFixed(2)}，'
        '尺寸 ${w}x$h$sizeText。\n'
        '常见原因：拍照时镜头被挡住/没对好，相册里选到了空图，'
        '或者裁剪框只框到了纯色区域。\n'
        '会把银豹里的商品照片覆盖成空白，请重新拍照或换一张图片。';
  }
  return null;
}
