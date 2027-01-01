import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:t50proctrl/ecovacs/cloud.dart';
import 'package:t50proctrl/ui/home_page.dart';
import 'package:t50proctrl/ui/login_page.dart';
import 'package:t50proctrl/ui/map_view.dart';

import 'fake_ecovacs.dart';
import 'robot_test.dart' show robotFor;

/// Con CAPTURAS=carpeta guarda una imagen de cada pantalla.
final _shots = Platform.environment['CAPTURAS'];

Future<void> _loadFonts() async {
  final root = Platform.environment['FLUTTER_ROOT'];
  final dir = '$root/bin/cache/artifacts/material_fonts';
  for (final (family, file) in [
    ('Roboto', 'Roboto-Regular.ttf'),
    ('MaterialIcons', 'MaterialIcons-Regular.otf'),
  ]) {
    final bytes = File('$dir/$file').readAsBytesSync();
    await (FontLoader(
      family,
    )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
  }
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  await expectLater(
    find.byType(MaterialApp),
    matchesGoldenFile(Uri.file('$_shots/$name.png')),
  );
}

Widget _app(Widget home) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: ThemeData(
    colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0B7A75)),
  ),
  home: home,
);

void main() {
  setUpAll(() async {
    if (_shots != null) await _loadFonts();
  });

  for (final (size, device) in [
    (const Size(390, 844), 'android'),
    (const Size(1100, 750), 'pc'),
  ]) {
    testWidgets('recorre las pantallas en $device', (tester) async {
      tester.view
        ..physicalSize = size * 2
        ..devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final fake = FakeEcovacs()..useMap();
      // Dos errores juntos: el caso de texto más largo.
      fake.robot['getError'] = {
        'code': [104, 323],
      };
      final robot = robotFor(fake);
      addTearDown(robot.dispose);
      await tester.runAsync(robot.refreshAll);
      await tester.pumpWidget(_app(HomePage(robot: robot, onLogout: () {})));
      await tester.pumpAndSettle();

      expect(find.text('Cargando en la base'), findsOneWidget);
      expect(find.text('Batería 82%'), findsOneWidget);
      await _shot(tester, '$device-control');

      await tester.tap(find.text('Mapa').last);
      await tester.pumpAndSettle();
      await tester.runAsync(robot.map.load);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterChip, 'Cocina'));
      // El living, tocando el dibujo.
      final area = tester.getRect(find.byType(MapCanvas));
      final living = MapFrame.fit(
        [for (final p in robot.map.shape!.outlines.single) (x: p.x, y: p.y)],
        0,
        area.size,
      )((x: 2500, y: 1000));
      await tester.tapAt(area.topLeft + living);
      await tester.pumpAndSettle();
      expect(find.text('Limpiar 2 ambientes'), findsOneWidget);
      await _shot(tester, '$device-mapa');
      await tester.tap(find.text('Limpiar 2 ambientes'));
      await tester.pumpAndSettle();
      expect(
        fake.commands.lastWhere((c) => c.name == 'clean_V2').args,
        containsPair('content', {'type': 'spotArea', 'value': '2,1'}),
      );

      for (final (section, expected) in [
        ('Cámara', 'Manejo manual'),
        ('Estado', 'Cepillo principal'),
        ('Ajustes', 'Succión'),
        ('Consola', 'Explorar lecturas'),
      ]) {
        await tester.tap(
          section == 'Consola' && device == 'android'
              ? find.byTooltip('Consola')
              : find.text(section).last,
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text(expected),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await _shot(tester, '$device-${section.toLowerCase()}');
      }
    });
  }

  testWidgets('login con código por mail', (tester) async {
    final fake = FakeEcovacs(highRisk: true);
    String? savedCountry;
    await tester.pumpWidget(
      _app(
        LoginPage(
          newCloud: (country) => EcovacsCloud(
            deviceId: 'dev1',
            country: country,
            client: fake.client,
          ),
          onLoggedIn: (_, country) async => savedCountry = country,
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).at(0), 'yo@ejemplo.com');
    await tester.enterText(find.byType(TextField).at(1), 'clave+ñ');
    await tester.tap(find.text('Entrar'));
    await tester.pumpAndSettle();
    expect(find.textContaining('mandó un código'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '123456');
    await tester.tap(find.text('Verificar'));
    await tester.pumpAndSettle();
    expect(savedCountry, 'AR');
  });
}
