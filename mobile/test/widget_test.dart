import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker_app/main.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('FleetApi', () {
    test('sends login credentials and parses the access token', () async {
      final client = MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/api/v1/auth/login');
        expect(
          request.headers.entries.any(
            (entry) => entry.key.toLowerCase() == 'content-type' &&
                entry.value.contains('application/json'),
          ),
          isTrue,
        );
        expect(
          request.headers.entries.any(
            (entry) => entry.key.toLowerCase() == 'accept' &&
                entry.value == 'application/json',
          ),
          isTrue,
        );
        expect(request.body, contains('operator@example.com'));
        return http.Response(
          '{"access_token":"test-token","token_type":"bearer","expires_in":3600,'
          '"user":{"id":"user-1","email":"operator@example.com",'
          '"created_at":"2026-12-21T10:00:00Z"}}',
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final api = FleetApi(baseUrl: 'https://gps.example', client: client);
      final session = await api.login('operator@example.com', 'example-password');
      expect(session.accessToken, 'test-token');
      expect(session.email, 'operator@example.com');
      expect(session.userId, 'user-1');
      api.close();
    });

    test('parses GeoJSON longitude/latitude into fleet positions', () async {
      final client = MockClient((request) async {
        expect(request.url.path, '/api/v1/map/locations');
        expect(
          request.headers.entries.any(
            (entry) => entry.key.toLowerCase() == 'authorization' &&
                entry.value == 'Bearer test-token',
          ),
          isTrue,
        );
        return http.Response(
          '{"type":"FeatureCollection","features":[{'
          '"type":"Feature","id":"device-1",'
          '"geometry":{"type":"Point","coordinates":[80.2707,13.0827]},'
          '"properties":{"device_id":"device-1","name":"Van 01",'
          '"speed_kph":32.5,"heading_degrees":90,'
          '"recorded_at":"2026-12-21T10:00:00Z",'
          '"received_at":"2026-12-21T10:00:02Z"}}]}',
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final api = FleetApi(baseUrl: 'https://gps.example', client: client);
      api.setAccessToken('test-token');
      final positions = await api.getMapLocations();
      expect(positions, hasLength(1));
      expect(positions.single.name, 'Van 01');
      expect(positions.single.latitude, 13.0827);
      expect(positions.single.longitude, 80.2707);
      expect(positions.single.speedKph, 32.5);
      api.close();
    });

    test('surfaces API validation errors to the caller', () async {
      final client = MockClient((request) async {
        return http.Response(
          '{"detail":"An account with this email already exists"}',
          409,
          headers: {'content-type': 'application/json'},
        );
      });
      final api = FleetApi(baseUrl: 'https://gps.example', client: client);
      await expectLater(
        api.register('operator@example.com', 'long-enough-password'),
        throwsA(
          isA<FleetApiException>().having(
            (error) => error.message,
            'message',
            'An account with this email already exists',
          ),
        ),
      );
      api.close();
    });
    test('loads owned devices, location history and command state', () async {
      final client = MockClient((request) async {
        if (request.url.path == '/api/v1/devices') {
          return http.Response(
            '[{"id":"device-1","name":"Van 01","imei":"123456789012345",'
            '"protocol":"gt06","status":"provisioned",'
            '"last_seen":null,"created_at":"2026-12-21T10:00:00Z"}]',
            200,
          );
        }
        if (request.url.path == '/api/v1/devices/device-1/locations') {
          expect(request.url.queryParameters['limit'], '100');
          return http.Response(
            '[{"device_id":"device-1","latitude":13.0827,"longitude":80.2707,'
            '"speed_kph":30,"heading_degrees":180,"accuracy_m":5,'
            '"recorded_at":"2026-12-21T10:00:00Z",'
            '"received_at":"2026-12-21T10:00:02Z"}]',
            200,
          );
        }
        if (request.url.path == '/api/v1/devices/device-1/commands') {
          return http.Response(
            '[{"id":"command-1","device_id":"device-1",'
            '"command_type":"request_location","payload":{},'
            '"status":"queued","created_at":"2026-12-21T10:01:00Z",'
            '"delivered_at":null,"completed_at":null,"result_message":null}]',
            200,
          );
        }
        return http.Response('{"detail":"unexpected path"}', 404);
      });
      final api = FleetApi(baseUrl: 'https://gps.example', client: client);
      api.setAccessToken('test-token');

      final devices = await api.getDevices();
      final history = await api.getHistory('device-1');
      final commands = await api.getCommands('device-1');

      expect(devices.single.name, 'Van 01');
      expect(devices.single.imei, '123456789012345');
      expect(history.single.accuracyM, 5);
      expect(history.single.latitude, 13.0827);
      expect(commands.single.status, 'queued');
      expect(commands.single.commandType, 'request_location');
      api.close();
    });

    test('creates a reporting interval command with the API payload', () async {
      final client = MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/api/v1/devices/device-1/commands');
        expect(
          jsonDecode(request.body),
          {'command_type': 'set_reporting_interval', 'reporting_interval_seconds': 300},
        );
        return http.Response(
          '{"id":"command-2","device_id":"device-1",'
          '"command_type":"set_reporting_interval",'
          '"payload":{"reporting_interval_seconds":300},'
          '"status":"queued","created_at":"2026-12-21T10:02:00Z",'
          '"delivered_at":null,"completed_at":null,"result_message":null}',
          202,
        );
      });
      final api = FleetApi(baseUrl: 'https://gps.example', client: client);
      api.setAccessToken('test-token');
      final command = await api.createCommand(
        deviceId: 'device-1',
        commandType: 'set_reporting_interval',
        reportingIntervalSeconds: 300,
      );
      expect(command.payload['reporting_interval_seconds'], 300);
      expect(command.status, 'queued');
      api.close();
    });

  });

  testWidgets('shows login errors returned by the backend', (tester) async {
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/auth/login');
      return http.Response(
        '{"detail":"Invalid email or password"}',
        401,
        headers: {'content-type': 'application/json'},
      );
    });

    await tester.pumpWidget(
      GpsFleetApp(
        client: client,
        apiBaseUrl: 'https://gps.example',
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('auth-email')),
      'operator@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('auth-password')),
      'incorrect-password',
    );
    await tester.tap(find.byKey(const ValueKey('auth-submit')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const ValueKey('auth-error')), findsOneWidget);
    expect(find.text('Invalid email or password'), findsOneWidget);
  });
}
