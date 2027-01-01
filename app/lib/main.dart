import 'package:material_ui/material_ui.dart';

import 'ecovacs/cloud.dart';
import 'ecovacs/push_channel.dart';
import 'ecovacs/robot.dart';
import 'session_store.dart';
import 'ui/home_page.dart';
import 'ui/login_page.dart';

/// Servidor simulado para desarrollo:
/// `flutter run --dart-define=ECOVACS_URL=http://localhost:8099`
const _overrideUrl = String.fromEnvironment('ECOVACS_URL');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const T50App());
}

class T50App extends StatelessWidget {
  const T50App({super.key, this.store = const SessionStore()});
  final SessionStore store;

  ThemeData _theme(Brightness brightness) => ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xFF0B7A75),
      brightness: brightness,
    ),
  );

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'T50 Pro Control',
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    home: SessionGate(store: store),
  );
}

/// Decide entre login y robot según haya o no una sesión guardada.
class SessionGate extends StatefulWidget {
  const SessionGate({super.key, required this.store});
  final SessionStore store;

  @override
  State<SessionGate> createState() => _SessionGateState();
}

class _SessionGateState extends State<SessionGate> {
  EcovacsCloud? _cloud;
  Robot? _robot;
  String? _deviceId;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    _robot?.dispose();
    _cloud?.close();
    super.dispose();
  }

  EcovacsCloud _newCloud(String country, [Account? account]) => EcovacsCloud(
    deviceId: _deviceId!,
    country: country,
    account: account,
    overrideUrl: _overrideUrl.isEmpty ? null : Uri.parse(_overrideUrl),
  );

  Future<void> _restore() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _deviceId ??= await widget.store.deviceId();
      final saved = await widget.store.load();
      if (saved != null) {
        await _open(_newCloud(saved.country, saved.account));
      }
    } on Object catch (e) {
      _error = e is CloudException
          ? e.message
          : 'No se pudo conectar con Ecovacs (${e.runtimeType})';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open(EcovacsCloud cloud) async {
    final robots = await cloud.robots();
    if (robots.isEmpty) {
      throw CloudException(
        'La cuenta no tiene robots compatibles. Revisá el país de la cuenta.',
      );
    }
    final info = robots.firstWhere(
      (r) => r.model == 'elrxgb',
      orElse: () => robots.first,
    );
    final robot = Robot(
      cloud,
      info,
      push: _overrideUrl.isEmpty ? PushChannel(cloud, info) : null,
    );
    if (!mounted) {
      robot.dispose();
      return;
    }
    setState(() {
      _cloud = cloud;
      _robot = robot;
      _error = null;
    });
    robot.start();
  }

  Future<void> _loggedIn(EcovacsCloud cloud, String country) async {
    await widget.store.save(cloud.account!, country);
    await _open(cloud);
  }

  Future<void> _logout() async {
    await widget.store.clear();
    _robot?.dispose();
    _cloud?.close();
    setState(() {
      _robot = null;
      _cloud = null;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final robot = _robot;
    if (robot != null) {
      return HomePage(robot: robot, store: widget.store, onLogout: _logout);
    }
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return LoginPage(
      notice: _error,
      onRetry: _error == null ? null : _restore,
      newCloud: _newCloud,
      onLoggedIn: _loggedIn,
    );
  }
}
