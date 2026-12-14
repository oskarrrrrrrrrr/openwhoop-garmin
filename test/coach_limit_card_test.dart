// The limit card and the status line are what a user sees when a ChatGPT
// model is out of quota and while the coach works. Neither can be forced on a
// real device on demand (the plan decides when a model is limited), so they
// are pinned here.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/coach/coach_chatgpt.dart';
import 'package:openstrap_edge/coach/coach_engine.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/screens/coach.dart' show CoachErrorCard;
import 'package:openstrap_edge/ui2/screens/coach_text.dart';

Future<void> _pump(WidgetTester t, Locale locale, Widget child) =>
    t.pumpWidget(MaterialApp(
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ));

void main() {
  final limit = chatGptErrorMessage(
    429,
    'subscription_sharing_usage_limit_exceeded',
    null,
  );

  testWidgets('a usage limit offers to switch the model, in German', (t) async {
    var model = 0, settings = 0;
    await _pump(
      t,
      const Locale('de'),
      CoachErrorCard(
        limit,
        onModel: () => model++,
        onSettings: () => settings++,
      ),
    );
    expect(find.text('Limit für dieses Modell erreicht'), findsOneWidget);
    expect(find.text('Modell wechseln'), findsOneWidget);
    await t.tap(find.text('Modell wechseln'));
    expect((model, settings), (1, 0));
  });

  testWidgets('a usage limit offers to switch the model, in English',
      (t) async {
    var model = 0;
    await _pump(
      t,
      const Locale('en'),
      CoachErrorCard(limit, onModel: () => model++, onSettings: () {}),
    );
    expect(find.text('Limit reached for this model'), findsOneWidget);
    await t.tap(find.text('Switch model'));
    expect(model, 1);
  });

  testWidgets('any other failure points at the AI settings', (t) async {
    var model = 0, settings = 0;
    final l = lookupAppLocalizations(const Locale('de'));
    await _pump(
      t,
      const Locale('de'),
      CoachErrorCard(
        chatGptErrorMessage(503, 'subscription_sharing_usage_unavailable', null),
        onModel: () => model++,
        onSettings: () => settings++,
      ),
    );
    expect(find.text('Modell wechseln'), findsNothing);
    await t.tap(find.text(l.coachSetupNavTitle));
    expect((model, settings), (0, 1));
  });

  test('every status line is translated in every shipped language', () {
    for (final locale in AppLocalizations.supportedLocales) {
      if (locale.languageCode == 'en') continue;
      final l = lookupAppLocalizations(locale);
      for (final line in CoachEngine.statusLines) {
        expect(
          coachPresentationText(l, line),
          isNot(line),
          reason: '${locale.languageCode}: "$line" stays English',
        );
      }
    }
    final de = lookupAppLocalizations(const Locale('de'));
    expect(
      coachPresentationText(de, 'Asking your heart rate a few questions…'),
      'Stelle deinem Puls ein paar Fragen…',
    );
  });
}
