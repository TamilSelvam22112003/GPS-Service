import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker_app/main.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('shows server health and clearly labels the unfinished fleet API',
      (tester) async {
    final client = MockClient((request) async {
      expect(request.url.path, '/health');
      return http.Response(
        '{"status":"ok","service":"gps-service","active_tracker_connections":2}',
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    await tester.pumpWidget(GpsFleetApp(client: client));
    await tester.pumpAndSettle();

    expect(find.text('GPS Fleet'), findsOneWidget);
    expect(find.text('Server connected'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('No devices available yet'), findsOneWidget);
  });
}
