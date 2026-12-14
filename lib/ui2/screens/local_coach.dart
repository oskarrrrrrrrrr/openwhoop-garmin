import 'package:flutter/material.dart';

import '../../coach/local_coach.dart';
import '../ui2.dart';
import 'home_screen.dart' show repoOf;

/// Also available from setup, without applying any unsaved provider edits.
Widget localCoachScreen({
  required VoidCallback onSetup,
  Future<LocalCoachWeek> Function()? load,
}) => _LocalCoachScreen(onSetup: onSetup, load: load);

class _LocalCoachScreen extends StatefulWidget {
  const _LocalCoachScreen({required this.onSetup, this.load});

  final VoidCallback onSetup;
  final Future<LocalCoachWeek> Function()? load;

  @override
  State<_LocalCoachScreen> createState() => _LocalCoachScreenState();
}

class _LocalCoachScreenState extends State<_LocalCoachScreen> {
  late Future<LocalCoachWeek> _week = _read();

  Future<LocalCoachWeek> _read() async {
    if (widget.load != null) return widget.load!();
    final repo = repoOf(context);
    if (repo == null) throw StateError('Repository unavailable');
    return LocalCoachWeek.read(repo);
  }

  @override
  Widget build(BuildContext context) {
    final de = Localizations.localeOf(context).languageCode == 'de';
    final p = P.of(context);
    return appleSubPage(
      context,
      de ? 'Lokaler Coach' : 'Local coach',
      [
        Text(
          de
              ? 'Wähle eine Frage zu deinen letzten sieben Tagen. Die Antworten kommen aus deinen gespeicherten Werten und bleiben auf diesem Gerät. Hier arbeitet keine generative KI.'
              : 'Choose a question about the last seven days. Answers use your saved values and stay on this device. No generative AI is involved.',
          style: F.body.copyWith(color: p.ink2),
        ),
        const SizedBox(height: S.x3),
        FutureBuilder<LocalCoachWeek>(
          future: _week,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator.adaptive());
            }
            final week = snapshot.data;
            final failed = week == null || week.todayFailed || week.historyFailed;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (failed)
                  Text(
                    de
                        ? 'Einige Daten konnten nicht geladen werden. Versuche es erneut.'
                        : 'Some data could not be loaded. Please try again.',
                    style: F.body.copyWith(color: p.ink),
                  ),
                if (week != null && week.days.values.any((day) => day.isNotEmpty))
                  for (final topic in LocalCoachTopic.values)
                    _answer(week, topic, de, p)
                else if (!failed)
                  Text(
                    de
                        ? 'Noch keine Werte für Erholung, Schlaf oder Belastung in diesen sieben Tagen. Synchronisiere dein Wearable oder importiere deine Daten.'
                        : 'No recovery, sleep or strain values in these seven days. Sync your wearable or import your data.',
                    style: F.body.copyWith(color: p.ink),
                  ),
                TextButton(
                  onPressed: () {
                    final next = _read();
                    setState(() {
                      _week = next;
                    });
                  },
                  child: Text(de ? 'Neu laden' : 'Reload'),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: S.x3),
        BigButton(
          de ? 'KI-Chat einrichten' : 'Set up AI chat',
          onTap: widget.onSetup,
          soft: true,
        ),
      ],
    );
  }

  Widget _answer(LocalCoachWeek week, LocalCoachTopic topic, bool de, P p) {
    final question = switch (topic) {
      LocalCoachTopic.recovery => de ? 'Wie ist meine Erholung?' : 'How is my recovery?',
      LocalCoachTopic.sleep => de ? 'Wie lange habe ich geschlafen?' : 'How long did I sleep?',
      LocalCoachTopic.strain => de ? 'Wie hoch ist meine Belastung?' : 'What is my strain?',
    };
    String show(num? n) {
      if (n == null) return '—';
      if (topic == LocalCoachTopic.sleep) {
        final min = n.round();
        return '${min ~/ 60} h ${min % 60} min';
      }
      if (topic == LocalCoachTopic.recovery) return '${n.round()} / 100';
      final v = n.toStringAsFixed(1);
      return '${de ? v.replaceAll('.', ',') : v} / 21';
    }

    final today = week.days.keys.first;
    final value = week.days[today]![topic];
    final count = week.days.values.where((d) => d.containsKey(topic)).length;
    return ExpansionTile(
      title: Text(question, style: F.body.copyWith(color: p.ink)),
      subtitle: Text(
        '${de ? "Heute" : "Today"} · ${show(value)}\n'
        '${de ? "Werte an $count von 7 Tagen" : "Values on $count of 7 days"}',
        style: F.cap.copyWith(color: p.ink2),
      ),
      children: [
        if (value == null && !week.todayFailed)
          Text(
            de ? 'Für heute liegt noch kein gesicherter Wert vor.' : 'No settled value for today yet.',
            style: F.cap.copyWith(color: p.ink2),
          ),
        for (final day in week.days.entries)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: S.x1),
            child: Text('${day.key} · ${show(day.value[topic])}',
                style: F.body.copyWith(color: p.ink)),
          ),
      ],
    );
  }
}
