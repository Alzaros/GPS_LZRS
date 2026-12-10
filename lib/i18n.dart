import 'dart:ui' show PlatformDispatcher;

/// Minimal French/English localisation.
///
/// Strings are written inline as `tr('français', 'English')`, which keeps the
/// two versions side by side and needs no code generation. The language
/// follows the phone unless the user picks one in the settings.
class L10n {
  L10n._();

  /// User choice: 'auto' (follow the phone), 'fr' or 'en'.
  static String choice = 'auto';

  /// Language actually used: 'fr' or 'en'.
  static String lang = 'fr';

  static bool get en => lang == 'en';

  /// Applies [setting] ('auto', 'fr' or 'en'). [deviceLanguage] is only used
  /// for 'auto' and defaults to the phone's first preferred language.
  static void apply(String setting, {String? deviceLanguage}) {
    choice = setting;
    if (setting == 'fr' || setting == 'en') {
      lang = setting;
      return;
    }
    final device =
        deviceLanguage ?? PlatformDispatcher.instance.locale.languageCode;
    // French phones get French, every other language gets English.
    lang = device == 'fr' ? 'fr' : 'en';
  }

  /// Language tag for the TomTom turn instructions.
  static String get tomtomLanguage => en ? 'en-GB' : 'fr-FR';
}

/// Returns the [fr] or [en] text depending on the current language.
String tr(String fr, String en) => L10n.en ? en : fr;
