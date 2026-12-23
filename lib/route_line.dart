import 'geo.dart';

/// What is left to draw of the route while driving.
///
/// The line is cut in two at [split]: the short part right in front of the
/// car is sent to the map at every GPS fix, the long rest only when the car
/// gets close to it. Sending a whole 200 km route every second would lag.
class RouteLineCut {
  /// Start of the drawn line, meters along the route.
  final double from;
  final double split;
  const RouteLineCut(this.from, this.split);

  static const nearMeters = 3000.0;
  static const minNearMeters = 500.0;

  /// Next cut when the car is at [along]. Keeps [previous]'s split as long
  /// as it is far enough ahead.
  factory RouteLineCut.at(double along, [RouteLineCut? previous]) {
    final keep = previous != null &&
        previous.split - along >= minNearMeters &&
        previous.split - along <= nearMeters;
    return RouteLineCut(along, keep ? previous.split : along + nearMeters);
  }

  List<LatLon> near(List<LatLon> line, List<double> cumulated) => sliceLine(line, cumulated, from, split);
  List<LatLon> far(List<LatLon> line, List<double> cumulated) =>
      sliceLine(line, cumulated, split, cumulated.last);
}

/// The [stretches] (start, end) still ahead of [from], the one being driven
/// cut at the car.
List<(double, double)> stretchesAhead(Iterable<(double, double)> stretches, double from) => [
      for (final (start, end) in stretches)
        if (end > from) (start < from ? from : start, end),
    ];
