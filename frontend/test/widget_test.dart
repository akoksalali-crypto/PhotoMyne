import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:photomyne_app/main.dart';

void main() {
  testWidgets('HomeScreen renders PhotoMyne AI header and scan button', (WidgetTester tester) async {
    await tester.pumpWidget(const ProviderScope(child: PhotoMyneApp()));
    await tester.pumpAndSettle();

    expect(find.text('PhotoMyne AI'), findsOneWidget);
    expect(find.text('Albüm Tara'), findsOneWidget);
  });
}
