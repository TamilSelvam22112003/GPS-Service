import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;

const String _configuredApiBaseUrl = String.fromEnvironment(
  'GPS_API_BASE_URL',
  defaultValue: 'http://10.0.2.2:8000',
);

void main() {
  runApp(const GpsFleetApp());
}

class GpsFleetApp extends StatefulWidget {
  const GpsFleetApp({super.key, http.Client? client}) : _client = client;

  final http.Client? _client;

  @override
  State<GpsFleetApp> createState() => _GpsFleetAppState();
}

class _GpsFleetAppState extends State<GpsFleetApp> {
  late final http.Client _client;
  late final TextEditingController _urlController;
  Timer? _pollTimer;

  String _baseUrl = _configuredApiBaseUrl;
  bool _loading = false;
  bool? _serverHealthy;
  String? _errorMessage;
  int _activeConnections = 0;
  DateTime? _lastChecked;

  @override
  void initState() {
    super.initState();
    _client = widget._client ?? http.Client();
    _urlController = TextEditingController(text: _baseUrl);
    _refresh();
    _pollTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => _refresh(),
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _urlController.dispose();
    _client.close();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _errorMessage = null;
    });

    try {
      final uri = Uri.parse('$_baseUrl/health');
      final response = await _client
          .get(uri, headers: const {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 6));

      if (response.statusCode != 200) {
        throw http.ClientException(
          'Server returned HTTP ${response.statusCode}',
          uri,
        );
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic> || decoded['status'] != 'ok') {
        throw const FormatException('Unexpected /health response');
      }

      final connections = decoded['active_tracker_connections'];
      if (!mounted) return;
      setState(() {
        _serverHealthy = true;
        _activeConnections = connections is int ? connections : 0;
        _lastChecked = DateTime.now();
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _serverHealthy = false;
        _errorMessage = error.toString();
        _lastChecked = DateTime.now();
        _loading = false;
      });
    }
  }

  Future<void> _configureServer() async {
    _urlController.text = _baseUrl;
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Server connection'),
        content: TextField(
          controller: _urlController,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: 'API base URL',
            hintText: 'http://192.168.1.10:8000',
            helperText:
                'Use your server LAN IP on a physical phone, not 10.0.2.2.',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, _urlController.text.trim()),
            child: const Text('Save and test'),
          ),
        ],
      ),
    );

    if (value == null || !mounted) return;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        !uri.hasAuthority ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Enter a valid http:// or https:// server URL.'),
        ),
      );
      return;
    }

    setState(() {
      _baseUrl = value.replaceFirst(RegExp(r'/+$'), '');
      _urlController.text = _baseUrl;
      _serverHealthy = null;
    });
    await _refresh();
  }

  String get _statusLabel {
    if (_loading && _serverHealthy == null) return 'Checking server';
    if (_serverHealthy == true) return 'Server connected';
    if (_serverHealthy == false) return 'Server unreachable';
    return 'Not checked';
  }

  Color get _statusColor {
    if (_serverHealthy == true) return const Color(0xFF16845B);
    if (_serverHealthy == false) return const Color(0xFFB54735);
    return const Color(0xFF64748B);
  }

  String get _lastCheckedLabel {
    final value = _lastChecked;
    if (value == null) return 'Not checked yet';
    final local = value.toLocal();
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    final second = local.second.toString().padLeft(2, '0');
    return '$hour:$minute:$second';
  }

  @override
  Widget build(BuildContext context) {
    const navy = Color(0xFF13243A);
    return MaterialApp(
      title: 'GPS Fleet',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF176B87),
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFF3F6FA),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFFF3F6FA),
          foregroundColor: navy,
          centerTitle: false,
        ),
      ),
      home: Scaffold(
        appBar: AppBar(
          title: const Text(
            'GPS Fleet',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          actions: [
            IconButton(
              tooltip: 'Configure server',
              onPressed: _configureServer,
              icon: const Icon(Icons.settings_outlined),
            ),
            IconButton(
              tooltip: 'Refresh status',
              onPressed: _loading ? null : _refresh,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
            children: [
              _buildStatusCard(),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(child: _metricCard('TCP sessions', '$_activeConnections')),
                  const SizedBox(width: 12),
                  Expanded(child: _metricCard('Registered devices', '—')),
                ],
              ),
              const SizedBox(height: 20),
              const Text(
                'Fleet overview',
                style: TextStyle(
                  color: navy,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              _buildEmptyFleetCard(),
              const SizedBox(height: 16),
              _buildCapabilityNotice(),
              const SizedBox(height: 14),
              Text(
                'API: $_baseUrl',
                style: const TextStyle(color: Color(0xFF64748B), fontSize: 12),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatusCard() {
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: _statusColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(Icons.cloud_outlined, color: _statusColor),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _statusLabel,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: _statusColor,
                        ),
                      ),
                      Text(
                        'Last checked: $_lastCheckedLabel',
                        style: const TextStyle(
                          color: Color(0xFF64748B),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_loading) const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ],
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 14),
              Text(
                _errorMessage!,
                style: const TextStyle(color: Color(0xFFB54735), fontSize: 12),
              ),
            ],
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _loading ? null : _refresh,
                icon: const Icon(Icons.sync),
                label: const Text('Test server connection'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _metricCard(String label, String value) {
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              value,
              style: const TextStyle(
                color: Color(0xFF13243A),
                fontSize: 26,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: const TextStyle(color: Color(0xFF64748B), fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyFleetCard() {
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: const Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 26),
        child: Column(
          children: [
            const Icon(Icons.directions_car_outlined, size: 42, color: Color(0xFF7890A8)),
            const SizedBox(height: 12),
            const Text(
              'No devices available yet',
              style: TextStyle(
                color: Color(0xFF13243A),
                fontWeight: FontWeight.w700,
                fontSize: 16,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Device registration and live-location APIs are not implemented on the server yet.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF64748B), height: 1.4),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCapabilityNotice() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFEAF2F7),
        borderRadius: BorderRadius.circular(16),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, color: Color(0xFF176B87)),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'This preview tests connectivity to the GPS Service health API. Live maps, trip history, geofences, alerts and account sign-in will be enabled when their authenticated backend APIs are implemented.',
              style: TextStyle(
                color: Color(0xFF29465D),
                height: 1.4,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
