// Review P2-6: the recovery push a Garmin sync triggers must never raise the
// OS "allow notifications?" prompt — it runs inside the connect flow or a
// background wake. Only resetForTest() used to install the no-prompt variant,
// so tests passed while production asked. This file deliberately never calls
// resetForTest(): it checks the production default.

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/sync/garmin_post_sync.dart';

void main() {
  test('the production default is the no-prompt recovery push', () {
    expect(
      identical(GarminPostSync.notifyRecoveryReady,
          GarminPostSync.recoveryReadyNoPrompt),
      isTrue,
    );
  });
}
