import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/state/locale_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('only en, it, fr, de, es are supported locales', () {
    final codes = AppLocalizations.supportedLocales
        .map((l) => l.languageCode)
        .toSet();
    expect(codes, {'en', 'it', 'fr', 'de', 'es'});
  });

  test('Italian localization resolves cleanly with key strings', () {
    final it = lookupAppLocalizations(const Locale('it'));
    expect(it.localeName, 'it');
    expect(it.appTitle, 'Poohw');
    expect(it.profileLanguage, 'Lingua');
    expect(it.languageSystemDefault, isNotEmpty);
    expect(it.actionSave, 'Salva');
    expect(it.actionCancel, 'Annulla');
  });

  test('LocaleController falls back to system default for removed locales', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'locale_override': 'ru'});
    final ctrl = await LocaleController.bootstrap();
    expect(ctrl.code, isNull);

    SharedPreferences.setMockInitialValues({'locale_override': 'it'});
    final ctrlIt = await LocaleController.bootstrap();
    expect(ctrlIt.code, 'it');
  });
}
