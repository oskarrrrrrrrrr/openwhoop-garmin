import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/coach/coach_interactive.dart';
import 'package:openstrap_edge/ui2/screens/coach_interactive_view.dart';
import 'package:openstrap_edge/ui2/screens/coach_model_sheet.dart' show coachModelHint, coachModelFamily;

void main() {
  test('choices parse loosely and cap at five', () {
    final o = coachChoicesOf({
      'type': 'choices',
      'options': [
        'Schlaf',
        {'label': 'HRV', 'prompt': 'Warum ist meine HRV gesunken?'},
        {'title': 'Ohne Prompt'},
        {'label': ''},
        42,
        'a', 'b', 'c',
      ],
    });
    expect(o, hasLength(5));
    expect(o[0].prompt, 'Schlaf');
    expect(o[1].prompt, 'Warum ist meine HRV gesunken?');
    expect(o[2].prompt, 'Ohne Prompt');
  });

  test('cards keep known tones only', () {
    final c = coachCardsOf({
      'cards': [
        {'title': 'Lockerer Lauf', 'tone': 'GOOD', 'value': '30 min'},
        {'title': 'Ruhetag', 'tone': 'purple'},
        {'body': 'no title'},
      ],
    });
    expect(c.map((e) => e.tone), ['good', 'neutral']);
  });

  test('empty interactive blocks are refused back to the model', () {
    expect(coachInteractiveProblem({'type': 'choices', 'options': []}), isNotNull);
    expect(coachInteractiveProblem({'type': 'cards'}), isNotNull);
    expect(coachInteractiveProblem({'type': 'choices', 'options': ['x']}), isNull);
    expect(isCoachInteractive({'type': 'Choices'}), isTrue);
    expect(isCoachInteractive({'type': 'line'}), isFalse);
  });

  testWidgets('tapping a chip or card sends its prompt; inert when busy', (t) async {
    String? sent;
    Widget build(ValueChanged<String>? onPick) => MaterialApp(
          home: Scaffold(
            body: Column(children: [
              CoachInteractive(
                spec: const {
                  'type': 'choices',
                  'options': [
                    {'label': 'Schlaf', 'prompt': 'Wie war mein Schlaf?'}
                  ],
                },
                onPick: onPick,
              ),
              CoachInteractive(
                spec: const {
                  'type': 'cards',
                  'cards': [
                    {'title': 'Ruhetag', 'body': 'Erholung zuerst', 'prompt': 'Plane einen Ruhetag'}
                  ],
                },
                onPick: onPick,
              ),
            ]),
          ),
        );
    await t.pumpWidget(build((s) => sent = s));
    await t.tap(find.text('Schlaf'));
    expect(sent, 'Wie war mein Schlaf?');
    await t.tap(find.text('Ruhetag'));
    expect(sent, 'Plane einen Ruhetag');

    sent = null;
    await t.pumpWidget(build(null));
    await t.tap(find.text('Schlaf'), warnIfMissed: false);
    expect(sent, isNull);
  });

  test('model hints', () {
    expect(coachModelHint('gpt-5.4-mini', true), 'Schnell und sparsam');
    expect(coachModelHint('gpt-5.5-pro', false), 'Highest quality, slower');
    expect(coachModelHint('gpt-5.5', true), isNull);
    expect(coachModelFamily('gpt-6.3-astra'), (family: 'astra', version: '6.3'));
    expect(coachModelFamily('gpt-6-sol'), (family: 'sol', version: '6'));
    expect(coachModelFamily('claude-opus-5'), isNull);
  });
}
