import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'geo.dart';
import 'i18n.dart';
import 'navigation.dart';
import 'services/routing.dart';

/// Arrow of the next maneuver. At a roundabout it is drawn as a ring with the
/// way to drive and, when known, the number of the exit inside.
class ManeuverArrow extends StatelessWidget {
  final Maneuver? maneuver;

  /// Size of the ordinary arrows.
  final double size;

  /// Size of the roundabout drawing, larger so that the number reads at a
  /// glance.
  final double roundaboutSize;

  const ManeuverArrow(this.maneuver, {super.key, required this.size, required this.roundaboutSize});

  @override
  Widget build(BuildContext context) {
    final m = maneuver;
    final turn = m == null ? null : roundaboutTurn(m.maneuver);
    if (turn == null) return Icon(maneuverIcon(m?.maneuver), color: Colors.white, size: size);
    final exit = m!.roundaboutExit;
    return Semantics(
      label: exit == null ? tr('Rond-point', 'Roundabout') : tr('Rond-point, sortie $exit', 'Roundabout, exit $exit'),
      child: CustomPaint(size: Size.square(roundaboutSize), painter: RoundaboutPainter(turn, exit, DefaultTextStyle.of(context).style.fontFamily)),
    );
  }
}

/// Direction of the exit, in degrees clockwise from straight ahead, or null
/// when [maneuver] is not a roundabout.
double? roundaboutTurn(String maneuver) => switch (maneuver) {
      'ROUNDABOUT_CROSS' => 0,
      'ROUNDABOUT_RIGHT' => 90,
      // Beside the way in, or the two would overlap.
      'ROUNDABOUT_BACK' => 232,
      'ROUNDABOUT_LEFT' => 270,
      _ => null,
    };

class RoundaboutPainter extends CustomPainter {
  final double turn;
  final int? exit;
  final String? fontFamily;
  const RoundaboutPainter(this.turn, this.exit, [this.fontFamily]);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final center = size.center(Offset.zero);
    final radius = s * 0.31;
    final width = s * 0.085;
    final ring = Rect.fromCircle(center: center, radius: radius);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..color = Colors.white;

    // The part of the ring that is not driven, faded. Traffic turns
    // counter-clockwise: from the bottom, by the right, to the exit.
    canvas.drawCircle(center, radius, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = Colors.white38);
    const bottom = math.pi / 2;
    final out = (turn - 90) * math.pi / 180;
    var sweep = (out - bottom) % (2 * math.pi) - 2 * math.pi;
    if (sweep <= -2 * math.pi) sweep = 0;
    canvas.drawArc(ring, bottom, sweep, false, line);

    // Way in, then the arrow out.
    canvas.drawLine(center + Offset(0, radius), center + Offset(0, s * 0.5 - width / 2), line);
    final direction = Offset(math.cos(out), math.sin(out));
    final side = Offset(-direction.dy, direction.dx);
    final tip = center + direction * (s * 0.5);
    final base = center + direction * (radius + width * 0.1);
    canvas.drawPath(
      Path()
        ..moveTo(tip.dx, tip.dy)
        ..lineTo((base + side * (s * 0.16)).dx, (base + side * (s * 0.16)).dy)
        ..lineTo((base - side * (s * 0.16)).dx, (base - side * (s * 0.16)).dy)
        ..close(),
      Paint()..color = Colors.white,
    );

    final number = exit;
    if (number == null) return;
    final text = TextPainter(
      text: TextSpan(
        text: '$number',
        style: TextStyle(
          color: Colors.white,
          fontFamily: fontFamily,
          fontSize: s * (number < 10 ? 0.46 : 0.34),
          height: 1,
          fontWeight: FontWeight.w900,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    text.paint(canvas, center - Offset(text.width / 2, text.height / 2));
    text.dispose();
  }

  @override
  bool shouldRepaint(RoundaboutPainter old) => old.turn != turn || old.exit != exit || old.fontFamily != fontFamily;
}

/// Compact banner at the top while driving, like Waze: it must never grow
/// with the screen.
class NavigationBanner extends StatelessWidget {
  final GuidanceState? guidance;
  const NavigationBanner(this.guidance, {super.key});

  @override
  Widget build(BuildContext context) {
    final g = guidance;
    final next = g?.next;
    return Material(
      color: const Color(0xFF1E88E5),
      borderRadius: BorderRadius.circular(16),
      elevation: 6,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            ManeuverArrow(next, size: 44, roundaboutSize: 80),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    g == null ? '…' : formatDistance(math.max(0, g.distanceToNext)),
                    style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.bold),
                  ),
                  if (next?.message.isNotEmpty ?? false)
                    Text(
                      next!.message,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 15),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
