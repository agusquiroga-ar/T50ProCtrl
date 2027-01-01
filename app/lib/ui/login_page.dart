import 'package:material_ui/material_ui.dart';

import '../ecovacs/cloud.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({
    super.key,
    required this.newCloud,
    required this.onLoggedIn,
    this.notice,
    this.onRetry,
  });

  final EcovacsCloud Function(String country) newCloud;
  final Future<void> Function(EcovacsCloud cloud, String country) onLoggedIn;
  final String? notice;
  final VoidCallback? onRetry;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _country = TextEditingController(text: 'AR');
  final _code = TextEditingController();
  EcovacsCloud? _pending;
  bool _busy = false;
  String? _error;

  String get _countryCode => _country.text.trim().toUpperCase();

  @override
  void initState() {
    super.initState();
    _error = widget.notice;
  }

  @override
  void dispose() {
    for (final c in [_email, _password, _country, _code]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on CloudException catch (e) {
      _error = e.message;
    } on Object catch (e) {
      _error = 'No se pudo conectar con Ecovacs (${e.runtimeType})';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _login() => _run(() async {
    if (!RegExp(r'^[A-Z]{2}$').hasMatch(_countryCode)) {
      throw CloudException('El país va con dos letras, por ejemplo AR');
    }
    final cloud = widget.newCloud(_countryCode);
    final email = _email.text.trim();
    try {
      await cloud.login(email, _password.text);
    } on CloudException catch (e) {
      if (e.kind != CloudErrorKind.needsVerification) rethrow;
      await cloud.requestVerificationCode(email);
      _pending = cloud;
      return;
    }
    await widget.onLoggedIn(cloud, _countryCode);
  });

  Future<void> _verify() => _run(() async {
    final cloud = _pending!;
    await cloud.verify(_email.text.trim(), _code.text);
    await widget.onLoggedIn(cloud, _countryCode);
  });

  @override
  Widget build(BuildContext context) {
    final verifying = _pending != null;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 16,
                children: [
                  Text('T50 Pro Control', style: text.headlineMedium),
                  Text(
                    verifying
                        ? 'Ecovacs mandó un código a ${_email.text.trim()}.'
                        : 'Entrá con tu cuenta de Ecovacs. La contraseña va '
                              'solo a Ecovacs y no se guarda.',
                  ),
                  if (verifying)
                    TextField(
                      controller: _code,
                      autofocus: true,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Código',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => _busy ? null : _verify(),
                    )
                  else ...[
                    TextField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(
                        labelText: 'Email',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    TextField(
                      controller: _password,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Contraseña',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => _busy ? null : _login(),
                    ),
                    TextField(
                      controller: _country,
                      decoration: const InputDecoration(
                        labelText: 'País de la cuenta',
                        helperText: 'El que elegiste al crear la cuenta',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                  if (_error != null)
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  FilledButton(
                    onPressed: _busy ? null : (verifying ? _verify : _login),
                    child: Text(
                      _busy
                          ? 'Conectando...'
                          : verifying
                          ? 'Verificar'
                          : 'Entrar',
                    ),
                  ),
                  if (verifying)
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                              _pending = null;
                              _code.clear();
                              _error = null;
                            }),
                      child: const Text('Volver'),
                    )
                  else if (widget.onRetry != null)
                    TextButton(
                      onPressed: _busy ? null : widget.onRetry,
                      child: const Text('Reintentar con la sesión guardada'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
