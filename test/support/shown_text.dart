// Section, ScreenTitle and the tile headers draw their title upper-cased
// ("WEARABLE NUMBERS") and keep the written title as the Text's
// semanticsLabel, which is what a screen reader speaks. `find.text` compares
// the drawn string only, so a finder for the written title finds nothing —
// and a `findsNothing` check against it passes whether the title is there or
// not. This finder accepts either: what is drawn, or what is spoken.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// A [Text] that draws [text], or draws it transformed and speaks [text].
Finder findShown(String text, {bool skipOffstage = true}) => find.byWidgetPredicate(
      (w) => w is Text && (w.data == text || w.semanticsLabel == text),
      description: 'text "$text" (drawn or spoken)',
      skipOffstage: skipOffstage,
    );
