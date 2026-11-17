import 'package:bierliste/models/user.dart';
import 'package:bierliste/screens/register_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('registration limits username input to 25 characters', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: RegisterPage()));
    final field = find.widgetWithText(TextFormField, 'Benutzername');
    expect(
      tester
          .widget<TextField>(
            find.descendant(of: field, matching: find.byType(TextField)),
          )
          .maxLength,
      User.maxUsernameLength,
    );
    await tester.enterText(field, 'W' * 26);
    expect(tester.widget<TextFormField>(field).controller!.text, 'W' * 25);
  });
  test(
    'username boundaries are shared by registration and profile editing',
    () {
      expect(User.validateUsername('Moritz Johannemann'), isNull);
      expect(User.validateUsername('W' * 25), isNull);
      expect(User.validateUsername('W' * 26), isNotNull);
      expect(User.validateUsername('  '), isNotNull);
      expect(User.validateUsername('ab'), isNotNull);
    },
  );
}
