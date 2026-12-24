import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'geo.dart';
import 'i18n.dart';
import 'look.dart';
import 'services/road_marks.dart';

/// Pretty in the app's orange, dull in charcoal.
const _prettyColor = Look.orange, _dullColor = Color(0xFF4A464C);

/// One button while driving: a tap offers "Jolie" or "Moche" for the road
/// just driven. The cross closes the choice; without an answer it closes by
/// itself.
class RoadMarkButton extends StatefulWidget {
  final RoadMarkStore store;

  /// The road just driven, null when the car has not moved yet.
  final List<LatLon>? Function() stretch;

  const RoadMarkButton({super.key, required this.store, required this.stretch});

  @override
  State<RoadMarkButton> createState() => _RoadMarkButtonState();
}

class _RoadMarkButtonState extends State<RoadMarkButton> {
  static const _answerTime = Duration(seconds: 10), _undoTime = Duration(seconds: 5);
  static const _doubleTap = Duration(milliseconds: 800);

  /// Taken at the first tap: the car moves on while the driver answers.
  List<LatLon>? _asked;
  RoadMark? _saved;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _show({List<LatLon>? asked, RoadMark? saved, Duration? during}) {
    _timer?.cancel();
    setState(() {
      _asked = asked;
      _saved = saved;
    });
    if (during != null) _timer = Timer(during, _show);
  }

  void _open() {
    final road = widget.stretch();
    if (road == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(tr('Roule un peu : le bouton note la route que tu viens de faire.',
            'Drive a little first: the button rates the road you have just driven.')),
      ));
      return;
    }
    _show(asked: road, during: _answerTime);
  }

  Future<void> _answer(bool pretty) async {
    final mark = RoadMark(time: DateTime.now(), pretty: pretty, road: _asked!);
    HapticFeedback.mediumImpact();
    await widget.store.add(mark);
    if (mounted) _show(saved: mark, during: _undoTime);
  }

  Future<void> _undo() async {
    final mark = _saved!;
    // It takes the place of the answers: a double tap must not undo.
    if (DateTime.now().difference(mark.time) < _doubleTap) return;
    _show();
    await widget.store.remove(mark);
  }

  Widget _big(String label, IconData icon, Color color, VoidCallback onTap, {bool small = false}) =>
      SizedBox(
        height: small ? 48 : 60,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: color,
            foregroundColor: color == _prettyColor ? Look.onOrange : Colors.white,
            elevation: 6,
            padding: small ? const EdgeInsets.symmetric(horizontal: 12) : null,
            textStyle: TextStyle(fontSize: small ? 15 : 18, fontWeight: FontWeight.w600),
          ),
          onPressed: onTap,
          icon: Icon(icon),
          label: Text(label),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (_asked != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IntrinsicWidth(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _big(tr('Jolie', 'Pretty'), Icons.thumb_up, _prettyColor, () => _answer(true)),
                const SizedBox(height: 10),
                _big(tr('Moche', 'Dull'), Icons.thumb_down, _dullColor, () => _answer(false)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          // Opened by mistake. Beside the answers: with the phone on its
          // side there is no room above them.
          FloatingActionButton.small(
            heroTag: 'road-mark-close',
            tooltip: tr('Fermer sans noter', 'Close without rating'),
            foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
            onPressed: _show,
            child: const Icon(Icons.close),
          ),
        ],
      );
    }
    if (_saved case final saved?) {
      return _big(
        saved.pretty ? tr('Jolie · annuler', 'Pretty · undo') : tr('Moche · annuler', 'Dull · undo'),
        Icons.undo,
        saved.pretty ? _prettyColor : _dullColor,
        _undo,
        small: true,
      );
    }
    return FloatingActionButton(
      heroTag: 'road-mark',
      tooltip: tr('Noter cette route', 'Rate this road'),
      onPressed: _open,
      child: const Icon(Icons.thumbs_up_down),
    );
  }
}

/// The marks made so far: check, send, delete.
class RoadMarksScreen extends StatefulWidget {
  final RoadMarkStore store;

  /// Looks up the road name and the town of a mark; null for what is not found.
  final Future<({String? road, String? town})> Function(RoadMark mark) locate;

  const RoadMarksScreen({super.key, required this.store, required this.locate});

  @override
  State<RoadMarksScreen> createState() => _RoadMarksScreenState();
}

class _RoadMarksScreenState extends State<RoadMarksScreen> {
  List<RoadMark>? _marks;

  @override
  void initState() {
    super.initState();
    _reload().then((_) => _locate());
  }

  /// Names the places not known yet. Done here and not while driving: there
  /// is time, and more often a connection. What fails is tried next time.
  Future<void> _locate() async {
    for (final m in [...?_marks]) {
      if (m.roadName != null && m.town != null) continue;
      final found = await widget.locate(m);
      if (!mounted) return;
      if (found.road == null && found.town == null) continue;
      await widget.store.update(m.located(roadName: found.road, town: found.town));
      await _reload();
    }
  }

  Future<void> _reload() async {
    final marks = await widget.store.load();
    if (mounted) setState(() => _marks = marks);
  }

  Future<void> _remove(RoadMark mark) async {
    await widget.store.remove(mark);
    await _reload();
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Tout effacer ?', 'Delete all?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Annuler', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Effacer', 'Delete'))),
        ],
      ),
    );
    if (ok != true) return;
    await widget.store.clear();
    await _reload();
  }

  static String _when(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    final day = L10n.en ? '${t.year}-${two(t.month)}-${two(t.day)}' : '${two(t.day)}/${two(t.month)}/${t.year}';
    return '$day ${two(t.hour)}:${two(t.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final marks = _marks;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Routes notées', 'Rated roads')),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_sweep_outlined),
            tooltip: tr('Tout effacer', 'Delete all'),
            onPressed: marks == null || marks.isEmpty ? null : _clear,
          ),
        ],
      ),
      body: marks == null
          ? const Center(child: CircularProgressIndicator())
          : marks.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      tr(
                        'Aucune route notée. Pendant un trajet en Balade, touche le bouton aux deux pouces, '
                            'puis « Jolie » ou « Moche » : la note porte sur le dernier kilomètre roulé.',
                        'No rated road yet. During a Scenic trip, tap the button with two thumbs, then "Pretty" '
                            'or "Dull": it rates the last kilometer driven.',
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: Text(tr(
                        'Ces notes restent sur ce téléphone. Elles contiennent les endroits où tu es passé : '
                            'ne les envoie qu\'à qui tu veux.',
                        'These marks stay on this phone. They hold the places you drove through: '
                            'choose who you send them to.',
                      )),
                    ),
                    Expanded(
                      child: ListView(
                        children: [
                          for (final m in marks)
                            ListTile(
                              leading: Icon(m.pretty ? Icons.thumb_up : Icons.thumb_down,
                                  color: m.pretty ? _prettyColor : Theme.of(context).colorScheme.onSurfaceVariant),
                              title: Text(m.place),
                              subtitle: Text(
                                  '${m.pretty ? tr('Jolie', 'Pretty') : tr('Moche', 'Dull')} · ${_when(m.time)}'),
                              trailing: IconButton(
                                icon: const Icon(Icons.close),
                                tooltip: tr('Supprimer', 'Delete'),
                                onPressed: () => _remove(m),
                              ),
                            ),
                        ],
                      ),
                    ),
                    SafeArea(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            icon: const Icon(Icons.ios_share),
                            label: Text(tr('Envoyer ou copier', 'Send or copy')),
                            onPressed: () => SharePlus.instance.share(ShareParams(text: roadMarksText(marks))),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}
