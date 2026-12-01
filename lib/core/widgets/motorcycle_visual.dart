import 'package:flutter/material.dart';
import '../../features/motorcycles/data/motorcycle_catalog.dart';

/// Gaya bodi / siluet sepeda motor untuk visualisasi dinamis berbasis kategori & warna.
enum MotorcycleBodyStyle {
  maxiScooter,
  sportyScooter,
  retroScooter,
  sportFairing,
  sportNaked,
  cubUnderbone,
  trailDualSport,
}

/// Menentukan tipe siluet bodi kendaraan yang paling sesuai dari merek, model, dan kategori.
MotorcycleBodyStyle resolveMotorcycleBodyStyle({
  required String brand,
  required String model,
  String? category,
}) {
  final spec = MotorcycleCatalog.findSpec(brand, model);
  final resolvedCat =
      (category != null && category.trim().isNotEmpty ? category.trim() : spec.category)
          .toLowerCase();
  final lowerModel = '${brand.toLowerCase()} ${model.toLowerCase()}';

  if (resolvedCat.contains('trail') ||
      resolvedCat.contains('dual') ||
      lowerModel.contains('crf') ||
      lowerModel.contains('klx') ||
      lowerModel.contains('wr155')) {
    return MotorcycleBodyStyle.trailDualSport;
  }
  if (resolvedCat.contains('fairing') ||
      lowerModel.contains('cbr') ||
      lowerModel.contains('r15') ||
      lowerModel.contains('r25') ||
      lowerModel.contains('ninja') ||
      lowerModel.contains('gsx-r')) {
    return MotorcycleBodyStyle.sportFairing;
  }
  if (resolvedCat.contains('naked') ||
      lowerModel.contains('vixion') ||
      lowerModel.contains('cb150') ||
      lowerModel.contains('mt-15') ||
      lowerModel.contains('xsr') ||
      lowerModel.contains('satria') ||
      lowerModel.contains('sonic')) {
    return MotorcycleBodyStyle.sportNaked;
  }
  if (resolvedCat.contains('bebek') ||
      resolvedCat.contains('cub') ||
      lowerModel.contains('supra') ||
      lowerModel.contains('revo') ||
      lowerModel.contains('jupiter') ||
      lowerModel.contains('mx king')) {
    return MotorcycleBodyStyle.cubUnderbone;
  }
  if (resolvedCat.contains('retro') ||
      lowerModel.contains('scoopy') ||
      lowerModel.contains('stylo') ||
      lowerModel.contains('fazzio') ||
      lowerModel.contains('filano') ||
      lowerModel.contains('vespa') ||
      lowerModel.contains('primavera') ||
      lowerModel.contains('sprint')) {
    return MotorcycleBodyStyle.retroScooter;
  }
  if (resolvedCat.contains('maxi') ||
      lowerModel.contains('nmax') ||
      lowerModel.contains('xmax') ||
      lowerModel.contains('pcx') ||
      lowerModel.contains('adv') ||
      lowerModel.contains('lexi') ||
      lowerModel.contains('burgman')) {
    return MotorcycleBodyStyle.maxiScooter;
  }
  return MotorcycleBodyStyle.sportyScooter;
}

/// Visual studio sepeda motor dinamis yang mewarnai panel bodi sesuai warna terpilih
/// dan menyesuaikan siluet bodi dengan kategori/model kendaraan, sambil menjaga roda,
/// jok, knalpot, dan detail mekanis tetap realistis.
class MotorcycleVisual extends StatelessWidget {
  final String brand;
  final String model;
  final String? category;
  final String? color;
  final double? width;
  final double? height;

  const MotorcycleVisual({
    super.key,
    required this.brand,
    required this.model,
    this.category,
    this.color,
    this.width,
    this.height,
  });

  @override
  Widget build(BuildContext context) {
    final spec = MotorcycleCatalog.findSpec(brand, model);
    final effectiveColorName =
        (color != null && color!.trim().isNotEmpty) ? color!.trim() : spec.defaultColor;
    final swatch = MotorcycleCatalog.resolveSwatchColor(effectiveColorName);
    final style = resolveMotorcycleBodyStyle(
      brand: brand,
      model: model,
      category: category ?? spec.category,
    );

    return SizedBox(
      width: width,
      height: height,
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _MotorcycleStudioPainter(
            bodyColor: swatch,
            bodyStyle: style,
          ),
        ),
      ),
    );
  }
}

class _MotorcycleStudioPainter extends CustomPainter {
  final Color bodyColor;
  final MotorcycleBodyStyle bodyStyle;

  const _MotorcycleStudioPainter({
    required this.bodyColor,
    required this.bodyStyle,
  });

  Color get _highlightColor =>
      Color.lerp(bodyColor, Colors.white, bodyColor.computeLuminance() > 0.7 ? 0.45 : 0.28)!;

  Color get _shadowPaintColor =>
      Color.lerp(bodyColor, Colors.black, bodyColor.computeLuminance() < 0.08 ? 0.22 : 0.30)!;

  Color get _seamColor => bodyColor.computeLuminance() > 0.65
      ? const Color(0xFFB5BDC2)
      : Colors.black.withValues(alpha: 0.22);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    // Skala proporsional berbasis kanvas virtual 240 x 150 agar presisi di ukuran mini maupun banner
    final double scaleX = size.width / 240.0;
    final double scaleY = size.height / 150.0;
    final double s = scaleX < scaleY ? scaleX : scaleY;

    final double offsetX = (size.width - (240.0 * s)) / 2.0;
    final double offsetY = (size.height - (150.0 * s)) / 2.0;

    canvas.save();
    canvas.translate(offsetX, offsetY);
    canvas.scale(s, s);

    // 1. Bayangan lantai studio halus
    final shadowPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.13)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.5);
    canvas.drawOval(const Rect.fromLTWH(28, 126, 184, 13), shadowPaint);

    final bool isTrail = bodyStyle == MotorcycleBodyStyle.trailDualSport;
    final Offset rearAxle = isTrail ? const Offset(56, 106) : const Offset(62, 108);
    final Offset frontAxle = isTrail ? const Offset(184, 105) : const Offset(178, 108);
    final double rearRadius = isTrail ? 25.0 : 21.0;
    final double frontRadius = isTrail ? 27.5 : 22.0;

    // 2. Knalpot & Swingarm
    _drawMechanicalUnderstructure(canvas, rearAxle, frontAxle, isTrail);

    // 3. Roda Belakang & Depan (ban karet + velg alloy / jari-jari + cakram rem)
    _drawWheel(canvas, rearAxle, rearRadius, isSpoked: isTrail);
    _drawWheel(canvas, frontAxle, frontRadius, isSpoked: isTrail, hasDisc: true);

    // 4. Suspensi depan (teleskopik / USD)
    _drawFrontFork(canvas, frontAxle, isTrail);

    // 5. Bodi dicat sesuai warna pilihan + jok + lampu sesuai gaya bodi
    switch (bodyStyle) {
      case MotorcycleBodyStyle.maxiScooter:
        _drawMaxiScooterBody(canvas, rearAxle, frontAxle);
      case MotorcycleBodyStyle.sportyScooter:
        _drawSportyScooterBody(canvas, rearAxle, frontAxle);
      case MotorcycleBodyStyle.retroScooter:
        _drawRetroScooterBody(canvas, rearAxle, frontAxle);
      case MotorcycleBodyStyle.sportFairing:
        _drawSportFairingBody(canvas, rearAxle, frontAxle);
      case MotorcycleBodyStyle.sportNaked:
        _drawSportNakedBody(canvas, rearAxle, frontAxle);
      case MotorcycleBodyStyle.cubUnderbone:
        _drawCubBody(canvas, rearAxle, frontAxle);
      case MotorcycleBodyStyle.trailDualSport:
        _drawTrailBody(canvas, rearAxle, frontAxle);
    }

    canvas.restore();
  }

  void _drawMechanicalUnderstructure(
    Canvas canvas,
    Offset rearAxle,
    Offset frontAxle,
    bool isTrail,
  ) {
    final swingPaint = Paint()
      ..color = const Color(0xFF475056)
      ..strokeWidth = isTrail ? 5.5 : 7.0
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(rearAxle, const Offset(115, 100), swingPaint);

    // Blok mesin bawah
    final enginePath = Path()
      ..moveTo(96, 86)
      ..lineTo(138, 86)
      ..lineTo(134, 114)
      ..lineTo(100, 112)
      ..close();
    canvas.drawPath(
      enginePath,
      Paint()..color = const Color(0xFF2E353A),
    );
    canvas.drawCircle(
      const Offset(116, 101),
      8,
      Paint()..color = const Color(0xFF566068),
    );

    // Knalpot realistis
    final muffler = Path()
      ..moveTo(isTrail ? 78 : 50, isTrail ? 66 : 94)
      ..lineTo(isTrail ? 42 : 42, isTrail ? 76 : 106)
      ..lineTo(isTrail ? 46 : 92, isTrail ? 86 : 114)
      ..lineTo(isTrail ? 86 : 98, isTrail ? 74 : 104)
      ..close();
    canvas.drawPath(muffler, Paint()..color = const Color(0xFF23272B));
    canvas.drawPath(
      muffler,
      Paint()
        ..color = const Color(0xFF9AA3A8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  void _drawWheel(
    Canvas canvas,
    Offset center,
    double radius, {
    bool isSpoked = false,
    bool hasDisc = false,
  }) {
    // Ban karet hitam realistis
    canvas.drawCircle(center, radius, Paint()..color = const Color(0xFF1A1D20));
    // Dinding samping ban
    canvas.drawCircle(
      center,
      radius - 2.2,
      Paint()
        ..color = const Color(0xFF2B3035)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    final double rimR = radius - 6.0;
    // Ruang dalam roda
    canvas.drawCircle(center, rimR, Paint()..color = const Color(0xFFECEFF1));

    // Velg alloy gelap / jari-jari
    final rimRingPaint = Paint()
      ..color = isSpoked ? const Color(0xFF50575E) : const Color(0xFF23292E)
      ..style = PaintingStyle.stroke
      ..strokeWidth = isSpoked ? 2.2 : 3.0;
    canvas.drawCircle(center, rimR - 1.2, rimRingPaint);

    final spokePaint = Paint()
      ..color = isSpoked ? const Color(0xFF8C969E) : const Color(0xFF2E353B)
      ..strokeWidth = isSpoked ? 1.1 : 2.3
      ..strokeCap = StrokeCap.round;

    final int count = isSpoked ? 10 : 5;
    for (int i = 0; i < count; i++) {
      final double a = (i / count) * 6.2831853;
      canvas.drawLine(
        center,
        Offset(
          center.dx + (rimR - 1.5) * _cos(a),
          center.dy + (rimR - 1.5) * _sin(a),
        ),
        spokePaint,
      );
    }

    if (hasDisc) {
      canvas.drawCircle(
        center,
        rimR * 0.62,
        Paint()
          ..color = const Color(0xFFB5BEC4)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6,
      );
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: rimR * 0.64),
        -2.2,
        0.75,
        false,
        Paint()
          ..color = const Color(0xFFD9982B)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.5
          ..strokeCap = StrokeCap.round,
      );
    }

    // Hub as roda
    canvas.drawCircle(center, 4.0, Paint()..color = const Color(0xFF6B737B));
    canvas.drawCircle(center, 1.8, Paint()..color = const Color(0xFFD0D5DA));
  }

  void _drawFrontFork(Canvas canvas, Offset frontAxle, bool isTrail) {
    final bool isUsdGold =
        bodyStyle == MotorcycleBodyStyle.sportFairing || isTrail;
    final forkTop = isTrail ? const Offset(154, 44) : const Offset(154, 52);

    canvas.drawLine(
      frontAxle,
      forkTop,
      Paint()
        ..color = isUsdGold ? const Color(0xFFC59B27) : const Color(0xFF8B949C)
        ..strokeWidth = isUsdGold ? 4.8 : 4.0
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawLine(
      frontAxle,
      Offset.lerp(frontAxle, forkTop, 0.45)!,
      Paint()
        ..color = const Color(0xFF2B3136)
        ..strokeWidth = 5.4
        ..strokeCap = StrokeCap.round,
    );
  }

  Paint _bodyPaintGradient(Rect bounds) {
    return Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[_highlightColor, bodyColor, _shadowPaintColor],
        stops: const <double>[0.0, 0.55, 1.0],
      ).createShader(bounds);
  }

  Paint get _seamPaint => Paint()
    ..color = _seamColor
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2
    ..strokeJoin = StrokeJoin.round;

  void _drawMaxiScooterBody(Canvas canvas, Offset rearAxle, Offset frontAxle) {
    // Windscreen smoke sporty tinggi
    final shield = Path()
      ..moveTo(156, 46)
      ..quadraticBezierTo(166, 22, 174, 24)
      ..lineTo(164, 52)
      ..close();
    canvas.drawPath(shield, Paint()..color = const Color(0xAA1F2933));

    // Spakbor depan (sesuai warna bodi)
    final frontFender = Path()
      ..moveTo(156, 86)
      ..quadraticBezierTo(178, 72, 198, 92)
      ..quadraticBezierTo(176, 84, 158, 92)
      ..close();
    canvas.drawPath(frontFender, _bodyPaintGradient(const Rect.fromLTWH(155, 72, 44, 22)));
    canvas.drawPath(frontFender, _seamPaint);

    // Bodi penuh maxi skutik (front cowl, dek tengah, bodi belakang lebar)
    final body = Path()
      ..moveTo(40, 66)
      ..quadraticBezierTo(82, 58, 114, 72)
      ..quadraticBezierTo(132, 84, 146, 74)
      ..lineTo(152, 48)
      ..quadraticBezierTo(176, 52, 186, 72)
      ..quadraticBezierTo(172, 86, 142, 98)
      ..lineTo(94, 96)
      ..quadraticBezierTo(66, 94, 38, 82)
      ..close();
    canvas.drawPath(body, _bodyPaintGradient(const Rect.fromLTWH(38, 48, 148, 52)));
    canvas.drawPath(body, _seamPaint);

    // Jok bertingkat maxi
    final seat = Path()
      ..moveTo(46, 65)
      ..quadraticBezierTo(78, 56, 92, 62)
      ..quadraticBezierTo(108, 69, 126, 70)
      ..lineTo(116, 76)
      ..lineTo(50, 72)
      ..close();
    canvas.drawPath(seat, Paint()..color = const Color(0xFF1D2226));

    // Stepboard dark trim
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(112, 88, 34, 8), const Radius.circular(4)),
      Paint()..color = const Color(0xFF2B3137),
    );

    // Stang & spion
    _drawHandlebarsAndHeadlight(canvas, const Offset(150, 44), const Offset(182, 62), roundLamp: false);
  }

  void _drawSportyScooterBody(Canvas canvas, Offset rearAxle, Offset frontAxle) {
    // Spakbor depan lancip (warna bodi)
    final fender = Path()
      ..moveTo(158, 86)
      ..quadraticBezierTo(178, 74, 197, 90)
      ..lineTo(162, 91)
      ..close();
    canvas.drawPath(fender, _bodyPaintGradient(const Rect.fromLTWH(158, 74, 40, 18)));
    canvas.drawPath(fender, _seamPaint);

    // Sayap depan & dek bodi sporty
    final body = Path()
      ..moveTo(44, 65)
      ..lineTo(106, 67)
      ..lineTo(120, 86)
      ..lineTo(148, 86)
      ..lineTo(154, 49)
      ..lineTo(178, 66)
      ..lineTo(166, 92)
      ..lineTo(102, 95)
      ..lineTo(42, 78)
      ..close();
    canvas.drawPath(body, _bodyPaintGradient(const Rect.fromLTWH(42, 49, 136, 47)));
    canvas.drawPath(body, _seamPaint);

    // Garis aksen tajam bodi sporty
    canvas.drawLine(
      const Offset(56, 74),
      const Offset(108, 76),
      Paint()
        ..color = _highlightColor
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round,
    );

    // Jok ramping sporty
    final seat = Path()
      ..moveTo(48, 65)
      ..quadraticBezierTo(82, 57, 114, 67)
      ..lineTo(108, 72)
      ..lineTo(50, 70)
      ..close();
    canvas.drawPath(seat, Paint()..color = const Color(0xFF202428));

    _drawHandlebarsAndHeadlight(canvas, const Offset(152, 45), const Offset(176, 64), roundLamp: false);
  }

  void _drawRetroScooterBody(Canvas canvas, Offset rearAxle, Offset frontAxle) {
    // Spakbor depan membulat klasik (warna bodi)
    final fender = Path()
      ..moveTo(156, 88)
      ..quadraticBezierTo(176, 70, 196, 91)
      ..quadraticBezierTo(176, 86, 158, 92)
      ..close();
    canvas.drawPath(fender, _bodyPaintGradient(const Rect.fromLTWH(156, 70, 40, 22)));
    canvas.drawPath(fender, _seamPaint);

    // Bodi membulat ala Scoopy / Stylo
    final body = Path()
      ..moveTo(42, 76)
      ..quadraticBezierTo(44, 58, 76, 62)
      ..quadraticBezierTo(104, 66, 116, 84)
      ..lineTo(148, 84)
      ..quadraticBezierTo(150, 56, 162, 52)
      ..quadraticBezierTo(174, 58, 174, 78)
      ..quadraticBezierTo(168, 92, 140, 94)
      ..lineTo(98, 96)
      ..quadraticBezierTo(52, 95, 42, 76)
      ..close();
    canvas.drawPath(body, _bodyPaintGradient(const Rect.fromLTWH(42, 52, 132, 46)));
    canvas.drawPath(body, _seamPaint);

    // Jok kulit cokelat klasik retro
    final seat = Path()
      ..moveTo(50, 62)
      ..quadraticBezierTo(80, 56, 108, 65)
      ..quadraticBezierTo(96, 72, 54, 68)
      ..close();
    canvas.drawPath(seat, Paint()..color = const Color(0xFF6E4730));

    _drawHandlebarsAndHeadlight(canvas, const Offset(154, 42), const Offset(172, 55), roundLamp: true);
  }

  void _drawSportFairingBody(Canvas canvas, Offset rearAxle, Offset frontAxle) {
    // Spakbor depan
    final fender = Path()
      ..moveTo(160, 86)
      ..quadraticBezierTo(180, 74, 198, 90)
      ..lineTo(164, 92)
      ..close();
    canvas.drawPath(fender, _bodyPaintGradient(const Rect.fromLTWH(160, 74, 38, 18)));
    canvas.drawPath(fender, _seamPaint);

    // Windscreen aerodinamis
    final visor = Path()
      ..moveTo(154, 48)
      ..quadraticBezierTo(168, 32, 176, 40)
      ..lineTo(164, 54)
      ..close();
    canvas.drawPath(visor, Paint()..color = const Color(0xCC1E2429));

    // Bodi full-fairing, tangki berotot, undercowl & buntut lancip
    final body = Path()
      ..moveTo(36, 56)
      ..lineTo(74, 62)
      ..quadraticBezierTo(106, 46, 144, 54)
      ..lineTo(158, 46)
      ..lineTo(188, 64)
      ..lineTo(168, 86)
      ..lineTo(136, 104)
      ..lineTo(98, 102)
      ..lineTo(94, 72)
      ..lineTo(66, 74)
      ..close();
    canvas.drawPath(body, _bodyPaintGradient(const Rect.fromLTWH(36, 46, 152, 58)));
    canvas.drawPath(body, _seamPaint);

    // Split seat sporty
    final seat = Path()
      ..moveTo(44, 56)
      ..lineTo(72, 62)
      ..lineTo(106, 62)
      ..lineTo(102, 68)
      ..lineTo(48, 62)
      ..close();
    canvas.drawPath(seat, Paint()..color = const Color(0xFF1A1D21));

    _drawHandlebarsAndHeadlight(canvas, const Offset(152, 46), const Offset(185, 62), roundLamp: false);
  }

  void _drawSportNakedBody(Canvas canvas, Offset rearAxle, Offset frontAxle) {
    // Spakbor depan
    final fender = Path()
      ..moveTo(160, 86)
      ..quadraticBezierTo(180, 74, 198, 90)
      ..lineTo(164, 92)
      ..close();
    canvas.drawPath(fender, _bodyPaintGradient(const Rect.fromLTWH(160, 74, 38, 18)));

    // Tangki berotot + shroud radiator + buntut naked sport
    final body = Path()
      ..moveTo(40, 59)
      ..lineTo(82, 64)
      ..quadraticBezierTo(116, 42, 152, 54)
      ..lineTo(150, 84)
      ..lineTo(126, 86)
      ..lineTo(94, 72)
      ..lineTo(44, 70)
      ..close();
    canvas.drawPath(body, _bodyPaintGradient(const Rect.fromLTWH(40, 42, 112, 44)));
    canvas.drawPath(body, _seamPaint);

    // Rangka teralis / delta box gelap
    canvas.drawLine(
      const Offset(88, 70),
      const Offset(138, 66),
      Paint()
        ..color = const Color(0xFF394248)
        ..strokeWidth = 4.5,
    );

    final seat = Path()
      ..moveTo(44, 60)
      ..lineTo(106, 63)
      ..lineTo(102, 69)
      ..lineTo(46, 66)
      ..close();
    canvas.drawPath(seat, Paint()..color = const Color(0xFF1C2024));

    _drawHandlebarsAndHeadlight(canvas, const Offset(148, 42), const Offset(172, 56), roundLamp: true);
  }

  void _drawCubBody(Canvas canvas, Offset rearAxle, Offset frontAxle) {
    // Spakbor depan bebek
    final fender = Path()
      ..moveTo(158, 84)
      ..quadraticBezierTo(178, 74, 196, 90)
      ..lineTo(162, 90)
      ..close();
    canvas.drawPath(fender, _bodyPaintGradient(const Rect.fromLTWH(158, 74, 38, 18)));
    canvas.drawPath(fender, _seamPaint);

    // Bodi bebek / underbone (sayap depan melengkung ke bawah, buntut ramping)
    final body = Path()
      ..moveTo(40, 65)
      ..lineTo(102, 67)
      ..quadraticBezierTo(120, 74, 134, 86)
      ..lineTo(152, 86)
      ..lineTo(152, 48)
      ..lineTo(172, 66)
      ..lineTo(160, 88)
      ..lineTo(96, 86)
      ..lineTo(42, 76)
      ..close();
    canvas.drawPath(body, _bodyPaintGradient(const Rect.fromLTWH(40, 48, 132, 40)));
    canvas.drawPath(body, _seamPaint);

    final seat = Path()
      ..moveTo(44, 64)
      ..lineTo(104, 65)
      ..lineTo(100, 71)
      ..lineTo(46, 70)
      ..close();
    canvas.drawPath(seat, Paint()..color = const Color(0xFF1E2328));

    _drawHandlebarsAndHeadlight(canvas, const Offset(152, 43), const Offset(172, 52), roundLamp: false);
  }

  void _drawTrailBody(Canvas canvas, Offset rearAxle, Offset frontAxle) {
    // Spakbor paruh tinggi khas motor trail CRF/KLX (sesuai warna bodi)
    final highBeak = Path()
      ..moveTo(156, 56)
      ..quadraticBezierTo(178, 52, 198, 63)
      ..lineTo(164, 64)
      ..close();
    canvas.drawPath(highBeak, _bodyPaintGradient(const Rect.fromLTWH(156, 52, 42, 14)));
    canvas.drawPath(highBeak, _seamPaint);

    // Sayap belakang tinggi, shroud ramping & tangki trail
    final body = Path()
      ..moveTo(32, 58)
      ..lineTo(84, 58)
      ..lineTo(132, 50)
      ..lineTo(154, 54)
      ..lineTo(148, 78)
      ..lineTo(116, 76)
      ..lineTo(74, 70)
      ..lineTo(36, 66)
      ..close();
    canvas.drawPath(body, _bodyPaintGradient(const Rect.fromLTWH(32, 50, 122, 30)));
    canvas.drawPath(body, _seamPaint);

    // Jok datar panjang MX
    final seat = Path()
      ..moveTo(48, 57)
      ..lineTo(134, 52)
      ..lineTo(130, 58)
      ..lineTo(50, 62)
      ..close();
    canvas.drawPath(seat, Paint()..color = const Color(0xFF1C2024));

    _drawHandlebarsAndHeadlight(canvas, const Offset(148, 38), const Offset(164, 51), roundLamp: false);
  }

  void _drawHandlebarsAndHeadlight(
    Canvas canvas,
    Offset barTop,
    Offset lampPos, {
    required bool roundLamp,
  }) {
    // Stang & Spion
    canvas.drawLine(
      barTop,
      Offset(barTop.dx - 12, barTop.dy - 14),
      Paint()
        ..color = const Color(0xFF2B3035)
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(barTop.dx - 15, barTop.dy - 16),
        width: 11,
        height: 6,
      ),
      Paint()..color = const Color(0xFF1A1E22),
    );
    canvas.drawCircle(
      barTop,
      3.5,
      Paint()..color = const Color(0xFF2B3035),
    );

    // Lampu depan LED cerah
    if (roundLamp) {
      canvas.drawCircle(
        lampPos,
        6.2,
        Paint()..color = const Color(0xFFFFF3C4),
      );
      canvas.drawCircle(
        lampPos,
        6.2,
        Paint()
          ..color = const Color(0xFF9EA7AD)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    } else {
      final lamp = Path()
        ..moveTo(lampPos.dx - 6, lampPos.dy - 4)
        ..lineTo(lampPos.dx + 4, lampPos.dy + 1)
        ..lineTo(lampPos.dx - 4, lampPos.dy + 5)
        ..close();
      canvas.drawPath(lamp, Paint()..color = const Color(0xFFE0F7FA));
    }
  }

  static double _cos(double rad) {
    // Taylor-series ringan atau dart:math bebas impor tambahan — gunakan seri stabil untuk sudut roda
    double x = rad;
    while (x > 3.14159265) {
      x -= 6.2831853;
    }
    while (x < -3.14159265) {
      x += 6.2831853;
    }
    final double x2 = x * x;
    return 1.0 - (x2 / 2.0) + (x2 * x2 / 24.0) - (x2 * x2 * x2 / 720.0);
  }

  static double _sin(double rad) => _cos(rad - 1.5707963);

  @override
  bool shouldRepaint(covariant _MotorcycleStudioPainter oldDelegate) {
    return oldDelegate.bodyColor != bodyColor ||
        oldDelegate.bodyStyle != bodyStyle;
  }
}

