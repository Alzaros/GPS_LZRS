import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_lzrs/drive_camera.dart';

void main() {
  const portrait = Size(393, 852), landscape = Size(852, 393);
  const lat = 44.84;

  DriveView view(Size size, double kmh, {bool threeD = true}) =>
      DriveCamera.view(threeD: threeD, kmh: kmh, size: size, top: 100, bottom: 110, latitude: lat);

  /// Meters of road between the car and the bottom of the banner.
  double metersAhead(Size size, DriveView v) {
    final carY = (size.height + v.topInset) / 2;
    final perPoint = 40075016.686 * math.cos(lat * math.pi / 180) / (512 * math.pow(2, v.zoom));
    return DriveCamera.pointsAhead(carY - 100, size.height) * perPoint;
  }

  test('3D shows 300 m or more ahead in town, phone upright or on its side', () {
    for (final size in [portrait, landscape]) {
      expect(metersAhead(size, view(size, 30)), inInclusiveRange(300, 700), reason: '$size');
    }
  });

  test('3D looks further at speed', () {
    for (final size in [portrait, landscape]) {
      final zooms = [for (final kmh in [30.0, 60.0, 90.0, 130.0]) view(size, kmh).zoom];
      expect(zooms, orderedEquals([...zooms]..sort((a, b) => b.compareTo(a))));
      expect(metersAhead(size, view(size, 130)), greaterThan(2000));
    }
  });

  test('the car stays above the bottom card', () {
    for (final size in [portrait, landscape]) {
      final v = view(size, 30);
      expect((size.height + v.topInset) / 2, lessThan(size.height - 110));
    }
  });

  test('2D keeps the flat map', () {
    expect(view(portrait, 30, threeD: false), (zoom: 16.0, tilt: 0.0, topInset: 0.0));
    expect(view(portrait, 130, threeD: false).zoom, 13);
  });
}
