import 'dart:convert';

import 'package:bierliste/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMessageHandler('flutter/assets', null);
    rootBundle.evict('config.env');
    dotenv.clean();
  });

  test(
    'startup loads Google configuration from the Android-safe asset name',
    () async {
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        expect(utf8.decode(message!.buffer.asUint8List()), 'config.env');
        return ByteData.sublistView(
          Uint8List.fromList(
            utf8.encode(
              'GOOGLE_WEB_CLIENT_ID=test-client.googleusercontent.com',
            ),
          ),
        );
      });
      await loadEnvironment();
      expect(
        dotenv.env['GOOGLE_WEB_CLIENT_ID'],
        'test-client.googleusercontent.com',
      );
    },
  );

  test('missing optional configuration does not abort startup', () async {
    messenger.setMockMessageHandler('flutter/assets', (_) async => null);
    await loadEnvironment();
    expect(dotenv.isInitialized, isTrue);
    expect(dotenv.env, isEmpty);
  });

  test('empty optional configuration does not abort startup', () async {
    messenger.setMockMessageHandler('flutter/assets', (_) async => ByteData(0));
    await loadEnvironment();
    expect(dotenv.isInitialized, isTrue);
    expect(dotenv.env, isEmpty);
  });
}
