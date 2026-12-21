import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Android Autofill uses an app-owned RemoteViews-safe layout', () {
    final activity =
        File(
          'android/app/src/main/kotlin/top/vollate/pars_gui/autofill/'
          'ParsAutofillUnlockActivity.kt',
        ).readAsStringSync();
    final layout =
        File(
          'android/app/src/main/res/layout/pars_autofill_presentation.xml',
        ).readAsStringSync();

    expect(activity, contains('R.layout.pars_autofill_presentation'));
    expect(activity, isNot(contains('android.R.layout.simple_list_item_2')));
    expect(layout, contains('<LinearLayout'));
    expect(layout, contains('<TextView'));
    expect(layout, isNot(contains('TwoLineListItem')));
  });

  test('Autofill unlock presentation consumes localized resources', () {
    final activity =
        File(
          'android/app/src/main/kotlin/top/vollate/pars_gui/autofill/'
          'ParsAutofillUnlockActivity.kt',
        ).readAsStringSync();

    for (final resource in <String>[
      'R.string.autofill_biometric_title',
      'R.string.autofill_biometric_use_passphrase',
      'R.string.autofill_passphrase_rejected',
      'R.string.autofill_password_source',
    ]) {
      expect(activity, contains(resource));
    }
    expect(activity, isNot(contains('.setTitle("Unlock Pars")')));
    expect(activity, isNot(contains('"Fill the selected password"')));
    expect(activity, isNot(contains('"Pars password"')));
    final service =
        File(
          'android/app/src/main/kotlin/top/vollate/pars_gui/autofill/'
          'ParsAutofillService.kt',
        ).readAsStringSync();
    expect(service, contains('R.string.autofill_candidate_title'));
  });

  test('iOS credential provider consumes its localized auth reason', () {
    final controller =
        File(
          'ios/ParsCredentialProvider/CredentialProviderViewController.swift',
        ).readAsStringSync();

    expect(controller, contains('NSLocalizedString('));
    expect(controller, contains('autofill_authentication_reason'));
    expect(
      controller,
      isNot(contains('localizedReason: "Unlock Pars to fill this password"')),
    );
  });

  test('authentication PendingIntents have unique, reusable identities', () {
    final activity =
        File(
          'android/app/src/main/kotlin/top/vollate/pars_gui/autofill/'
          'ParsAutofillUnlockActivity.kt',
        ).readAsStringSync();

    expect(activity, contains('UUID.randomUUID().toString()'));
    expect(activity, contains('.scheme("pars-autofill")'));
    expect(activity, isNot(contains('PendingIntent.FLAG_ONE_SHOT')));
    expect(activity, contains('PendingIntent.FLAG_MUTABLE'));
  });

  test('search is a separate, authenticated choice even without a match', () {
    const native = 'android/app/src/main/kotlin/top/vollate/pars_gui/autofill/';
    final service = File('${native}ParsAutofillService.kt').readAsStringSync();
    final provider =
        File('${native}ParsCredentialProviderService.kt').readAsStringSync();
    final picker = File('${native}ParsAutofillSearch.kt').readAsStringSync();
    final activity =
        File('${native}ParsAutofillUnlockActivity.kt').readAsStringSync();
    expect(service, contains('R.string.autofill_no_matches_title'));
    expect(service, contains('R.string.autofill_search_title'));
    expect(
      service,
      contains(
        'response.addDataset(datasetFor(parsed, matches, candidate = null))',
      ),
    );
    expect(
      service,
      contains('Dataset.Builder(presentation).setAuthentication(auth)'),
    );
    expect(service, isNot(contains('AutofillValue.forText')));
    expect(provider, contains('response.addAction(searchAction('));
    expect(picker, contains('expectedGeneration = generation'));
    expect(picker, contains('website = null'));
    expect(picker, contains('appName = null'));
    expect(picker, isNot(contains('resolveCredential(')));
    expect(activity, contains('selectedPath == null'));
    expect(activity, contains('onSelect = { beginUnlock(it, generation) }'));
    for (final locale in ['values', 'values-zh']) {
      final resources =
          File(
            'android/app/src/main/res/$locale/strings.xml',
          ).readAsStringSync();
      for (final key in [
        'autofill_search_title',
        'autofill_search_hint',
        'autofill_fill_for',
        'autofill_cancel',
      ]) {
        expect(resources, contains('name="$key"'));
      }
    }
  });

  test(
    'iOS keeps the picker open and searches without service constraints',
    () {
      const provider = 'ios/ParsCredentialProvider';
      final controller =
          File(
            '$provider/CredentialProviderViewController.swift',
          ).readAsStringSync();
      final native =
          File('ios/Shared/ParsAutofillNative.swift').readAsStringSync();
      expect(controller, contains('UISearchBarDelegate'));
      expect(controller, contains('searchBar.becomeFirstResponder()'));
      expect(controller, contains('searchTask?.cancel()'));
      expect(native, contains('website: nil, query: search'));
      for (final locale in ['en', 'zh-Hans']) {
        final resources =
            File(
              '$provider/$locale.lproj/Localizable.strings',
            ).readAsStringSync();
        expect(resources, contains('"autofill_search_hint"'));
        expect(resources, contains('"autofill_no_matches"'));
      }
    },
  );
}
