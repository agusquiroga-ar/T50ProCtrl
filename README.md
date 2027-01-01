# T50 Pro Control

App no oficial para monitorear, controlar y debuggear un Ecovacs Deebot T50 Pro
Omni (modelo `elrxgb`) desde Windows y Android. No está afiliada a Ecovacs.

- `app/`: la app, en Flutter.
- `tools/diagnostico_deebot.py`: diagnóstico por línea de comandos.
- `docs/alcance.md`: qué se puede hacer con este modelo, qué no y el plan.

## Instalar

Cada cambio en `app/` compila los instaladores en la pestaña **Actions**, dentro
de la última corrida de "App":

- `T50ProControl-windows`: descomprimir y abrir `t50proctrl.exe`.
- `T50ProControl-android`: copiar el `.apk` al teléfono y abrirlo. Las versiones
  salen con una firma de prueba que cambia, así que para actualizar hay que
  desinstalar la anterior.

## Desarrollar

```
cd app
flutter test
flutter run -d windows
```

## Privacidad

La contraseña va cifrada a Ecovacs y no se guarda. La sesión y el PIN de video
quedan en el almacén seguro del sistema. El repo es público: no subir informes ni registros sin
revisar.

## Licencia

GPL-3.0. El protocolo está portado de
[deebot-client](https://github.com/DeebotUniverse/client.py), que usa esa licencia.
