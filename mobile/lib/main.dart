import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

const String defaultApiBaseUrl = String.fromEnvironment(
  'GPS_API_BASE_URL',
  defaultValue: 'http://10.0.2.2:8000',
);

void main() {
  runApp(const GpsFleetApp());
}

class FleetApiException implements Exception {
  const FleetApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class FleetApi {
  FleetApi({
    required this.baseUrl,
    http.Client? client,
  }) : _client = client ?? http.Client();

  String baseUrl;
  final http.Client _client;
  String? accessToken;

  void setAccessToken(String? value) {
    accessToken = value;
  }

  Uri _uri(String path) {
    final root = baseUrl.replaceFirst(RegExp(r'/+$'), '');
    return Uri.parse(root + path);
  }

  Future<dynamic> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final request = http.Request(method, _uri(path));
    request.headers['Accept'] = 'application/json';
    if (accessToken != null) {
      request.headers['Authorization'] = 'Bearer ' + accessToken!;
    }
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }

    final streamed = await _client.send(request).timeout(
          const Duration(seconds: 15),
        );
    final response = await http.Response.fromStream(streamed);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      var message = 'Request failed with HTTP ' + response.statusCode.toString();
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) {
          final detail = decoded['detail'];
          if (detail is String && detail.isNotEmpty) {
            message = detail;
          } else if (detail != null) {
            message = detail.toString();
          }
        }
      } catch (_) {
        if (response.body.isNotEmpty) {
          message = response.body;
        }
      }
      throw FleetApiException(message, statusCode: response.statusCode);
    }

    if (response.statusCode == 204 || response.body.isEmpty) {
      return null;
    }
    return jsonDecode(response.body);
  }

  Future<TokenSession> login(String email, String password) async {
    final result = await _request(
      'POST',
      '/api/v1/auth/login',
      body: {'email': email, 'password': password},
    );
    return TokenSession.fromJson(result as Map<String, dynamic>);
  }

  Future<TokenSession> register(String email, String password) async {
    final result = await _request(
      'POST',
      '/api/v1/auth/register',
      body: {'email': email, 'password': password},
    );
    return TokenSession.fromJson(result as Map<String, dynamic>);
  }

  Future<List<FleetDevice>> getDevices() async {
    final result = await _request('GET', '/api/v1/devices') as List<dynamic>;
    return result
        .map((item) => FleetDevice.fromJson(item as Map<String, dynamic>))
        .toList();
  }

  Future<FleetDeviceCreated> createDevice({
    required String name,
    required String imei,
    required String protocol,
  }) async {
    final result = await _request(
      'POST',
      '/api/v1/devices',
      body: {'name': name, 'imei': imei, 'protocol': protocol},
    );
    return FleetDeviceCreated.fromJson(result as Map<String, dynamic>);
  }

  Future<List<FleetPosition>> getMapLocations() async {
    final result = await _request(
      'GET',
      '/api/v1/map/locations',
    ) as Map<String, dynamic>;
    final features = result['features'];
    if (features is! List<dynamic>) {
      throw const FormatException('Map response does not contain GeoJSON features');
    }
    return features
        .whereType<Map<String, dynamic>>()
        .map(FleetPosition.fromGeoJson)
        .toList();
  }

  Future<List<FleetLocation>> getHistory(String deviceId) async {
    final result = await _request(
      'GET',
      '/api/v1/devices/' + deviceId + '/locations?limit=100',
    ) as List<dynamic>;
    return result
        .map((item) => FleetLocation.fromJson(item as Map<String, dynamic>))
        .toList();
  }

  Future<List<FleetCommand>> getCommands(String deviceId) async {
    final result = await _request(
      'GET',
      '/api/v1/devices/' + deviceId + '/commands?limit=100',
    ) as List<dynamic>;
    return result
        .map((item) => FleetCommand.fromJson(item as Map<String, dynamic>))
        .toList();
  }

  Future<FleetCommand> createCommand({
    required String deviceId,
    required String commandType,
    int? reportingIntervalSeconds,
  }) async {
    final body = <String, dynamic>{'command_type': commandType};
    if (reportingIntervalSeconds != null) {
      body['reporting_interval_seconds'] = reportingIntervalSeconds;
    }
    final result = await _request(
      'POST',
      '/api/v1/devices/' + deviceId + '/commands',
      body: body,
    );
    return FleetCommand.fromJson(result as Map<String, dynamic>);
  }

  Future<Map<String, dynamic>> health() async {
    final result = await _request('GET', '/health');
    return result as Map<String, dynamic>;
  }

  void close() {
    _client.close();
  }
}

Future<bool> configureApiServer(BuildContext context, FleetApi api) async {
  final controller = TextEditingController(text: api.baseUrl);
  final selected = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Server connection'),
      content: TextField(
        controller: controller,
        keyboardType: TextInputType.url,
        autocorrect: false,
        decoration: const InputDecoration(
          labelText: 'API base URL',
          hintText: 'http://192.168.1.10:8000',
          helperText:
              'On a physical phone, use the Ubuntu server LAN IP. '
              '10.0.2.2 is for Android emulators.',
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  controller.dispose();
  if (selected == null || selected.isEmpty) return false;

  final uri = Uri.tryParse(selected);
  if (uri == null ||
      !uri.hasAuthority ||
      (uri.scheme != 'http' && uri.scheme != 'https')) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid http:// or https:// URL.')),
      );
    }
    return false;
  }

  final normalized = selected.replaceFirst(RegExp(r'/+
  const TokenSession({
    required this.accessToken,
    required this.email,
    required this.userId,
    required this.expiresIn,
  });

  final String accessToken;
  final String email;
  final String userId;
  final int expiresIn;

  factory TokenSession.fromJson(Map<String, dynamic> json) {
    final user = json['user'] as Map<String, dynamic>;
    return TokenSession(
      accessToken: json['access_token'] as String,
      email: user['email'] as String,
      userId: user['id'] as String,
      expiresIn: json['expires_in'] as int,
    );
  }
}

class FleetDevice {
  const FleetDevice({
    required this.id,
    required this.name,
    required this.imei,
    required this.protocol,
    required this.status,
    required this.createdAt,
    this.lastSeen,
  });

  final String id;
  final String name;
  final String imei;
  final String protocol;
  final String status;
  final DateTime createdAt;
  final DateTime? lastSeen;

  factory FleetDevice.fromJson(Map<String, dynamic> json) {
    return FleetDevice(
      id: json['id'] as String,
      name: json['name'] as String,
      imei: json['imei'] as String,
      protocol: json['protocol'] as String,
      status: json['status'] as String,
      createdAt: DateTime.parse(json['created_at'] as String),
      lastSeen: json['last_seen'] == null
          ? null
          : DateTime.parse(json['last_seen'] as String),
    );
  }
}

class FleetDeviceCreated extends FleetDevice {
  const FleetDeviceCreated({
    required super.id,
    required super.name,
    required super.imei,
    required super.protocol,
    required super.status,
    required super.createdAt,
    super.lastSeen,
    required this.deviceToken,
  });

  final String deviceToken;

  factory FleetDeviceCreated.fromJson(Map<String, dynamic> json) {
    final device = FleetDevice.fromJson(json);
    return FleetDeviceCreated(
      id: device.id,
      name: device.name,
      imei: device.imei,
      protocol: device.protocol,
      status: device.status,
      createdAt: device.createdAt,
      lastSeen: device.lastSeen,
      deviceToken: json['device_token'] as String,
    );
  }
}

class FleetLocation {
  const FleetLocation({
    required this.deviceId,
    required this.latitude,
    required this.longitude,
    required this.recordedAt,
    this.speedKph,
    this.headingDegrees,
    this.accuracyM,
  });

  final String deviceId;
  final double latitude;
  final double longitude;
  final DateTime recordedAt;
  final double? speedKph;
  final double? headingDegrees;
  final double? accuracyM;

  factory FleetLocation.fromJson(Map<String, dynamic> json) {
    return FleetLocation(
      deviceId: json['device_id'] as String,
      latitude: (json['latitude'] as num).toDouble(),
      longitude: (json['longitude'] as num).toDouble(),
      recordedAt: DateTime.parse(json['recorded_at'] as String),
      speedKph: (json['speed_kph'] as num?)?.toDouble(),
      headingDegrees: (json['heading_degrees'] as num?)?.toDouble(),
      accuracyM: (json['accuracy_m'] as num?)?.toDouble(),
    );
  }
}

class FleetPosition extends FleetLocation {
  const FleetPosition({
    required super.deviceId,
    required super.latitude,
    required super.longitude,
    required super.recordedAt,
    required this.name,
    super.speedKph,
    super.headingDegrees,
  });

  final String name;

  factory FleetPosition.fromGeoJson(Map<String, dynamic> feature) {
    final geometry = feature['geometry'] as Map<String, dynamic>;
    final coordinates = geometry['coordinates'] as List<dynamic>;
    final properties = feature['properties'] as Map<String, dynamic>;
    if (coordinates.length < 2) {
      throw const FormatException('GeoJSON Point must contain longitude and latitude');
    }
    return FleetPosition(
      deviceId: properties['device_id'] as String,
      name: properties['name'] as String? ?? 'GPS device',
      longitude: (coordinates[0] as num).toDouble(),
      latitude: (coordinates[1] as num).toDouble(),
      recordedAt: DateTime.parse(properties['recorded_at'] as String),
      speedKph: (properties['speed_kph'] as num?)?.toDouble(),
      headingDegrees: (properties['heading_degrees'] as num?)?.toDouble(),
    );
  }
}

class FleetCommand {
  const FleetCommand({
    required this.id,
    required this.deviceId,
    required this.commandType,
    required this.payload,
    required this.status,
    required this.createdAt,
    this.deliveredAt,
    this.completedAt,
    this.resultMessage,
  });

  final String id;
  final String deviceId;
  final String commandType;
  final Map<String, dynamic> payload;
  final String status;
  final DateTime createdAt;
  final DateTime? deliveredAt;
  final DateTime? completedAt;
  final String? resultMessage;

  factory FleetCommand.fromJson(Map<String, dynamic> json) {
    return FleetCommand(
      id: json['id'] as String,
      deviceId: json['device_id'] as String,
      commandType: json['command_type'] as String,
      payload: (json['payload'] as Map?)?.cast<String, dynamic>() ?? const {},
      status: json['status'] as String,
      createdAt: DateTime.parse(json['created_at'] as String),
      deliveredAt: json['delivered_at'] == null
          ? null
          : DateTime.parse(json['delivered_at'] as String),
      completedAt: json['completed_at'] == null
          ? null
          : DateTime.parse(json['completed_at'] as String),
      resultMessage: json['result_message'] as String?,
    );
  }
}

class GpsFleetApp extends StatefulWidget {
  const GpsFleetApp({
    super.key,
    this.client,
    this.apiBaseUrl,
  });

  final http.Client? client;
  final String? apiBaseUrl;

  @override
  State<GpsFleetApp> createState() => _GpsFleetAppState();
}

class _GpsFleetAppState extends State<GpsFleetApp> {
  late final FleetApi _api;
  TokenSession? _session;

  @override
  void initState() {
    super.initState();
    _api = FleetApi(
      baseUrl: widget.apiBaseUrl ?? defaultApiBaseUrl,
      client: widget.client,
    );
  }

  @override
  void dispose() {
    _api.close();
    super.dispose();
  }

  void _onAuthenticated(TokenSession session) {
    _api.setAccessToken(session.accessToken);
    setState(() => _session = session);
  }

  void _logout() {
    _api.setAccessToken(null);
    setState(() => _session = null);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'GPS Fleet',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF176B87)),
        scaffoldBackgroundColor: const Color(0xFFF3F6FA),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFFF3F6FA),
          foregroundColor: Color(0xFF13243A),
        ),
      ),
      home: _session == null
          ? AuthPage(api: _api, onAuthenticated: _onAuthenticated)
          : FleetHome(
              key: ValueKey(_session!.userId),
              api: _api,
              email: _session!.email,
              onLogout: _logout,
            ),
    );
  }
}

class AuthPage extends StatefulWidget {
  const AuthPage({
    super.key,
    required this.api,
    required this.onAuthenticated,
  });

  final FleetApi api;
  final ValueChanged<TokenSession> onAuthenticated;

  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isRegister = false;
  bool _loading = false;
  bool _obscurePassword = true;
  String? _error;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final email = _emailController.text.trim();
      final password = _passwordController.text;
      final session = _isRegister
          ? await widget.api.register(email, password)
          : await widget.api.login(email, password);
      if (!mounted) return;
      widget.onAuthenticated(session);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _isRegister ? 'Create your account' : 'Welcome back';
    return Scaffold(
      appBar: AppBar(
        title: const Text('GPS Fleet'),
        actions: [
          IconButton(
            tooltip: 'Configure server address',
            onPressed: () async {
              await configureApiServer(context, widget.api);
            },
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card(
                elevation: 0,
                color: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const CircleAvatar(
                          radius: 30,
                          backgroundColor: Color(0xFFE5F1F5),
                          child: Icon(
                            Icons.location_searching,
                            color: Color(0xFF176B87),
                            size: 30,
                          ),
                        ),
                        const SizedBox(height: 18),
                        const Text(
                          'GPS Fleet',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 27,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF13243A),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 16,
                            color: Color(0xFF64748B),
                          ),
                        ),
                        const SizedBox(height: 26),
                        TextFormField(
                          key: const ValueKey('auth-email'),
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          autocorrect: false,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(
                            labelText: 'Email address',
                            prefixIcon: Icon(Icons.email_outlined),
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) {
                            final email = value?.trim() ?? '';
                            if (!email.contains('@') || !email.contains('.')) {
                              return 'Enter a valid email address';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 14),
                        TextFormField(
                          key: const ValueKey('auth-password'),
                          controller: _passwordController,
                          obscureText: _obscurePassword,
                          textInputAction: TextInputAction.done,
                          onFieldSubmitted: (_) => _submit(),
                          decoration: InputDecoration(
                            labelText: 'Password',
                            prefixIcon: const Icon(Icons.lock_outline),
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              onPressed: () => setState(
                                () => _obscurePassword = !_obscurePassword,
                              ),
                              icon: Icon(
                                _obscurePassword
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                            ),
                          ),
                          validator: (value) {
                            final password = value ?? '';
                            if (password.isEmpty) return 'Enter your password';
                            if (_isRegister && password.length < 12) {
                              return 'Use at least 12 characters';
                            }
                            return null;
                          },
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 14),
                          Text(
                            _error!,
                            key: const ValueKey('auth-error'),
                            style: const TextStyle(color: Color(0xFFB42318)),
                          ),
                        ],
                        const SizedBox(height: 20),
                        FilledButton(
                          key: const ValueKey('auth-submit'),
                          onPressed: _loading ? null : _submit,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            child: _loading
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Text(_isRegister ? 'Create account' : 'Sign in'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: _loading
                              ? null
                              : () => setState(() {
                                    _isRegister = !_isRegister;
                                    _error = null;
                                  }),
                          child: Text(
                            _isRegister
                                ? 'Already have an account? Sign in'
                                : 'New to GPS Fleet? Create an account',
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Your account is protected by the GPS Service API. '
                          'A network connection to your configured server is required.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            color: Color(0xFF64748B),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class FleetHome extends StatefulWidget {
  const FleetHome({
    super.key,
    required this.api,
    required this.email,
    required this.onLogout,
  });

  final FleetApi api;
  final String email;
  final VoidCallback onLogout;

  @override
  State<FleetHome> createState() => _FleetHomeState();
}

class _FleetHomeState extends State<FleetHome> {
  int _tab = 0;
  bool _loadingDevices = false;
  bool _loadingMap = false;
  String? _selectedDeviceId;
  String? _loadError;
  List<FleetDevice> _devices = [];
  List<FleetPosition> _positions = [];
  List<FleetLocation> _history = [];
  List<FleetCommand> _commands = [];
  Timer? _mapTimer;
  Timer? _commandTimer;
  DateTime? _lastMapRefresh;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_refreshAll()));
    _mapTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(_refreshMap(silent: true)),
    );
    _commandTimer = Timer.periodic(
      const Duration(seconds: 12),
      (_) {
        if (_tab == 3 && _selectedDeviceId != null) {
          unawaited(_refreshCommands(silent: true));
        }
      },
    );
  }

  @override
  void dispose() {
    _mapTimer?.cancel();
    _commandTimer?.cancel();
    super.dispose();
  }

  Future<void> _refreshAll() async {
    await Future.wait([_refreshDevices(), _refreshMap(silent: true)]);
    if (_selectedDeviceId != null) {
      await _refreshTabData();
    }
  }

  Future<void> _refreshDevices() async {
    if (mounted) setState(() => _loadingDevices = true);
    try {
      final devices = await widget.api.getDevices();
      if (!mounted) return;
      setState(() {
        _devices = devices;
        if (_selectedDeviceId == null ||
            !devices.any((item) => item.id == _selectedDeviceId)) {
          _selectedDeviceId = devices.isEmpty ? null : devices.first.id;
        }
      });
    } catch (error) {
      if (mounted) setState(() => _loadError = error.toString());
    } finally {
      if (mounted) setState(() => _loadingDevices = false);
    }
  }

  Future<void> _refreshMap({bool silent = false}) async {
    if (_loadingMap) return;
    if (mounted) setState(() => _loadingMap = true);
    try {
      final positions = await widget.api.getMapLocations();
      if (!mounted) return;
      setState(() {
        _positions = positions;
        _lastMapRefresh = DateTime.now();
        if (!silent) _loadError = null;
      });
    } catch (error) {
      if (mounted && !silent) setState(() => _loadError = error.toString());
    } finally {
      if (mounted) setState(() => _loadingMap = false);
    }
  }

  Future<void> _refreshHistory() async {
    final id = _selectedDeviceId;
    if (id == null) {
      if (mounted) setState(() => _history = []);
      return;
    }
    try {
      final rows = await widget.api.getHistory(id);
      if (mounted && id == _selectedDeviceId) {
        setState(() => _history = rows);
      }
    } catch (error) {
      if (mounted) setState(() => _loadError = error.toString());
    }
  }

  Future<void> _refreshCommands({bool silent = false}) async {
    final id = _selectedDeviceId;
    if (id == null) {
      if (mounted) setState(() => _commands = []);
      return;
    }
    try {
      final rows = await widget.api.getCommands(id);
      if (mounted && id == _selectedDeviceId) {
        setState(() {
          _commands = rows;
          if (!silent) _loadError = null;
        });
      }
    } catch (error) {
      if (mounted && !silent) setState(() => _loadError = error.toString());
    }
  }

  Future<void> _refreshTabData() async {
    if (_tab == 2) await _refreshHistory();
    if (_tab == 3) await _refreshCommands();
  }

  Future<void> _selectDevice(String? id) async {
    setState(() {
      _selectedDeviceId = id;
      _history = [];
      _commands = [];
    });
    await _refreshTabData();
  }

  Future<void> _onDeviceCreated(FleetDeviceCreated created) async {
    await _refreshDevices();
    await _refreshMap(silent: true);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Tracker registered'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(created.name + ' was added to your fleet.'),
            const SizedBox(height: 12),
            const Text(
              'Copy this device token now. The server only displays it once.',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            SelectableText(
              created.deviceToken,
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              unawaited(Clipboard.setData(ClipboardData(text: created.deviceToken)));
              Navigator.pop(dialogContext);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Device token copied')),
              );
            },
            child: const Text('Copy token'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  String get _lastMapRefreshLabel {
    final value = _lastMapRefresh;
    if (value == null) return 'Not synced yet';
    final local = value.toLocal();
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    final second = local.second.toString().padLeft(2, '0');
    return 'Updated ' + hour + ':' + minute + ':' + second;
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      FleetMapPage(
        positions: _positions,
        loading: _loadingMap,
        lastUpdated: _lastMapRefreshLabel,
        onRefresh: () => _refreshMap(),
        onSelectDevice: (id) {
          setState(() => _tab = 2);
          unawaited(_selectDevice(id));
        },
      ),
      DevicesPage(
        devices: _devices,
        selectedDeviceId: _selectedDeviceId,
        loading: _loadingDevices,
        onRefresh: _refreshDevices,
        onSelectDevice: (id) => unawaited(_selectDevice(id)),
        onDeviceCreated: (created) => unawaited(_onDeviceCreated(created)),
        api: widget.api,
      ),
      HistoryPage(
        key: ValueKey('history-' + (_selectedDeviceId ?? 'none')),
        devices: _devices,
        selectedDeviceId: _selectedDeviceId,
        rows: _history,
        onSelectDevice: _selectDevice,
        onRefresh: _refreshHistory,
      ),
      CommandsPage(
        key: ValueKey('commands-' + (_selectedDeviceId ?? 'none')),
        api: widget.api,
        devices: _devices,
        selectedDeviceId: _selectedDeviceId,
        rows: _commands,
        onSelectDevice: _selectDevice,
        onRefresh: () => _refreshCommands(),
        onCreated: () => _refreshCommands(),
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'GPS Fleet',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            tooltip: 'Configure server address',
            onPressed: () async {
              final changed = await configureApiServer(context, widget.api);
              if (changed && mounted) widget.onLogout();
            },
            icon: const Icon(Icons.settings_outlined),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Center(
              child: Text(
                widget.email,
                style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Sign out',
            onPressed: widget.onLogout,
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loadError != null)
            Material(
              color: const Color(0xFFFFE8E5),
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.error_outline, color: Color(0xFFB42318)),
                title: Text(
                  _loadError!,
                  style: const TextStyle(color: Color(0xFF912018), fontSize: 12),
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => _loadError = null),
                ),
              ),
            ),
          Expanded(child: IndexedStack(index: _tab, children: pages)),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (index) {
          setState(() => _tab = index);
          if (index == 2) _refreshHistory();
          if (index == 3) _refreshCommands();
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.map_outlined),
            selectedIcon: Icon(Icons.map),
            label: 'Live map',
          ),
          NavigationDestination(
            icon: Icon(Icons.devices_other_outlined),
            selectedIcon: Icon(Icons.devices),
            label: 'Devices',
          ),
          NavigationDestination(
            icon: Icon(Icons.timeline_outlined),
            selectedIcon: Icon(Icons.timeline),
            label: 'History',
          ),
          NavigationDestination(
            icon: Icon(Icons.tune_outlined),
            selectedIcon: Icon(Icons.tune),
            label: 'Commands',
          ),
        ],
      ),
    );
  }
}

class FleetMapPage extends StatefulWidget {
  const FleetMapPage({
    super.key,
    required this.positions,
    required this.loading,
    required this.lastUpdated,
    required this.onRefresh,
    required this.onSelectDevice,
  });

  final List<FleetPosition> positions;
  final bool loading;
  final String lastUpdated;
  final Future<void> Function() onRefresh;
  final ValueChanged<String> onSelectDevice;

  @override
  State<FleetMapPage> createState() => _FleetMapPageState();
}

class _FleetMapPageState extends State<FleetMapPage> {
  final MapController _mapController = MapController();
  bool _hasCenteredOnTracker = false;

  @override
  void didUpdateWidget(covariant FleetMapPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.positions.isEmpty &&
        widget.positions.isNotEmpty &&
        !_hasCenteredOnTracker) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _mapController.move(
          LatLng(widget.positions.first.latitude, widget.positions.first.longitude),
          13,
        );
        _hasCenteredOnTracker = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final center = widget.positions.isEmpty
        ? const LatLng(20.5937, 78.9629)
        : LatLng(
            widget.positions.first.latitude,
            widget.positions.first.longitude,
          );

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Fleet locations',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
              ),
            ),
            Text(
              widget.lastUpdated,
              style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
            ),
            IconButton(
              tooltip: 'Refresh map',
              onPressed: widget.loading ? null : widget.onRefresh,
              icon: widget.loading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: SizedBox(
            height: 370,
            child: FlutterMap(
              mapController: _mapController,
              options: MapOptions(initialCenter: center, initialZoom: 5),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.gpsservice.gps_tracker_app',
                ),
                MarkerLayer(
                  markers: widget.positions
                      .map(
                        (position) => Marker(
                          point: LatLng(position.latitude, position.longitude),
                          width: 130,
                          height: 58,
                          child: GestureDetector(
                            onTap: () => widget.onSelectDevice(position.deviceId),
                            child: Column(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(8),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Color(0x22000000),
                                        blurRadius: 5,
                                      ),
                                    ],
                                  ),
                                  child: Text(
                                    position.name,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                const Icon(
                                  Icons.location_on,
                                  color: Color(0xFF176B87),
                                  size: 30,
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
                const RichAttributionWidget(
                  attributions: [
                    TextSourceAttribution('© OpenStreetMap contributors'),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        if (widget.positions.isEmpty)
          const _EmptyState(
            icon: Icons.location_searching,
            title: 'No GPS positions received',
            message:
                'Provision a tracker and connect its device integration agent. The map will show its latest reported location here.',
          )
        else ...[
          Text(
            widget.positions.length.toString() + ' device locations',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          ...widget.positions.map(
            (position) => Card(
              elevation: 0,
              color: Colors.white,
              child: ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFE5F1F5),
                  child: Icon(Icons.directions_car, color: Color(0xFF176B87)),
                ),
                title: Text(position.name),
                subtitle: Text(
                  position.latitude.toStringAsFixed(5) +
                      ', ' +
                      position.longitude.toStringAsFixed(5) +
                      '  •  ' +
                      _formatDate(position.recordedAt),
                ),
                trailing: Text(
                  position.speedKph == null
                      ? '—'
                      : position.speedKph!.toStringAsFixed(0) + ' km/h',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                onTap: () => widget.onSelectDevice(position.deviceId),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class DevicesPage extends StatelessWidget {
  const DevicesPage({
    super.key,
    required this.devices,
    required this.selectedDeviceId,
    required this.loading,
    required this.onRefresh,
    required this.onSelectDevice,
    required this.onDeviceCreated,
    required this.api,
  });

  final List<FleetDevice> devices;
  final String? selectedDeviceId;
  final bool loading;
  final Future<void> Function() onRefresh;
  final ValueChanged<String> onSelectDevice;
  final ValueChanged<FleetDeviceCreated> onDeviceCreated;
  final FleetApi api;

  Future<void> _addDevice(BuildContext context) async {
    final created = await showDialog<FleetDeviceCreated>(
      context: context,
      builder: (_) => AddDeviceDialog(api: api),
    );
    if (created != null) onDeviceCreated(created);
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Your devices',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
                ),
              ),
              IconButton(
                onPressed: loading ? null : onRefresh,
                icon: const Icon(Icons.refresh),
              ),
              FilledButton.icon(
                onPressed: () => _addDevice(context),
                icon: const Icon(Icons.add),
                label: const Text('Add tracker'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (loading && devices.isEmpty)
            const Center(child: CircularProgressIndicator())
          else if (devices.isEmpty)
            const _EmptyState(
              icon: Icons.devices_other,
              title: 'No trackers registered',
              message:
                  'Add a tracker using its name, IMEI and supported protocol. The device token is shown only once.',
            )
          else
            ...devices.map(
              (device) => Card(
                elevation: 0,
                color: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: selectedDeviceId == device.id
                        ? const Color(0xFF176B87)
                        : Colors.transparent,
                  ),
                ),
                child: ListTile(
                  onTap: () => onSelectDevice(device.id),
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFE5F1F5),
                    child: Icon(Icons.gps_fixed, color: Color(0xFF176B87)),
                  ),
                  title: Text(
                    device.name,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    'IMEI: ' +
                        device.imei +
                        '\nProtocol: ' +
                        device.protocol.toUpperCase() +
                        ' • Status: ' +
                        device.status,
                  ),
                  isThreeLine: true,
                  trailing: selectedDeviceId == device.id
                      ? const Icon(Icons.check_circle, color: Color(0xFF16845B))
                      : const Icon(Icons.chevron_right),
                ),
              ),
            ),
          const SizedBox(height: 12),
          const _InfoNote(
            text:
                'Registering a tracker provisions its identity on the server. It does not configure the physical tracker or prove that its firmware is compatible.',
          ),
        ],
      ),
    );
  }
}

class AddDeviceDialog extends StatefulWidget {
  const AddDeviceDialog({super.key, required this.api});

  final FleetApi api;

  @override
  State<AddDeviceDialog> createState() => _AddDeviceDialogState();
}

class _AddDeviceDialogState extends State<AddDeviceDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _imei = TextEditingController();
  String _protocol = 'gt06';
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _imei.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await widget.api.createDevice(
        name: _name.text.trim(),
        imei: _imei.text.trim(),
        protocol: _protocol,
      );
      if (mounted) Navigator.pop(context, result);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add GPS tracker'),
      content: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Device name'),
                validator: (value) =>
                    (value?.trim().isEmpty ?? true) ? 'Enter a device name' : null,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _imei,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(labelText: 'Tracker IMEI'),
                validator: (value) {
                  final imei = value?.trim() ?? '';
                  if (imei.length < 8 || imei.length > 20) {
                    return 'IMEI must contain 8 to 20 digits';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _protocol,
                decoration: const InputDecoration(labelText: 'Protocol'),
                items: const [
                  DropdownMenuItem(value: 'gt06', child: Text('GT06')),
                  DropdownMenuItem(value: 'generic', child: Text('Generic / API agent')),
                ],
                onChanged: _saving
                    ? null
                    : (value) {
                        if (value != null) setState(() => _protocol = value);
                      },
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(color: Color(0xFFB42318))),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Register'),
        ),
      ],
    );
  }
}

class HistoryPage extends StatelessWidget {
  const HistoryPage({
    super.key,
    required this.devices,
    required this.selectedDeviceId,
    required this.rows,
    required this.onSelectDevice,
    required this.onRefresh,
  });

  final List<FleetDevice> devices;
  final String? selectedDeviceId;
  final List<FleetLocation> rows;
  final ValueChanged<String?> onSelectDevice;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final validSelection = devices.any((device) => device.id == selectedDeviceId)
        ? selectedDeviceId
        : null;
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Location history',
            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 12),
          _DevicePicker(
            devices: devices,
            selectedDeviceId: validSelection,
            onChanged: onSelectDevice,
          ),
          const SizedBox(height: 12),
          if (validSelection == null)
            const _EmptyState(
              icon: Icons.history,
              title: 'Select a tracker',
              message: 'Register or select a device to view its location history.',
            )
          else if (rows.isEmpty)
            const _EmptyState(
              icon: Icons.route,
              title: 'No history available',
              message:
                  'Location records will appear here after the tracker or its integration agent sends telemetry.',
            )
          else ...[
            Text(
              rows.length.toString() + ' recent location records',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: Color(0xFF64748B),
              ),
            ),
            const SizedBox(height: 8),
            ...rows.map(
              (location) => Card(
                elevation: 0,
                color: Colors.white,
                child: ListTile(
                  leading: const Icon(Icons.place, color: Color(0xFF176B87)),
                  title: Text(
                    location.latitude.toStringAsFixed(6) +
                        ', ' +
                        location.longitude.toStringAsFixed(6),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    _formatDate(location.recordedAt) +
                        (location.accuracyM == null
                            ? ''
                            : '\nAccuracy: ' +
                                location.accuracyM!.toStringAsFixed(1) +
                                ' m'),
                  ),
                  trailing: Text(
                    location.speedKph == null
                        ? '—'
                        : location.speedKph!.toStringAsFixed(0) + ' km/h',
                  ),
                  isThreeLine: location.accuracyM != null,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class CommandsPage extends StatefulWidget {
  const CommandsPage({
    super.key,
    required this.api,
    required this.devices,
    required this.selectedDeviceId,
    required this.rows,
    required this.onSelectDevice,
    required this.onRefresh,
    required this.onCreated,
  });

  final FleetApi api;
  final List<FleetDevice> devices;
  final String? selectedDeviceId;
  final List<FleetCommand> rows;
  final ValueChanged<String?> onSelectDevice;
  final Future<void> Function() onRefresh;
  final Future<void> Function() onCreated;

  @override
  State<CommandsPage> createState() => _CommandsPageState();
}

class _CommandsPageState extends State<CommandsPage> {
  int _reportingInterval = 60;
  bool _sending = false;
  String? _error;

  Future<void> _sendCommand(String type) async {
    final deviceId = widget.selectedDeviceId;
    if (deviceId == null) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.api.createCommand(
        deviceId: deviceId,
        commandType: type,
        reportingIntervalSeconds:
            type == 'set_reporting_interval' ? _reportingInterval : null,
      );
      await widget.onCreated();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Command added to the device queue')),
        );
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasDevice = widget.devices.any(
      (device) => device.id == widget.selectedDeviceId,
    );
    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Device commands',
            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 12),
          _DevicePicker(
            devices: widget.devices,
            selectedDeviceId: hasDevice ? widget.selectedDeviceId : null,
            onChanged: widget.onSelectDevice,
          ),
          const SizedBox(height: 14),
          if (!hasDevice)
            const _EmptyState(
              icon: Icons.tune,
              title: 'Select a tracker',
              message: 'Choose a registered tracker before sending a command.',
            )
          else ...[
            Card(
              elevation: 0,
              color: Colors.white,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Request an immediate location',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _sending
                          ? null
                          : () => _sendCommand('request_location'),
                      icon: const Icon(Icons.my_location),
                      label: const Text('Request location'),
                    ),
                    const Divider(height: 28),
                    const Text(
                      'Set reporting interval',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<int>(
                      value: _reportingInterval,
                      decoration: const InputDecoration(
                        labelText: 'Interval',
                        border: OutlineInputBorder(),
                      ),
                      items: const [30, 60, 300, 600, 1800]
                          .map(
                            (value) => DropdownMenuItem(
                              value: value,
                              child: Text(value.toString() + ' seconds'),
                            ),
                          )
                          .toList(),
                      onChanged: _sending
                          ? null
                          : (value) {
                              if (value != null) {
                                setState(() => _reportingInterval = value);
                              }
                            },
                    ),
                    const SizedBox(height: 10),
                    FilledButton(
                      onPressed: _sending
                          ? null
                          : () => _sendCommand('set_reporting_interval'),
                      child: _sending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Queue interval command'),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _error!,
                        style: const TextStyle(color: Color(0xFFB42318)),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Command history',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                IconButton(
                  onPressed: () => widget.onRefresh(),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            if (widget.rows.isEmpty)
              const _EmptyState(
                icon: Icons.outbox_outlined,
                title: 'No commands yet',
                message: 'Commands you queue for this tracker will appear here.',
              )
            else
              ...widget.rows.map(
                (command) => Card(
                  elevation: 0,
                  color: Colors.white,
                  child: ListTile(
                    leading: const Icon(Icons.send_outlined),
                    title: Text(_commandLabel(command)),
                    subtitle: Text(
                      _formatDate(command.createdAt) +
                          (command.resultMessage == null
                              ? ''
                              : '\n' + command.resultMessage!),
                    ),
                    trailing: _StatusPill(status: command.status),
                    isThreeLine: command.resultMessage != null,
                  ),
                ),
              ),
            const SizedBox(height: 8),
            const _InfoNote(
              text:
                  'Queued does not mean executed. A device integration agent must poll the queue, translate the command into the tracker protocol and report its result. The current GT06 listener does not yet transmit these commands to physical trackers.',
            ),
          ],
        ],
      ),
    );
  }
}

class _DevicePicker extends StatelessWidget {
  const _DevicePicker({
    required this.devices,
    required this.selectedDeviceId,
    required this.onChanged,
  });

  final List<FleetDevice> devices;
  final String? selectedDeviceId;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    if (devices.isEmpty) {
      return const InputDecorator(
        decoration: InputDecoration(
          labelText: 'Tracker',
          border: OutlineInputBorder(),
        ),
        child: Text('No registered devices'),
      );
    }
    return DropdownButtonFormField<String>(
      value: selectedDeviceId,
      decoration: const InputDecoration(
        labelText: 'Tracker',
        border: OutlineInputBorder(),
      ),
      items: devices
          .map(
            (device) => DropdownMenuItem(
              value: device.id,
              child: Text(device.name, overflow: TextOverflow.ellipsis),
            ),
          )
          .toList(),
      onChanged: onChanged,
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final isGood = status == 'acknowledged';
    final isFailed = status == 'failed' || status == 'expired';
    final color = isGood
        ? const Color(0xFF16845B)
        : isFailed
            ? const Color(0xFFB42318)
            : const Color(0xFF946200);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(30),
      ),
      child: Text(
        status,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          children: [
            Icon(icon, size: 38, color: const Color(0xFF7890A8)),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                height: 1.4,
                color: Color(0xFF64748B),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoNote extends StatelessWidget {
  const _InfoNote({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFEAF2F7),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline, color: Color(0xFF176B87), size: 20),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 12,
                height: 1.4,
                color: Color(0xFF29465D),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _formatDate(DateTime value) {
  final local = value.toLocal();
  final day = local.day.toString().padLeft(2, '0');
  final month = local.month.toString().padLeft(2, '0');
  final year = local.year.toString();
  final hour = local.hour.toString().padLeft(2, '0');
  final minute = local.minute.toString().padLeft(2, '0');
  final second = local.second.toString().padLeft(2, '0');
  return day + '/' + month + '/' + year + ' ' + hour + ':' + minute + ':' + second;
}

String _commandLabel(FleetCommand command) {
  if (command.commandType == 'request_location') {
    return 'Request location';
  }
  if (command.commandType == 'set_reporting_interval') {
    final interval = command.payload['reporting_interval_seconds'];
    return 'Set reporting interval: ' + interval.toString() + ' sec';
  }
  return command.commandType;
}
), '');
  final changed = normalized != api.baseUrl;
  api.baseUrl = normalized;
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          changed
              ? 'Server address saved. Sign in again to use this server.'
              : 'Server address unchanged.',
        ),
      ),
    );
  }
  return changed;
}

class TokenSession {
  const TokenSession({
    required this.accessToken,
    required this.email,
    required this.userId,
    required this.expiresIn,
  });

  final String accessToken;
  final String email;
  final String userId;
  final int expiresIn;

  factory TokenSession.fromJson(Map<String, dynamic> json) {
    final user = json['user'] as Map<String, dynamic>;
    return TokenSession(
      accessToken: json['access_token'] as String,
      email: user['email'] as String,
      userId: user['id'] as String,
      expiresIn: json['expires_in'] as int,
    );
  }
}

class FleetDevice {
  const FleetDevice({
    required this.id,
    required this.name,
    required this.imei,
    required this.protocol,
    required this.status,
    required this.createdAt,
    this.lastSeen,
  });

  final String id;
  final String name;
  final String imei;
  final String protocol;
  final String status;
  final DateTime createdAt;
  final DateTime? lastSeen;

  factory FleetDevice.fromJson(Map<String, dynamic> json) {
    return FleetDevice(
      id: json['id'] as String,
      name: json['name'] as String,
      imei: json['imei'] as String,
      protocol: json['protocol'] as String,
      status: json['status'] as String,
      createdAt: DateTime.parse(json['created_at'] as String),
      lastSeen: json['last_seen'] == null
          ? null
          : DateTime.parse(json['last_seen'] as String),
    );
  }
}

class FleetDeviceCreated extends FleetDevice {
  const FleetDeviceCreated({
    required super.id,
    required super.name,
    required super.imei,
    required super.protocol,
    required super.status,
    required super.createdAt,
    super.lastSeen,
    required this.deviceToken,
  });

  final String deviceToken;

  factory FleetDeviceCreated.fromJson(Map<String, dynamic> json) {
    final device = FleetDevice.fromJson(json);
    return FleetDeviceCreated(
      id: device.id,
      name: device.name,
      imei: device.imei,
      protocol: device.protocol,
      status: device.status,
      createdAt: device.createdAt,
      lastSeen: device.lastSeen,
      deviceToken: json['device_token'] as String,
    );
  }
}

class FleetLocation {
  const FleetLocation({
    required this.deviceId,
    required this.latitude,
    required this.longitude,
    required this.recordedAt,
    this.speedKph,
    this.headingDegrees,
    this.accuracyM,
  });

  final String deviceId;
  final double latitude;
  final double longitude;
  final DateTime recordedAt;
  final double? speedKph;
  final double? headingDegrees;
  final double? accuracyM;

  factory FleetLocation.fromJson(Map<String, dynamic> json) {
    return FleetLocation(
      deviceId: json['device_id'] as String,
      latitude: (json['latitude'] as num).toDouble(),
      longitude: (json['longitude'] as num).toDouble(),
      recordedAt: DateTime.parse(json['recorded_at'] as String),
      speedKph: (json['speed_kph'] as num?)?.toDouble(),
      headingDegrees: (json['heading_degrees'] as num?)?.toDouble(),
      accuracyM: (json['accuracy_m'] as num?)?.toDouble(),
    );
  }
}

class FleetPosition extends FleetLocation {
  const FleetPosition({
    required super.deviceId,
    required super.latitude,
    required super.longitude,
    required super.recordedAt,
    required this.name,
    super.speedKph,
    super.headingDegrees,
  });

  final String name;

  factory FleetPosition.fromGeoJson(Map<String, dynamic> feature) {
    final geometry = feature['geometry'] as Map<String, dynamic>;
    final coordinates = geometry['coordinates'] as List<dynamic>;
    final properties = feature['properties'] as Map<String, dynamic>;
    if (coordinates.length < 2) {
      throw const FormatException('GeoJSON Point must contain longitude and latitude');
    }
    return FleetPosition(
      deviceId: properties['device_id'] as String,
      name: properties['name'] as String? ?? 'GPS device',
      longitude: (coordinates[0] as num).toDouble(),
      latitude: (coordinates[1] as num).toDouble(),
      recordedAt: DateTime.parse(properties['recorded_at'] as String),
      speedKph: (properties['speed_kph'] as num?)?.toDouble(),
      headingDegrees: (properties['heading_degrees'] as num?)?.toDouble(),
    );
  }
}

class FleetCommand {
  const FleetCommand({
    required this.id,
    required this.deviceId,
    required this.commandType,
    required this.payload,
    required this.status,
    required this.createdAt,
    this.deliveredAt,
    this.completedAt,
    this.resultMessage,
  });

  final String id;
  final String deviceId;
  final String commandType;
  final Map<String, dynamic> payload;
  final String status;
  final DateTime createdAt;
  final DateTime? deliveredAt;
  final DateTime? completedAt;
  final String? resultMessage;

  factory FleetCommand.fromJson(Map<String, dynamic> json) {
    return FleetCommand(
      id: json['id'] as String,
      deviceId: json['device_id'] as String,
      commandType: json['command_type'] as String,
      payload: (json['payload'] as Map?)?.cast<String, dynamic>() ?? const {},
      status: json['status'] as String,
      createdAt: DateTime.parse(json['created_at'] as String),
      deliveredAt: json['delivered_at'] == null
          ? null
          : DateTime.parse(json['delivered_at'] as String),
      completedAt: json['completed_at'] == null
          ? null
          : DateTime.parse(json['completed_at'] as String),
      resultMessage: json['result_message'] as String?,
    );
  }
}

class GpsFleetApp extends StatefulWidget {
  const GpsFleetApp({
    super.key,
    this.client,
    this.apiBaseUrl,
  });

  final http.Client? client;
  final String? apiBaseUrl;

  @override
  State<GpsFleetApp> createState() => _GpsFleetAppState();
}

class _GpsFleetAppState extends State<GpsFleetApp> {
  late final FleetApi _api;
  TokenSession? _session;

  @override
  void initState() {
    super.initState();
    _api = FleetApi(
      baseUrl: widget.apiBaseUrl ?? defaultApiBaseUrl,
      client: widget.client,
    );
  }

  @override
  void dispose() {
    _api.close();
    super.dispose();
  }

  void _onAuthenticated(TokenSession session) {
    _api.setAccessToken(session.accessToken);
    setState(() => _session = session);
  }

  void _logout() {
    _api.setAccessToken(null);
    setState(() => _session = null);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'GPS Fleet',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF176B87)),
        scaffoldBackgroundColor: const Color(0xFFF3F6FA),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFFF3F6FA),
          foregroundColor: Color(0xFF13243A),
        ),
      ),
      home: _session == null
          ? AuthPage(api: _api, onAuthenticated: _onAuthenticated)
          : FleetHome(
              key: ValueKey(_session!.userId),
              api: _api,
              email: _session!.email,
              onLogout: _logout,
            ),
    );
  }
}

class AuthPage extends StatefulWidget {
  const AuthPage({
    super.key,
    required this.api,
    required this.onAuthenticated,
  });

  final FleetApi api;
  final ValueChanged<TokenSession> onAuthenticated;

  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isRegister = false;
  bool _loading = false;
  bool _obscurePassword = true;
  String? _error;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final email = _emailController.text.trim();
      final password = _passwordController.text;
      final session = _isRegister
          ? await widget.api.register(email, password)
          : await widget.api.login(email, password);
      if (!mounted) return;
      widget.onAuthenticated(session);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _isRegister ? 'Create your account' : 'Welcome back';
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card(
                elevation: 0,
                color: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const CircleAvatar(
                          radius: 30,
                          backgroundColor: Color(0xFFE5F1F5),
                          child: Icon(
                            Icons.location_searching,
                            color: Color(0xFF176B87),
                            size: 30,
                          ),
                        ),
                        const SizedBox(height: 18),
                        const Text(
                          'GPS Fleet',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 27,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF13243A),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 16,
                            color: Color(0xFF64748B),
                          ),
                        ),
                        const SizedBox(height: 26),
                        TextFormField(
                          key: const ValueKey('auth-email'),
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          autocorrect: false,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(
                            labelText: 'Email address',
                            prefixIcon: Icon(Icons.email_outlined),
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) {
                            final email = value?.trim() ?? '';
                            if (!email.contains('@') || !email.contains('.')) {
                              return 'Enter a valid email address';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 14),
                        TextFormField(
                          key: const ValueKey('auth-password'),
                          controller: _passwordController,
                          obscureText: _obscurePassword,
                          textInputAction: TextInputAction.done,
                          onFieldSubmitted: (_) => _submit(),
                          decoration: InputDecoration(
                            labelText: 'Password',
                            prefixIcon: const Icon(Icons.lock_outline),
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              onPressed: () => setState(
                                () => _obscurePassword = !_obscurePassword,
                              ),
                              icon: Icon(
                                _obscurePassword
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                            ),
                          ),
                          validator: (value) {
                            final password = value ?? '';
                            if (password.isEmpty) return 'Enter your password';
                            if (_isRegister && password.length < 12) {
                              return 'Use at least 12 characters';
                            }
                            return null;
                          },
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 14),
                          Text(
                            _error!,
                            key: const ValueKey('auth-error'),
                            style: const TextStyle(color: Color(0xFFB42318)),
                          ),
                        ],
                        const SizedBox(height: 20),
                        FilledButton(
                          key: const ValueKey('auth-submit'),
                          onPressed: _loading ? null : _submit,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            child: _loading
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Text(_isRegister ? 'Create account' : 'Sign in'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: _loading
                              ? null
                              : () => setState(() {
                                    _isRegister = !_isRegister;
                                    _error = null;
                                  }),
                          child: Text(
                            _isRegister
                                ? 'Already have an account? Sign in'
                                : 'New to GPS Fleet? Create an account',
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Your account is protected by the GPS Service API. '
                          'A network connection to your configured server is required.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            color: Color(0xFF64748B),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class FleetHome extends StatefulWidget {
  const FleetHome({
    super.key,
    required this.api,
    required this.email,
    required this.onLogout,
  });

  final FleetApi api;
  final String email;
  final VoidCallback onLogout;

  @override
  State<FleetHome> createState() => _FleetHomeState();
}

class _FleetHomeState extends State<FleetHome> {
  int _tab = 0;
  bool _loadingDevices = false;
  bool _loadingMap = false;
  String? _selectedDeviceId;
  String? _loadError;
  List<FleetDevice> _devices = [];
  List<FleetPosition> _positions = [];
  List<FleetLocation> _history = [];
  List<FleetCommand> _commands = [];
  Timer? _mapTimer;
  Timer? _commandTimer;
  DateTime? _lastMapRefresh;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshAll());
    _mapTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _refreshMap(silent: true),
    );
    _commandTimer = Timer.periodic(
      const Duration(seconds: 12),
      (_) {
        if (_tab == 3 && _selectedDeviceId != null) {
          _refreshCommands(silent: true);
        }
      },
    );
  }

  @override
  void dispose() {
    _mapTimer?.cancel();
    _commandTimer?.cancel();
    super.dispose();
  }

  Future<void> _refreshAll() async {
    await Future.wait([_refreshDevices(), _refreshMap(silent: true)]);
    if (_selectedDeviceId != null) {
      await _refreshTabData();
    }
  }

  Future<void> _refreshDevices() async {
    if (mounted) setState(() => _loadingDevices = true);
    try {
      final devices = await widget.api.getDevices();
      if (!mounted) return;
      setState(() {
        _devices = devices;
        if (_selectedDeviceId == null ||
            !devices.any((item) => item.id == _selectedDeviceId)) {
          _selectedDeviceId = devices.isEmpty ? null : devices.first.id;
        }
      });
    } catch (error) {
      if (mounted) setState(() => _loadError = error.toString());
    } finally {
      if (mounted) setState(() => _loadingDevices = false);
    }
  }

  Future<void> _refreshMap({bool silent = false}) async {
    if (_loadingMap) return;
    if (mounted) setState(() => _loadingMap = true);
    try {
      final positions = await widget.api.getMapLocations();
      if (!mounted) return;
      setState(() {
        _positions = positions;
        _lastMapRefresh = DateTime.now();
        if (!silent) _loadError = null;
      });
    } catch (error) {
      if (mounted && !silent) setState(() => _loadError = error.toString());
    } finally {
      if (mounted) setState(() => _loadingMap = false);
    }
  }

  Future<void> _refreshHistory() async {
    final id = _selectedDeviceId;
    if (id == null) {
      if (mounted) setState(() => _history = []);
      return;
    }
    try {
      final rows = await widget.api.getHistory(id);
      if (mounted && id == _selectedDeviceId) {
        setState(() => _history = rows);
      }
    } catch (error) {
      if (mounted) setState(() => _loadError = error.toString());
    }
  }

  Future<void> _refreshCommands({bool silent = false}) async {
    final id = _selectedDeviceId;
    if (id == null) {
      if (mounted) setState(() => _commands = []);
      return;
    }
    try {
      final rows = await widget.api.getCommands(id);
      if (mounted && id == _selectedDeviceId) {
        setState(() {
          _commands = rows;
          if (!silent) _loadError = null;
        });
      }
    } catch (error) {
      if (mounted && !silent) setState(() => _loadError = error.toString());
    }
  }

  Future<void> _refreshTabData() async {
    if (_tab == 2) await _refreshHistory();
    if (_tab == 3) await _refreshCommands();
  }

  Future<void> _selectDevice(String? id) async {
    setState(() {
      _selectedDeviceId = id;
      _history = [];
      _commands = [];
    });
    await _refreshTabData();
  }

  Future<void> _onDeviceCreated(FleetDeviceCreated created) async {
    await _refreshDevices();
    await _refreshMap(silent: true);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Tracker registered'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(created.name + ' was added to your fleet.'),
            const SizedBox(height: 12),
            const Text(
              'Copy this device token now. The server only displays it once.',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            SelectableText(
              created.deviceToken,
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: created.deviceToken));
              Navigator.pop(dialogContext);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Device token copied')),
              );
            },
            child: const Text('Copy token'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  String get _lastMapRefreshLabel {
    final value = _lastMapRefresh;
    if (value == null) return 'Not synced yet';
    final local = value.toLocal();
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    final second = local.second.toString().padLeft(2, '0');
    return 'Updated ' + hour + ':' + minute + ':' + second;
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      FleetMapPage(
        positions: _positions,
        loading: _loadingMap,
        lastUpdated: _lastMapRefreshLabel,
        onRefresh: () => _refreshMap(),
        onSelectDevice: (id) {
          _selectDevice(id);
          setState(() => _tab = 2);
        },
      ),
      DevicesPage(
        devices: _devices,
        selectedDeviceId: _selectedDeviceId,
        loading: _loadingDevices,
        onRefresh: _refreshDevices,
        onSelectDevice: (id) => _selectDevice(id),
        onDeviceCreated: _onDeviceCreated,
        api: widget.api,
      ),
      HistoryPage(
        key: ValueKey('history-' + (_selectedDeviceId ?? 'none')),
        devices: _devices,
        selectedDeviceId: _selectedDeviceId,
        rows: _history,
        onSelectDevice: _selectDevice,
        onRefresh: _refreshHistory,
      ),
      CommandsPage(
        key: ValueKey('commands-' + (_selectedDeviceId ?? 'none')),
        api: widget.api,
        devices: _devices,
        selectedDeviceId: _selectedDeviceId,
        rows: _commands,
        onSelectDevice: _selectDevice,
        onRefresh: () => _refreshCommands(),
        onCreated: () => _refreshCommands(),
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'GPS Fleet',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Center(
              child: Text(
                widget.email,
                style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Sign out',
            onPressed: widget.onLogout,
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loadError != null)
            Material(
              color: const Color(0xFFFFE8E5),
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.error_outline, color: Color(0xFFB42318)),
                title: Text(
                  _loadError!,
                  style: const TextStyle(color: Color(0xFF912018), fontSize: 12),
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => _loadError = null),
                ),
              ),
            ),
          Expanded(child: IndexedStack(index: _tab, children: pages)),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (index) {
          setState(() => _tab = index);
          if (index == 2) _refreshHistory();
          if (index == 3) _refreshCommands();
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.map_outlined),
            selectedIcon: Icon(Icons.map),
            label: 'Live map',
          ),
          NavigationDestination(
            icon: Icon(Icons.devices_other_outlined),
            selectedIcon: Icon(Icons.devices),
            label: 'Devices',
          ),
          NavigationDestination(
            icon: Icon(Icons.timeline_outlined),
            selectedIcon: Icon(Icons.timeline),
            label: 'History',
          ),
          NavigationDestination(
            icon: Icon(Icons.tune_outlined),
            selectedIcon: Icon(Icons.tune),
            label: 'Commands',
          ),
        ],
      ),
    );
  }
}

class FleetMapPage extends StatefulWidget {
  const FleetMapPage({
    super.key,
    required this.positions,
    required this.loading,
    required this.lastUpdated,
    required this.onRefresh,
    required this.onSelectDevice,
  });

  final List<FleetPosition> positions;
  final bool loading;
  final String lastUpdated;
  final Future<void> Function() onRefresh;
  final ValueChanged<String> onSelectDevice;

  @override
  State<FleetMapPage> createState() => _FleetMapPageState();
}

class _FleetMapPageState extends State<FleetMapPage> {
  final MapController _mapController = MapController();
  bool _hasCenteredOnTracker = false;

  @override
  void didUpdateWidget(covariant FleetMapPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.positions.isEmpty &&
        widget.positions.isNotEmpty &&
        !_hasCenteredOnTracker) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _mapController.move(
          LatLng(widget.positions.first.latitude, widget.positions.first.longitude),
          13,
        );
        _hasCenteredOnTracker = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final center = widget.positions.isEmpty
        ? const LatLng(20.5937, 78.9629)
        : LatLng(
            widget.positions.first.latitude,
            widget.positions.first.longitude,
          );

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Fleet locations',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
              ),
            ),
            Text(
              widget.lastUpdated,
              style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
            ),
            IconButton(
              tooltip: 'Refresh map',
              onPressed: widget.loading ? null : widget.onRefresh,
              icon: widget.loading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: SizedBox(
            height: 370,
            child: FlutterMap(
              mapController: _mapController,
              options: MapOptions(initialCenter: center, initialZoom: 5),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.gpsservice.gps_tracker_app',
                ),
                MarkerLayer(
                  markers: widget.positions
                      .map(
                        (position) => Marker(
                          point: LatLng(position.latitude, position.longitude),
                          width: 130,
                          height: 58,
                          child: GestureDetector(
                            onTap: () => widget.onSelectDevice(position.deviceId),
                            child: Column(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(8),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Color(0x22000000),
                                        blurRadius: 5,
                                      ),
                                    ],
                                  ),
                                  child: Text(
                                    position.name,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                const Icon(
                                  Icons.location_on,
                                  color: Color(0xFF176B87),
                                  size: 30,
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
                const RichAttributionWidget(
                  attributions: [
                    TextSourceAttribution('© OpenStreetMap contributors'),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        if (widget.positions.isEmpty)
          const _EmptyState(
            icon: Icons.location_searching,
            title: 'No GPS positions received',
            message:
                'Provision a tracker and connect its device integration agent. The map will show its latest reported location here.',
          )
        else ...[
          Text(
            widget.positions.length.toString() + ' device locations',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          ...widget.positions.map(
            (position) => Card(
              elevation: 0,
              color: Colors.white,
              child: ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFE5F1F5),
                  child: Icon(Icons.directions_car, color: Color(0xFF176B87)),
                ),
                title: Text(position.name),
                subtitle: Text(
                  position.latitude.toStringAsFixed(5) +
                      ', ' +
                      position.longitude.toStringAsFixed(5) +
                      '  •  ' +
                      _formatDate(position.recordedAt),
                ),
                trailing: Text(
                  position.speedKph == null
                      ? '—'
                      : position.speedKph!.toStringAsFixed(0) + ' km/h',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                onTap: () => widget.onSelectDevice(position.deviceId),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class DevicesPage extends StatelessWidget {
  const DevicesPage({
    super.key,
    required this.devices,
    required this.selectedDeviceId,
    required this.loading,
    required this.onRefresh,
    required this.onSelectDevice,
    required this.onDeviceCreated,
    required this.api,
  });

  final List<FleetDevice> devices;
  final String? selectedDeviceId;
  final bool loading;
  final Future<void> Function() onRefresh;
  final ValueChanged<String> onSelectDevice;
  final ValueChanged<FleetDeviceCreated> onDeviceCreated;
  final FleetApi api;

  Future<void> _addDevice(BuildContext context) async {
    final created = await showDialog<FleetDeviceCreated>(
      context: context,
      builder: (_) => AddDeviceDialog(api: api),
    );
    if (created != null) onDeviceCreated(created);
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Your devices',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
                ),
              ),
              IconButton(
                onPressed: loading ? null : onRefresh,
                icon: const Icon(Icons.refresh),
              ),
              FilledButton.icon(
                onPressed: () => _addDevice(context),
                icon: const Icon(Icons.add),
                label: const Text('Add tracker'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (loading && devices.isEmpty)
            const Center(child: CircularProgressIndicator())
          else if (devices.isEmpty)
            const _EmptyState(
              icon: Icons.devices_other,
              title: 'No trackers registered',
              message:
                  'Add a tracker using its name, IMEI and supported protocol. The device token is shown only once.',
            )
          else
            ...devices.map(
              (device) => Card(
                elevation: 0,
                color: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: selectedDeviceId == device.id
                        ? const Color(0xFF176B87)
                        : Colors.transparent,
                  ),
                ),
                child: ListTile(
                  onTap: () => onSelectDevice(device.id),
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFE5F1F5),
                    child: Icon(Icons.gps_fixed, color: Color(0xFF176B87)),
                  ),
                  title: Text(
                    device.name,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    'IMEI: ' +
                        device.imei +
                        '\nProtocol: ' +
                        device.protocol.toUpperCase() +
                        ' • Status: ' +
                        device.status,
                  ),
                  isThreeLine: true,
                  trailing: selectedDeviceId == device.id
                      ? const Icon(Icons.check_circle, color: Color(0xFF16845B))
                      : const Icon(Icons.chevron_right),
                ),
              ),
            ),
          const SizedBox(height: 12),
          const _InfoNote(
            text:
                'Registering a tracker provisions its identity on the server. It does not configure the physical tracker or prove that its firmware is compatible.',
          ),
        ],
      ),
    );
  }
}

class AddDeviceDialog extends StatefulWidget {
  const AddDeviceDialog({super.key, required this.api});

  final FleetApi api;

  @override
  State<AddDeviceDialog> createState() => _AddDeviceDialogState();
}

class _AddDeviceDialogState extends State<AddDeviceDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _imei = TextEditingController();
  String _protocol = 'gt06';
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _imei.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await widget.api.createDevice(
        name: _name.text.trim(),
        imei: _imei.text.trim(),
        protocol: _protocol,
      );
      if (mounted) Navigator.pop(context, result);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add GPS tracker'),
      content: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Device name'),
                validator: (value) =>
                    (value?.trim().isEmpty ?? true) ? 'Enter a device name' : null,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _imei,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(labelText: 'Tracker IMEI'),
                validator: (value) {
                  final imei = value?.trim() ?? '';
                  if (imei.length < 8 || imei.length > 20) {
                    return 'IMEI must contain 8 to 20 digits';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _protocol,
                decoration: const InputDecoration(labelText: 'Protocol'),
                items: const [
                  DropdownMenuItem(value: 'gt06', child: Text('GT06')),
                  DropdownMenuItem(value: 'generic', child: Text('Generic / API agent')),
                ],
                onChanged: _saving
                    ? null
                    : (value) {
                        if (value != null) setState(() => _protocol = value);
                      },
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(color: Color(0xFFB42318))),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Register'),
        ),
      ],
    );
  }
}

class HistoryPage extends StatelessWidget {
  const HistoryPage({
    super.key,
    required this.devices,
    required this.selectedDeviceId,
    required this.rows,
    required this.onSelectDevice,
    required this.onRefresh,
  });

  final List<FleetDevice> devices;
  final String? selectedDeviceId;
  final List<FleetLocation> rows;
  final ValueChanged<String?> onSelectDevice;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final validSelection = devices.any((device) => device.id == selectedDeviceId)
        ? selectedDeviceId
        : null;
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Location history',
            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 12),
          _DevicePicker(
            devices: devices,
            selectedDeviceId: validSelection,
            onChanged: onSelectDevice,
          ),
          const SizedBox(height: 12),
          if (validSelection == null)
            const _EmptyState(
              icon: Icons.history,
              title: 'Select a tracker',
              message: 'Register or select a device to view its location history.',
            )
          else if (rows.isEmpty)
            const _EmptyState(
              icon: Icons.route,
              title: 'No history available',
              message:
                  'Location records will appear here after the tracker or its integration agent sends telemetry.',
            )
          else ...[
            Text(
              rows.length.toString() + ' recent location records',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: Color(0xFF64748B),
              ),
            ),
            const SizedBox(height: 8),
            ...rows.map(
              (location) => Card(
                elevation: 0,
                color: Colors.white,
                child: ListTile(
                  leading: const Icon(Icons.place, color: Color(0xFF176B87)),
                  title: Text(
                    location.latitude.toStringAsFixed(6) +
                        ', ' +
                        location.longitude.toStringAsFixed(6),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    _formatDate(location.recordedAt) +
                        (location.accuracyM == null
                            ? ''
                            : '\nAccuracy: ' +
                                location.accuracyM!.toStringAsFixed(1) +
                                ' m'),
                  ),
                  trailing: Text(
                    location.speedKph == null
                        ? '—'
                        : location.speedKph!.toStringAsFixed(0) + ' km/h',
                  ),
                  isThreeLine: location.accuracyM != null,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class CommandsPage extends StatefulWidget {
  const CommandsPage({
    super.key,
    required this.api,
    required this.devices,
    required this.selectedDeviceId,
    required this.rows,
    required this.onSelectDevice,
    required this.onRefresh,
    required this.onCreated,
  });

  final FleetApi api;
  final List<FleetDevice> devices;
  final String? selectedDeviceId;
  final List<FleetCommand> rows;
  final ValueChanged<String?> onSelectDevice;
  final Future<void> Function() onRefresh;
  final Future<void> Function() onCreated;

  @override
  State<CommandsPage> createState() => _CommandsPageState();
}

class _CommandsPageState extends State<CommandsPage> {
  int _reportingInterval = 60;
  bool _sending = false;
  String? _error;

  Future<void> _sendCommand(String type) async {
    final deviceId = widget.selectedDeviceId;
    if (deviceId == null) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.api.createCommand(
        deviceId: deviceId,
        commandType: type,
        reportingIntervalSeconds:
            type == 'set_reporting_interval' ? _reportingInterval : null,
      );
      await widget.onCreated();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Command added to the device queue')),
        );
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasDevice = widget.devices.any(
      (device) => device.id == widget.selectedDeviceId,
    );
    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Device commands',
            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 12),
          _DevicePicker(
            devices: widget.devices,
            selectedDeviceId: hasDevice ? widget.selectedDeviceId : null,
            onChanged: widget.onSelectDevice,
          ),
          const SizedBox(height: 14),
          if (!hasDevice)
            const _EmptyState(
              icon: Icons.tune,
              title: 'Select a tracker',
              message: 'Choose a registered tracker before sending a command.',
            )
          else ...[
            Card(
              elevation: 0,
              color: Colors.white,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Request an immediate location',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _sending
                          ? null
                          : () => _sendCommand('request_location'),
                      icon: const Icon(Icons.my_location),
                      label: const Text('Request location'),
                    ),
                    const Divider(height: 28),
                    const Text(
                      'Set reporting interval',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<int>(
                      value: _reportingInterval,
                      decoration: const InputDecoration(
                        labelText: 'Interval',
                        border: OutlineInputBorder(),
                      ),
                      items: const [30, 60, 300, 600, 1800]
                          .map(
                            (value) => DropdownMenuItem(
                              value: value,
                              child: Text(value.toString() + ' seconds'),
                            ),
                          )
                          .toList(),
                      onChanged: _sending
                          ? null
                          : (value) {
                              if (value != null) {
                                setState(() => _reportingInterval = value);
                              }
                            },
                    ),
                    const SizedBox(height: 10),
                    FilledButton(
                      onPressed: _sending
                          ? null
                          : () => _sendCommand('set_reporting_interval'),
                      child: _sending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Queue interval command'),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _error!,
                        style: const TextStyle(color: Color(0xFFB42318)),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Command history',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                IconButton(
                  onPressed: () => widget.onRefresh(),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            if (widget.rows.isEmpty)
              const _EmptyState(
                icon: Icons.outbox_outlined,
                title: 'No commands yet',
                message: 'Commands you queue for this tracker will appear here.',
              )
            else
              ...widget.rows.map(
                (command) => Card(
                  elevation: 0,
                  color: Colors.white,
                  child: ListTile(
                    leading: const Icon(Icons.send_outlined),
                    title: Text(_commandLabel(command)),
                    subtitle: Text(
                      _formatDate(command.createdAt) +
                          (command.resultMessage == null
                              ? ''
                              : '\n' + command.resultMessage!),
                    ),
                    trailing: _StatusPill(status: command.status),
                    isThreeLine: command.resultMessage != null,
                  ),
                ),
              ),
            const SizedBox(height: 8),
            const _InfoNote(
              text:
                  'Queued does not mean executed. A device integration agent must poll the queue, translate the command into the tracker protocol and report its result. The current GT06 listener does not yet transmit these commands to physical trackers.',
            ),
          ],
        ],
      ),
    );
  }
}

class _DevicePicker extends StatelessWidget {
  const _DevicePicker({
    required this.devices,
    required this.selectedDeviceId,
    required this.onChanged,
  });

  final List<FleetDevice> devices;
  final String? selectedDeviceId;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    if (devices.isEmpty) {
      return const InputDecorator(
        decoration: InputDecoration(
          labelText: 'Tracker',
          border: OutlineInputBorder(),
        ),
        child: Text('No registered devices'),
      );
    }
    return DropdownButtonFormField<String>(
      value: selectedDeviceId,
      decoration: const InputDecoration(
        labelText: 'Tracker',
        border: OutlineInputBorder(),
      ),
      items: devices
          .map(
            (device) => DropdownMenuItem(
              value: device.id,
              child: Text(device.name, overflow: TextOverflow.ellipsis),
            ),
          )
          .toList(),
      onChanged: onChanged,
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final isGood = status == 'acknowledged';
    final isFailed = status == 'failed' || status == 'expired';
    final color = isGood
        ? const Color(0xFF16845B)
        : isFailed
            ? const Color(0xFFB42318)
            : const Color(0xFF946200);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(30),
      ),
      child: Text(
        status,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          children: [
            Icon(icon, size: 38, color: const Color(0xFF7890A8)),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                height: 1.4,
                color: Color(0xFF64748B),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoNote extends StatelessWidget {
  const _InfoNote({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFEAF2F7),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline, color: Color(0xFF176B87), size: 20),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 12,
                height: 1.4,
                color: Color(0xFF29465D),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _formatDate(DateTime value) {
  final local = value.toLocal();
  final day = local.day.toString().padLeft(2, '0');
  final month = local.month.toString().padLeft(2, '0');
  final year = local.year.toString();
  final hour = local.hour.toString().padLeft(2, '0');
  final minute = local.minute.toString().padLeft(2, '0');
  final second = local.second.toString().padLeft(2, '0');
  return day + '/' + month + '/' + year + ' ' + hour + ':' + minute + ':' + second;
}

String _commandLabel(FleetCommand command) {
  if (command.commandType == 'request_location') {
    return 'Request location';
  }
  if (command.commandType == 'set_reporting_interval') {
    final interval = command.payload['reporting_interval_seconds'];
    return 'Set reporting interval: ' + interval.toString() + ' sec';
  }
  return command.commandType;
}
