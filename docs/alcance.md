# Alcance y arquitectura

Robot: T50 Pro Omni negra, modelo `elrxgb`. Actualizado el 1/1/2027.

Con el robot real (firmware 1.123.127) ya contestaron, desde el script de
diagnóstico: login nuevo, batería, carga, errores, actividad, Wi-Fi, desgaste,
firmware y uso total. El historial volvió vacío. Agustín usó la primera versión de la app
con el robot y le funcionó. El mapa y la cámara todavía no se probaron.

## Qué se puede y qué no

| Función | Situación | En la app |
|---|---|---|
| Limpiar, pausar, detener, volver, hacer sonar | Declarado para este modelo en deebot-client | Sí |
| Modo, succión, agua, pasadas y otros ajustes | Declarado para este modelo | Sí |
| Batería, errores, Wi-Fi, posición, desgaste, uso | Declarado para este modelo | Sí |
| Vaciar polvo | Declarado para este modelo | Sí |
| Lavar y secar mopas | Funciona en otras T50, sin confirmar en esta | Sí, a confirmar |
| Mapa, recorrido y limpieza por ambiente | Declarado para este modelo, sin probar con el robot | Sí |
| Ver paredes virtuales y zonas sin trapeo | Declarado para este modelo, sin probar con el robot | Sí |
| Editar zonas, horarios, historial | Protocolo parcialmente conocido | Falta |
| Cámara en vivo, con PIN | Funciona en una T50 Pro Omni Gen3 (`npwtuz`); acá, probada contra un robot simulado | Sí |
| Manejo manual | Avanzar y frenar probados en esa misma Gen3 | Sí |
| Hablar por el robot | Funciona en esa misma Gen3 | Falta |
| Escuchar el micrófono | Un reporte positivo sin modelo ni código; otro autor no pudo | Botón a prueba |
| LiDAR crudo, sensores anticaída, giróscopo | Sin comando conocido en la nube; harían falta permisos root | No |
| Logs internos del robot | Igual que arriba | No |

De los sensores sin lectura directa, la app ve las fallas: llegan como códigos
de error.

## Arquitectura

Una sola app Flutter para Windows y Android que habla directo con la nube de
Ecovacs, igual que la oficial. No necesita una PC prendida ni un servidor propio.

- **Por qué no usar deebot-client tal cual:** es Python 3.14 con una parte en
  Rust y no publica versión para Android. Obligaría a dejar una PC prendida.
- **Por qué Flutter:** comparte casi todo el código entre las dos plataformas y
  tiene librería WebRTC, que hace falta para la cámara.

```
app/lib/ecovacs/  cloud          login y comandos (HTTPS)
                  push_channel   avisos en vivo (MQTT)
                  robot          estado, órdenes y registro
                  robot_map      mapa en uso, ambientes y recorrido
                  live_view      sesión de cámara (WebRTC); kinesis_signaling y aws_signer la conectan
                  manual_drive   avanzar, girar y frenar
app/lib/ui/       control, mapa, cámara, estado, ajustes, consola
```

La consola también muestra los comandos que la app oficial le manda al robot, si
Ecovacs los reenvía a esta sesión. Sería la mejor forma de descubrir funciones
sin documentar.

## Riesgos

- Usa interfaces privadas: Ecovacs puede cambiarlas. El login ya cambió en
  noviembre de 2026, y la app usa el nuevo.
- El servidor de avisos en vivo se usa sin validar su certificado, igual que
  en deebot-client. El login y los comandos sí lo validan.

## Plan

1. Hecho: base con control, estado, ajustes y consola.
2. Hecho, falta probar con el robot: mapa, recorrido y limpieza por ambiente.
3. Hecho, falta probar con el robot: cámara en vivo y manejo manual.
4. Audio: hablar primero, escuchar después.
5. Horarios, zonas prohibidas e historial.
