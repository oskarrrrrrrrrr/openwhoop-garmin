// Interactive coach blocks: tappable answers instead of prose questions.
//
// The model emits them through the same `render` tool as its figures, in the
// spirit of agent-to-UI protocols (A2UI): a small, declarative component
// vocabulary the app draws with its own widgets. Nothing executes — a tap only
// sends the option's `prompt` back as the user's next message, so the user
// sees exactly what is asked on their behalf.
//
// Parsing is soft like the figures: LLM output is liberal. Unusable entries
// are dropped; a block with nothing tappable left is refused back to the model.

/// The `render` types that are interactive rather than figures.
const kCoachInteractiveTypes = {'choices', 'cards'};

/// One tappable follow-up.
class CoachChoice {
  final String label;
  final String prompt;
  final String? icon;
  const CoachChoice({required this.label, required this.prompt, this.icon});
}

/// One tappable card.
class CoachCard {
  final String title;
  final String? body;
  final String? value;
  final String? icon;
  final String tone;
  final String? prompt;
  const CoachCard({
    required this.title,
    this.body,
    this.value,
    this.icon,
    this.tone = 'neutral',
    this.prompt,
  });
}

String? _text(dynamic v, {int max = 400}) {
  if (v == null) return null;
  final s = v.toString().trim();
  if (s.isEmpty) return null;
  return s.length > max ? '${s.substring(0, max - 1)}…' : s;
}

List<dynamic> _list(dynamic v) {
  if (v is List) return v;
  if (v is Map) {
    for (final k in const ['items', 'options', 'cards']) {
      if (v[k] is List) return v[k] as List;
    }
  }
  return const [];
}

const _tones = {'good', 'warn', 'bad', 'neutral'};

/// The options of a `choices` block, at most five.
List<CoachChoice> coachChoicesOf(Map<String, dynamic> spec) => [
      for (final o in _list(spec['options'] ?? spec['choices'] ?? spec['items']))
        if (o is String && _text(o, max: 80) != null)
          CoachChoice(label: _text(o, max: 80)!, prompt: _text(o)!)
        else if (o is Map && _text(o['label'] ?? o['title'] ?? o['text'], max: 80) != null)
          CoachChoice(
            label: _text(o['label'] ?? o['title'] ?? o['text'], max: 80)!,
            prompt: _text(o['prompt'] ?? o['value'] ?? o['label'] ?? o['title'] ?? o['text'])!,
            icon: _text(o['icon'], max: 24),
          ),
    ].take(5).toList();

/// The cards of a `cards` block, at most four.
List<CoachCard> coachCardsOf(Map<String, dynamic> spec) => [
      for (final o in _list(spec['cards'] ?? spec['items'] ?? spec['options']))
        if (o is Map && _text(o['title'] ?? o['label'], max: 80) != null)
          CoachCard(
            title: _text(o['title'] ?? o['label'], max: 80)!,
            body: _text(o['body'] ?? o['text'] ?? o['description'], max: 240),
            value: _text(o['value'], max: 24),
            icon: _text(o['icon'], max: 24),
            tone: _tones.contains('${o['tone']}'.toLowerCase())
                ? '${o['tone']}'.toLowerCase()
                : 'neutral',
            prompt: _text(o['prompt']),
          ),
    ].take(4).toList();

/// Why [spec] cannot be shown, phrased for the model, or null when it can.
String? coachInteractiveProblem(Map<String, dynamic> spec) {
  final type = '${spec['type']}'.toLowerCase();
  if (type == 'choices' && coachChoicesOf(spec).isEmpty) {
    return 'choices needs "options": [{"label": "...", "prompt": "..."}].';
  }
  if (type == 'cards' && coachCardsOf(spec).isEmpty) {
    return 'cards needs "cards": [{"title": "...", "body": "...", "prompt": "..."}].';
  }
  return null;
}
