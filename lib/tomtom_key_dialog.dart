import 'package:material_ui/material_ui.dart';

import 'i18n.dart';

/// Asks for the user's TomTom key; closes with the text typed, or null.
class TomtomKeyDialog extends StatefulWidget {
  const TomtomKeyDialog({super.key});

  @override
  State<TomtomKeyDialog> createState() => _TomtomKeyDialogState();
}

class _TomtomKeyDialogState extends State<TomtomKeyDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(tr('Clé TomTom', 'TomTom key')),
        content: TextField(
          controller: _ctrl,
          autofocus: true,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          onSubmitted: (v) => Navigator.pop(context, v),
          decoration: InputDecoration(
            hintText: tr('Colle ta clé ici', 'Paste your key here'),
            helperText: tr('Elle reste sur ce téléphone.', 'It stays on this phone.'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('Annuler', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, _ctrl.text),
            child: Text(tr('Enregistrer', 'Save')),
          ),
        ],
      );
}
