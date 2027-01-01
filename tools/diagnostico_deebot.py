# /// script
# requires-python = ">=3.14"
# dependencies = ["deebot-client==18.9.0"]
# ///
"""Diagnóstico de robots Ecovacs (preparado para el modelo elrxgb, T50 Pro Omni).

Uso, con uv instalado (https://docs.astral.sh/uv/):

    uv run diagnostico_deebot.py                  solo lee, no mueve nada
    uv run diagnostico_deebot.py --probar-vaciado además vacía el polvo en la base
    uv run diagnostico_deebot.py --probar-lavado  además lava las mopas (experimental)

Se conecta a la nube de Ecovacs con tu cuenta, usando una librería no oficial.
La contraseña se pide por teclado y no se guarda.
"""

from __future__ import annotations

import argparse
import asyncio
import getpass
import json
import logging
import sys
import uuid
from datetime import datetime
from pathlib import Path

import aiohttp
from deebot_client.api_client import ApiClient
from deebot_client.authentication import Authenticator, create_rest_config
from deebot_client.commands import StationAction
from deebot_client.commands.json import station_action
from deebot_client.commands.json.battery import GetBattery
from deebot_client.commands.json.charge_state import GetChargeState
from deebot_client.commands.json.clean_logs import GetCleanLogs
from deebot_client.commands.json.error import GetError
from deebot_client.commands.json.life_span import GetLifeSpan
from deebot_client.commands.json.network import GetNetInfo
from deebot_client.commands.json.ota import GetOta
from deebot_client.commands.json.stats import GetTotalStats
from deebot_client.commands.json.work_state import GetWorkState
from deebot_client.const import ERROR_CODES
from deebot_client.exceptions import (
    DeebotError,
    DeviceVerificationRequiredError,
    InvalidAuthenticationError,
)
from deebot_client.util import md5

ID_FILE = Path.home() / ".deebot_diagnostico_id"
SIN_ERROR = {0, 100}
PRIVADOS = {"ip", "ssid", "mac", "did", "imageurl", "sn", "bssid"}

ERRORES_ES = {
    101: "Batería baja",
    102: "El robot está levantado del piso",
    103: "Falla en una rueda motriz",
    104: "Sensores anticaída sucios: limpialos con un paño seco",
    105: "El robot está trabado",
    106: "Cepillo lateral vencido",
    107: "Filtro vencido",
    108: "Cepillo lateral enredado",
    109: "Cepillo principal enredado",
    110: "Falta el depósito de polvo",
    111: "Paragolpes trabado",
    112: "Falla del sensor láser",
    114: "Depósito de polvo lleno",
    128: "Falta alguno de los soportes de mopa",
    129: "Soporte de mopa enredado",
    208: "Falla del sensor de luz estructurada",
    209: "Falla del sensor de distancia (D-ToF)",
    301: "Tanque de agua limpia vacío",
    302: "Tanque de agua sucia lleno",
    303: "Falta el tanque de agua limpia",
    304: "Falta el tanque de agua sucia",
    305: "Tanque de agua sucia lleno",
    306: "Falta el filtro de la bandeja de lavado",
    307: "Falla de la base",
    308: "Falla de comunicación entre robot y base",
    310: "Tapa abierta",
    311: "Cambiar la bolsa de polvo",
    312: "Bolsa de polvo llena",
    319: "Queda poca solución de limpieza",
    322: "Tanque de agua limpia vacío o mal colocado",
    323: "Tanque de agua sucia lleno o mal colocado",
}
PIEZAS = {
    "brush": "Cepillo principal",
    "sideBrush": "Cepillo lateral",
    "heap": "Filtro",
    "handFilter": "Filtro de mano",
    "unitCare": "Limpieza de sensores",
    "cleaningSolution": "Solución de limpieza",
    "roundMop": "Mopas",
    "dustBag": "Bolsa de polvo",
}
ESTADO_ROBOT = {"idle": "en reposo", "cleaning": "limpiando"}
ESTADO_BASE = {
    "idle": "en reposo",
    "emptying": "vaciando polvo",
    "washing": "lavando mopas",
    "drying": "secando mopas",
    "goCharging": "robot volviendo",
    "goEmptying": "robot volviendo a vaciar",
}
FIN_LIMPIEZA = {1: "terminada", 2: "detenida a mano", 3: "terminada con avisos"}


class Informe:
    """Acumula las líneas del informe y las respuestas crudas."""

    def __init__(self) -> None:
        self.lineas: list[str] = []
        self.crudo: dict[str, object] = {}
        self.cuenta = {"OK": 0, "AVISO": 0, "FALLA": 0, "SIN DATO": 0}

    def texto(self, linea: str) -> None:
        print(linea)
        self.lineas.append(linea)

    def nota(self, nivel: str, linea: str) -> None:
        self.cuenta[nivel] += 1
        self.texto(f"[{nivel:^8}] {linea}")


def ocultar(valor: object) -> object:
    """Quita datos personales de las respuestas antes de guardarlas."""
    if isinstance(valor, dict):
        return {
            k: "<oculto>" if k.lower() in PRIVADOS else ocultar(v)
            for k, v in valor.items()
        }
    if isinstance(valor, list):
        return [ocultar(v) for v in valor]
    return valor


def describir_error(codigo: int) -> str:
    return ERRORES_ES.get(codigo) or ERROR_CODES.get(codigo) or "sin descripción conocida"


class Robot:
    def __init__(self, auth: Authenticator, info: dict, informe: Informe) -> None:
        self.auth, self.info, self.informe = auth, info, informe

    async def pedir(self, comando, clave: str | None = None) -> dict:
        """Envía un comando y devuelve la respuesta completa ({} si falló)."""
        try:
            r = await comando._execute_api_request(self.auth, self.info)
        except DeebotError as ex:
            r = {"ret": "fail", "error": f"{type(ex).__name__}: {ex}"}
        self.informe.crudo[clave or comando.NAME] = ocultar(r)
        return r

    async def datos(self, comando, clave: str | None = None):
        """Devuelve body.data de la respuesta, o None si el robot no contestó bien."""
        r = await self.pedir(comando, clave)
        if r.get("ret") != "ok" or not isinstance(r.get("resp"), dict):
            return None
        return r["resp"].get("body", {}).get("data")

    async def errores(self, clave: str = "getError") -> list[int] | None:
        d = await self.datos(GetError(), clave)
        if not isinstance(d, dict) or not isinstance(d.get("code"), list):
            return None
        return [int(c) for c in d["code"] if int(c) not in SIN_ERROR]

    async def estado(self, clave: str = "getWorkState") -> tuple[str | None, str | None]:
        d = await self.datos(GetWorkState(), clave)
        if not isinstance(d, dict):
            return None, None
        return (
            (d.get("robotState") or {}).get("state"),
            (d.get("stationState") or {}).get("state"),
        )


async def iniciar_sesion(auth: Authenticator) -> None:
    try:
        await auth.authenticate()
    except DeviceVerificationRequiredError:
        print("\nEcovacs pide verificar este equipo. Te manda un código por email.")
        await auth.request_device_verification_code()
        codigo = await asyncio.to_thread(input, "Código recibido: ")
        await auth.verify_device(codigo)


async def leer(robot: Robot, vidas: list) -> bool:
    """Lee todo sin mover nada. Devuelve False si el robot no responde."""
    inf = robot.informe

    r = await robot.pedir(GetBattery())
    if r.get("ret") != "ok":
        motivo = "está desconectado" if r.get("errno") == 4200 else "no respondió"
        inf.nota("FALLA", f"El robot {motivo}. Revisá que esté encendido y con Wi-Fi.")
        return False
    bateria = (r.get("resp", {}).get("body", {}).get("data") or {}).get("value")
    carga = await robot.datos(GetChargeState())
    cargando = isinstance(carga, dict) and carga.get("isCharging") == 1
    if bateria is None:
        inf.nota("SIN DATO", "Batería")
    else:
        detalle = "en la base" if cargando else "fuera de la base"
        nivel = "AVISO" if bateria < 20 and not cargando else "OK"
        inf.nota(nivel, f"Batería {bateria}%, {detalle}")

    errores = await robot.errores()
    if errores is None:
        inf.nota("SIN DATO", "Errores activos")
    elif errores:
        for c in errores:
            inf.nota("FALLA", f"Error {c}: {describir_error(c)}")
    else:
        inf.nota("OK", "Sin errores activos")

    er, eb = await robot.estado()
    if er is None and eb is None:
        inf.nota("SIN DATO", "Estado de robot y base")
    else:
        inf.nota(
            "OK",
            f"Robot {ESTADO_ROBOT.get(er, er)}, base {ESTADO_BASE.get(eb, eb)}",
        )

    red = await robot.datos(GetNetInfo())
    try:
        rssi = int(float(red["rssi"]))
    except (TypeError, KeyError, ValueError):
        inf.nota("SIN DATO", "Señal Wi-Fi")
    else:
        inf.nota("AVISO" if rssi < -75 else "OK", f"Señal Wi-Fi {rssi} dBm")

    piezas = await robot.datos(GetLifeSpan(vidas))
    if not isinstance(piezas, list) or not piezas:
        inf.nota("SIN DATO", "Vida útil de accesorios")
    else:
        for p in piezas:
            try:
                pct = round(int(p["left"]) / int(p["total"]) * 100)
            except (KeyError, ValueError, ZeroDivisionError):
                continue
            nombre = PIEZAS.get(p["type"], p["type"])
            extra = ": cambiar o limpiar" if pct <= 10 else ""
            inf.nota("AVISO" if pct <= 10 else "OK", f"{nombre} {pct}%{extra}")

    ota = await robot.datos(GetOta())
    if isinstance(ota, dict) and ota.get("ver"):
        inf.texto(f"           Firmware {ota['ver']}")

    tot = await robot.datos(GetTotalStats())
    if isinstance(tot, dict) and {"area", "time", "count"} <= tot.keys():
        inf.texto(
            f"           Uso total: {tot['count']} limpiezas, {tot['area']} m², "
            f"{int(tot['time']) // 3600} h"
        )

    logs = (await robot.pedir(GetCleanLogs())).get("logs")
    if logs:
        inf.texto("\nÚltimas limpiezas:")
        for l in sorted(logs, key=lambda x: x.get("ts", 0), reverse=True)[:5]:
            fecha = datetime.fromtimestamp(l.get("ts", 0)).strftime("%d/%m %H:%M")
            fin = FIN_LIMPIEZA.get(int(l.get("stopReason", -2)), "sin dato del final")
            inf.texto(
                f"  {fecha}  {l.get('area', '?')} m²  "
                f"{int(l.get('last', 0)) // 60} min  {fin}"
            )
    else:
        inf.texto("           Historial de limpiezas: no disponible por esta vía")
    return True


async def probar(robot: Robot, accion: StationAction, nombre: str, esperado: str,
                 inicio: int, fin: int, pausa: float) -> None:
    """Dispara una función de la base y verifica que empiece y termine sin errores."""
    inf = robot.informe
    inf.texto(f"\nPrueba: {nombre}")
    carga = await robot.datos(GetChargeState(), "previa_carga")
    er, eb = await robot.estado("previa_estado")
    if not (isinstance(carga, dict) and carga.get("isCharging") == 1):
        inf.nota("SIN DATO", "No se probó: el robot tiene que estar cargando en la base")
        return
    if er != "idle" or eb != "idle":
        inf.nota("SIN DATO", "No se probó: el robot o la base están ocupados")
        return
    previos = await robot.errores("previa_errores")
    if previos is None or previos:
        inf.nota("SIN DATO", "No se probó: hay errores activos o no se pudieron leer")
        return
    ok = await asyncio.to_thread(input, f"Va a arrancar el {nombre}. ¿Seguir? (s/n): ")
    if ok.strip().lower() not in {"s", "si", "sí"}:
        inf.nota("SIN DATO", "Prueba cancelada")
        return

    r = await robot.pedir(station_action.StationAction(accion), f"prueba_{accion.name}")
    if r.get("ret") != "ok" or r.get("resp", {}).get("body", {}).get("code") != 0:
        inf.nota("FALLA", "El robot no aceptó la orden (puede ser un límite del modelo)")
        return

    reloj = asyncio.get_running_loop().time
    t0, arranco = reloj(), False
    while reloj() - t0 < (fin if arranco else inicio):
        _, eb = await robot.estado(f"prueba_{accion.name}_estado")
        if eb == esperado and not arranco:
            arranco = True
            print("           Arrancó, espero a que termine...")
        elif arranco and eb is not None and eb != esperado:
            break
        nuevos = await robot.errores(f"prueba_{accion.name}_errores")
        if nuevos:
            break
        await asyncio.sleep(pausa)
    else:
        if arranco:
            inf.nota("AVISO", f"Arrancó pero no terminó en {fin} s")
        else:
            inf.nota("AVISO", "Aceptó la orden, pero no se detectó que arrancara")
        return

    errores = await robot.errores(f"prueba_{accion.name}_errores")
    if errores:
        for c in errores:
            inf.nota("FALLA", f"Error {c}: {describir_error(c)}")
    elif errores is None:
        inf.nota("AVISO", "Terminó, pero no se pudieron leer los errores")
    else:
        inf.nota("OK", f"El {nombre} arrancó y terminó sin errores")


def id_equipo() -> str:
    """Id estable, para que Ecovacs no pida verificar el equipo cada vez."""
    if ID_FILE.exists() and (guardado := ID_FILE.read_text().strip()):
        return guardado
    nuevo = md5(str(uuid.uuid4()))
    ID_FILE.write_text(nuevo)
    return nuevo


async def main() -> int:
    ap = argparse.ArgumentParser(description="Diagnóstico de robots Ecovacs")
    ap.add_argument("--pais", default="AR", help="país de la cuenta (por defecto AR)")
    ap.add_argument("--probar-vaciado", action="store_true")
    ap.add_argument("--probar-lavado", action="store_true", help="experimental")
    ap.add_argument("--url", help=argparse.SUPPRESS)  # servidor simulado
    ap.add_argument("--pausa", type=float, default=2, help=argparse.SUPPRESS)
    args = ap.parse_args()
    logging.basicConfig(level=logging.CRITICAL)

    cuenta = input("Email de tu cuenta Ecovacs: ").strip()
    clave = md5(getpass.getpass("Contraseña (no se muestra): "))

    async with aiohttp.ClientSession() as sesion:
        config = create_rest_config(
            sesion, device_id=id_equipo(), alpha_2_country=args.pais.upper(),
            override_rest_url=args.url,
        )
        auth = Authenticator(config, cuenta, clave)
        try:
            try:
                await iniciar_sesion(auth)
                equipos = (await ApiClient(auth).get_devices()).mqtt
            except InvalidAuthenticationError:
                print("Email, contraseña o código incorrectos.")
                return 1
            except (DeebotError, aiohttp.ClientError) as ex:
                print(f"No pude conectarme a Ecovacs: {type(ex).__name__}: {ex}")
                return 1
            if not equipos:
                print("No encontré robots compatibles en la cuenta. Revisá --pais.")
                return 1

            inf = Informe()
            for eq in equipos:
                info = eq.api
                inf.texto(
                    f"\n=== {info.get('nick') or info.get('deviceName') or 'Robot'} "
                    f"(modelo {info['class']}) · {datetime.now():%d/%m/%Y %H:%M} ===\n"
                )
                robot = Robot(auth, info, inf)
                caps = eq.static.capabilities
                if not await leer(robot, list(caps.life_span.types)):
                    continue
                if args.probar_vaciado:
                    await probar(robot, StationAction.EMPTY_DUSTBIN, "vaciado de polvo",
                                 "emptying", 60, 120, args.pausa)
                if args.probar_lavado:
                    await probar(robot, StationAction.WASH_MOP, "lavado de mopas",
                                 "washing", 90, 600, args.pausa)

            c = inf.cuenta
            inf.texto(
                f"\nResumen: {c['OK']} bien, {c['AVISO']} avisos, "
                f"{c['FALLA']} fallas, {c['SIN DATO']} sin dato"
            )
            base = f"diagnostico_{datetime.now():%Y%m%d_%H%M%S}"
            Path(f"{base}.txt").write_text("\n".join(inf.lineas), encoding="utf-8")
            Path(f"{base}.json").write_text(
                json.dumps(inf.crudo, indent=2, ensure_ascii=False), encoding="utf-8"
            )
            print(f"Guardado en {base}.txt y {base}.json")
            return 2 if c["FALLA"] else 0
        finally:
            await auth.teardown()


if __name__ == "__main__":
    try:
        sys.exit(asyncio.run(main()))
    except KeyboardInterrupt:
        print("\nCancelado.")
        sys.exit(130)
