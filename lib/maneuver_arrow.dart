import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'geo.dart';
import 'i18n.dart';
import 'look.dart';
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
    if (turn == null) {
      // The icon font has one weight, too thin here: copies around it make
      // the arrow bolder.
      final d = size * 0.022;
      return Icon(maneuverIcon(m?.maneuver), color: Look.onOrange, size: size, shadows: [
        for (final (x, y) in const [(-1.0, 0.0), (1.0, 0.0), (0.0, -1.0), (0.0, 1.0), (-0.7, -0.7), (0.7, -0.7), (-0.7, 0.7), (0.7, 0.7)])
          Shadow(color: Look.onOrange, offset: Offset(x * d, y * d)),
      ]);
    }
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
      ..color = Look.onOrange;

    // The part of the ring that is not driven, faded. Traffic turns
    // counter-clockwise: from the bottom, by the right, to the exit.
    canvas.drawCircle(center, radius, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = Look.onOrange.withValues(alpha: 0.35));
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
      Paint()..color = Look.onOrange,
    );

    final number = exit;
    if (number == null) return;
    final text = TextPainter(
      text: TextSpan(
        text: '$number',
        style: TextStyle(
          color: Look.onOrange,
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

/// [ManeuverArrow] on its orange tile, dark on orange to read at a glance.
class ManeuverTile extends StatelessWidget {
  final Maneuver? maneuver;
  final double size;
  const ManeuverTile(this.maneuver, {super.key, required this.size});

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: Look.orange, borderRadius: BorderRadius.circular(size * 0.28)),
        child: ManeuverArrow(maneuver, size: size * 0.78, roundaboutSize: size * 0.94),
      );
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
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      borderRadius: BorderRadius.circular(Look.cardRadius),
      elevation: 6,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 16, 10),
        child: Row(
          children: [
            ManeuverTile(next, size: 76),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    g == null ? '…' : formatDistance(math.max(0, g.distanceToNext)),
                    style: TextStyle(color: scheme.onSurface, fontSize: 31, height: 1.1, fontWeight: FontWeight.w700),
                  ),
                  if (next?.message.isNotEmpty ?? false)
                    Text(
                      next!.message,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 16, height: 1.2),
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
