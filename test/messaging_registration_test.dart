import 'dart:async';

import 'package:bierliste/services/android_notification_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'registration forwards stream errors and cancels its listener',
    () async {
      final registrations = StreamController<String>.broadcast(sync: true);
      try {
        await expectLater(
          registerMessagingInstallation(
            register: () async =>
                registrations.addError(StateError('native stream failed')),
            registrations: registrations.stream,
          ),
          throwsStateError,
        );
        expect(registrations.hasListener, isFalse);
      } finally {
        await registrations.close();
      }
    },
  );
  test('registration listens before register and returns a trimmed installation ID', () async {
    final registrations = StreamController<String>.broadcast(sync: true);
    try {
      expect(
        await registerMessagingInstallation(
          register: () async {
            registrations.add('');
            registrations.add(' installation-id ');
          },
          registrations: registrations.stream,
        ),
        'installation-id',
      );
      expect(registrations.hasListener, isFalse);
    } finally {
      await registrations.close();
    }
  });

  test('registration cancels its listener on native failure', () async {
    final registrations = StreamController<String>.broadcast();
    try {
      await expectLater(
        registerMessagingInstallation(
          register: () async => throw StateError('registration failed'),
          registrations: registrations.stream,
        ),
        throwsStateError,
      );
      expect(registrations.hasListener, isFalse);
    } finally {
      await registrations.close();
    }
  });

  test(
    'registration times out and cancels its listener if native never responds',
    () async {
      final registrations = StreamController<String>.broadcast();
      try {
        await expectLater(
          registerMessagingInstallation(
            register: () async {},
            registrations: registrations.stream,
            timeout: const Duration(milliseconds: 10),
          ),
          throwsA(isA<TimeoutException>()),
        );
        expect(registrations.hasListener, isFalse);
      } finally {
        await registrations.close();
      }
    },
  );
}
