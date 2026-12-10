import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'geo.dart';
import 'i18n.dart';
import 'services/reports.dart';

/// Log of the problems reported while driving: view, annotate, export.
class ReportsScreen extends StatefulWidget {
  final ReportStore store;

  /// Called with a report's position when the user wants to see it on the map.
  final void Function(LatLon position) onShow;

  const ReportsScreen({super.key, required this.store, required this.onShow});

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

String modeDisplayName(String mode) => switch (mode) {
  'fast' => tr('Rapide', 'Fast'),
  'chill' => 'Chill',
  _ => 'Normal',
};

String formatReportTime(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  final day = L10n.en
      ? '${t.year}-${two(t.month)}-${two(t.day)}'
      : '${two(t.day)}/${two(t.month)}/${t.year}';
  return '$day ${two(t.hour)}:${two(t.minute)}';
}

class _ReportsScreenState extends State<ReportsScreen> {
  List<ProblemReport>? _reports;

  @override
  void initState() {
    super.initState();
    widget.store.load().then((r) {
      if (mounted) setState(() => _reports = r);
    });
  }

  Future<void> _save() async {
    await widget.store.save(_reports!);
    if (mounted) setState(() {});
  }

  Future<void> _editNote(ProblemReport r) async {
    final note = await askReportNote(context, r.note);
    if (note == null) return;
    r.note = note;
    await _save();
  }

  Future<void> _delete(ProblemReport r) async {
    _reports!.remove(r);
    await _save();
  }

  Future<void> _deleteAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Tout effacer ?', 'Delete all?')),
        content: Text(tr(
          'Les ${_reports!.length} signalements seront supprimés.',
          'All ${_reports!.length} reports will be deleted.',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Annuler', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Effacer', 'Delete')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    _reports!.clear();
    await _save();
  }

  Future<void> _export() async {
    final reports = _reports!;
    final bytes = utf8.encode(reportsToGeoJson(reports));
    final name = tr('signalements', 'reports');
    await SharePlus.instance.share(
      ShareParams(
        title: tr('Signalements GPS LZRS', 'GPS LZRS reports'),
        files: [
          XFile.fromData(
            bytes,
            mimeType: 'application/geo+json',
            name: '$name.geojson',
          ),
        ],
        fileNameOverrides: ['$name.geojson'],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final reports = _reports;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Signalements', 'Reports')),
        actions: [
          IconButton(
            icon: const Icon(Icons.ios_share),
            tooltip: tr('Exporter', 'Export'),
            onPressed: reports == null || reports.isEmpty ? null : _export,
          ),
          IconButton(
            icon: const Icon(Icons.delete_sweep_outlined),
            tooltip: tr('Tout effacer', 'Delete all'),
            onPressed: reports == null || reports.isEmpty ? null : _deleteAll,
          ),
        ],
      ),
      body: reports == null
          ? const Center(child: CircularProgressIndicator())
          : reports.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  tr(
                    'Aucun signalement. Pendant un trajet, touche le bouton ⚠ '
                        'pour noter un problème à cet endroit.',
                    'No reports yet. While driving, tap the ⚠ button to '
                        'log a problem at that spot.',
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView.separated(
              itemCount: reports.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final r = reports[i];
                final details = [
                  modeDisplayName(r.mode),
                  if (r.speedKmh != null) '${r.speedKmh!.round()} km/h',
                  if (r.destination != null) '→ ${r.destination}',
                ].join(' · ');
                return ListTile(
                  leading: const Icon(Icons.report_problem_outlined),
                  title: Text(formatReportTime(r.time)),
                  subtitle: Text(
                    [
                      details,
                      if (r.note.isNotEmpty) r.note,
                    ].join('\n'),
                  ),
                  isThreeLine: r.note.isNotEmpty,
                  onTap: () {
                    widget.onShow(r.position);
                    Navigator.pop(context);
                  },
                  trailing: PopupMenuButton<String>(
                    onSelected: (v) => v == 'note' ? _editNote(r) : _delete(r),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'note',
                        child: Text(tr('Note', 'Note')),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(tr('Supprimer', 'Delete')),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

/// Asks for a short free-text note on a report. Returns null if cancelled.
Future<String?> askReportNote(BuildContext context, String initial) {
  final ctrl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Note', 'Note')),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        maxLines: 3,
        decoration: InputDecoration(
          hintText: tr(
            'Ex. : bouchon non signalé, mauvaise limitation…',
            'E.g. unreported jam, wrong speed limit…',
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(tr('Annuler', 'Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
          child: Text(tr('Enregistrer', 'Save')),
        ),
      ],
    ),
  );
}
