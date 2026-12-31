import 'package:material_ui/material_ui.dart';

import 'i18n.dart';
import 'look.dart';
import 'services/offline_maps.dart';

/// Settings lines: space taken by the maps on the phone, and a button to
/// delete them all.
class OfflineMapsTile extends StatefulWidget {
  final OfflineMaps? maps;
  final EdgeInsetsGeometry? padding;
  const OfflineMapsTile({super.key, this.maps, this.padding});

  @override
  State<OfflineMapsTile> createState() => _OfflineMapsTileState();
}

class _OfflineMapsTileState extends State<OfflineMapsTile> {
  late final _maps = widget.maps ?? OfflineMaps();
  OfflineUsage? _usage;
  bool _clearing = false, _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    OfflineUsage? usage;
    try {
      usage = await _maps.usage();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _usage = usage;
      _failed = usage == null;
    });
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Effacer toutes les cartes ?', 'Delete all maps?')),
        content: Text(tr(
            'Les cartes de trajet seront perdues. Celles de tes favoris reviendront toutes seules en Wi-Fi.',
            'Trip maps will be lost. Those of your favourites will come back by themselves on Wi-Fi.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Annuler', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Tout effacer', 'Delete all'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _clearing = true);
    try {
      await _maps.clear().timeout(const Duration(minutes: 1));
    } catch (_) {} // the space shown next tells what is left
    await _load();
    if (mounted) setState(() => _clearing = false);
  }

  String get _text {
    if (_clearing) return tr('Effacement…', 'Deleting…');
    if (_failed) return tr('Place prise inconnue', 'Space used unknown');
    final u = _usage;
    if (u == null) return tr('Calcul…', 'Calculating…');
    final size = sizeText(u.bytes);
    return switch (u.maps) {
      0 => tr('Aucune carte enregistrée ($size de carte déjà vue)', 'No saved map ($size of map already seen)'),
      1 => tr('$size, 1 carte enregistrée', '$size, 1 saved map'),
      final n => tr('$size, $n cartes enregistrées', '$size, $n saved maps'),
    };
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            contentPadding: widget.padding,
            leading: const IconTile(Icons.sd_storage),
            title: Text(tr('Place prise', 'Space used')),
            subtitle: Text('$_text\n${tr('Une carte de trajet s’efface après ${OfflineMaps.keepTrips.inDays} jours',
                'A trip map is deleted after ${OfflineMaps.keepTrips.inDays} days')}'),
          ),
          TextButton.icon(
            icon: const Icon(Icons.delete_outline),
            label: Text(tr('Tout effacer', 'Delete all')),
            onPressed: _clearing ? null : _clear,
          ),
        ],
      );
}

/// "145 Mo", "1,2 Go": rounded like the iPhone storage screen (1 MB = 10^6).
String sizeText(int bytes) {
  final mb = bytes / 1e6;
  if (mb >= 1000) {
    final gb = (mb / 1000).toStringAsFixed(1);
    return tr('${gb.replaceAll('.', ',')} Go', '$gb GB');
  }
  if (mb > 0 && mb < 1) return tr('moins de 1 Mo', 'under 1 MB');
  return tr('${mb.round()} Mo', '${mb.round()} MB');
}
