import 'dart:math' as math;
import 'dart:ui' show Size;

/// How the map is framed while following the car: zoom, tilt, and how far
/// below the middle of the screen the car sits.
typedef DriveView = ({double zoom, double tilt, double topInset});

class DriveCamera {
  DriveCamera._();

  static const tilt3d = 50.0;

  /// Room kept under the car, above the bottom card.
  static const _underCar = 50.0;

  /// MapLibre's camera is this many screen heights away from the point it
  /// looks at (fixed field of view of 36.87°).
  static const _cameraHeights = 1.5;

  /// Meters per point at zoom 0 on the equator (512-point tiles).
  static const _metersPerPoint = 40075016.686 / 512;

  /// Road shown ahead of the car in 3D, in meters. Alban wants 300 to 400 m
  /// in town; it grows with speed like the 2D zoom does.
  static double lookAhead(double kmh) => kmh > 100
      ? 3000
      : kmh > 70
          ? 1500
          : kmh > 40
              ? 800
              : 400;

  static double _flatZoom(double kmh) => kmh > 100
      ? 13
      : kmh > 70
          ? 14
          : kmh > 40
              ? 15
              : 16;

  /// [top] and [bottom]: points hidden by the banner and by the bottom card.
  static DriveView view({
    required bool threeD,
    required double kmh,
    required Size size,
    required double top,
    required double bottom,
    required double latitude,
  }) {
    if (!threeD) return (zoom: _flatZoom(kmh), tilt: 0, topInset: 0);
    final h = size.height;
    // The inset moves the point looked at to the middle of what is left.
    final carY = math.max(h / 2, h - bottom - _underCar);
    final points = pointsAhead(math.max(40, carY - top), h);
    final metersAtZoom0 = points * _metersPerPoint * math.cos(latitude * math.pi / 180);
    final zoom = math.log(metersAtZoom0 / lookAhead(kmh)) / math.ln2;
    // Quarter steps are enough, and spare the map needless moves.
    return (zoom: ((zoom * 4).round() / 4).clamp(11.0, 17.5), tilt: tilt3d, topInset: 2 * carY - h);
  }

  /// Ground distance, in points at the car's scale, between the car and what
  /// is seen [screen] points above it on a tilted map [height] points high.
  static double pointsAhead(double screen, double height) {
    const a = tilt3d * math.pi / 180;
    final d = _cameraHeights * height;
    return screen * d / (d * math.cos(a) - screen * math.sin(a));
  }
}
