import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;

import 'app_localizations.dart';
import 'app_localizations_en.dart';

// gen-l10n still builds its default list with the legacy SDK UI delegates.
const parsLocalizationDelegates = <LocalizationsDelegate<dynamic>>[
  AppLocalizations.delegate,
  GlobalMaterialLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
];

final AppLocalizations _englishFallback = AppLocalizationsEn();

extension ParsLocalizations on BuildContext {
  AppLocalizations get l10n =>
      Localizations.of<AppLocalizations>(this, AppLocalizations) ??
      _englishFallback;
}

extension EntryFieldLabels on AppLocalizations {
  String entryFieldLabel(String key) => switch (key) {
    'login' => entryLogin,
    'username' => entryUsername,
    'user' => entryUser,
    'email' => emailField,
    'url' => entryUrl,
    'website' => entryWebsite,
    'service' => entryService,
    'android-package' || 'android_package' => entryAndroidPackage,
    'totp' => entryTotp,
    'otp' => entryOtp,
    'note' => entryNote,
    _ => key,
  };
}
