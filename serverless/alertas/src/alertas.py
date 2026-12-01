"""Lambda de alertas de Tero (issue #29, ADR 0006).

Recibe por SNS cada cambio de estado de las alarmas de CloudWatch del ambiente (tópico
tero-<ambiente>-alarmas) y publica en tero-<ambiente>-avisos, donde están los mails, un aviso con
lo que el mail de CloudWatch no trae: qué SHA corre cada servicio y desde cuándo, cómo está en
ECS, qué tareas se detuvieron y los últimos errores de sus logs, con los links para seguir.

El contexto nunca frena el aviso: si una búsqueda falla, el aviso sale igual y dice qué faltó.
La función termina con error solo si no puede publicar (o por un bug): Lambda reintenta una vez
y después manda el evento al destino on_failure, que es el mismo tópico de avisos.

Usa solo la biblioteca estándar y el boto3 del runtime python3.13: el zip lleva este archivo y
nada más. Los identificadores van en inglés y los textos en español, como en carts.
"""

import json
import logging
import math
import os
import platform
import re
import sys
from datetime import datetime, timedelta, timezone
from decimal import ROUND_HALF_UP, Decimal, InvalidOperation
from typing import NamedTuple
from urllib.parse import quote
from zoneinfo import ZoneInfo

import boto3
import botocore
from botocore.config import Config
from botocore.exceptions import BotoCoreError, ClientError, ParamValidationError

SERVICE = "alertas"

# Ventana del contexto: de 15 minutos antes del cambio de estado a 1 minuto después.
WINDOW_BEFORE = timedelta(minutes=15)
WINDOW_AFTER = timedelta(minutes=1)
MAX_ERRORS = 5  # líneas de error en el aviso, las más nuevas
MAX_PAGES = 3  # páginas de FilterLogEvents por grupo, como mucho
OLDEST_FIRST_LIMIT = 100  # eventos por página cuando se leen de los más viejos a los más nuevos
MAX_STOPPED = 5  # tareas detenidas en el aviso
MAX_LINE = 200  # caracteres por línea de log o de evento
# Lo que tarda, como mucho, una llamada a AWS con _CONFIG (más abajo) si AWS no contesta: dos
# intentos de 1 s para conectar y 3 s para leer, y hasta 1 s de espera entre los dos. Lo común es un
# servidor que acepta la conexión y no contesta: ahí la llamada corta en unos 7 s (3 s, la espera y
# 3 s). No es un tope duro: read_timeout vale por cada lectura y no por la respuesta entera,
# connect_timeout vale por cada IP que devuelve el DNS, y la resolución del DNS no tiene timeout. Si
# AWS contesta muy lento, la función puede llegar a su timeout de 30 s, y ahí actúan el reintento y
# on_failure.
CALL_MAX_MS = 9_000
# Una lectura de contexto arranca solo si, aunque tarde lo máximo, después queda el peor caso de
# publicar, con 1 s de margen. Si no, se saltea: así, si AWS no contesta, publicar tiene su tiempo.
RESERVE_MS = 2 * CALL_MAX_MS + 1_000
# SNS: el asunto tiene que tener "less than 100 characters". Se recorta también por bytes.
SUBJECT_MAX = 99
# El aviso, y el mensaje que no es de una alarma y se reenvía, llegan hasta acá: SNS acepta hasta
# 256 KiB.
FORWARD_MAX_BYTES = 200_000
# Lo que se registra del mensaje de la alarma (sirve para armar los fixtures de las pruebas).
LOGGED_MESSAGE_MAX = 10_000

LOCAL_TZ = ZoneInfo("America/Montevideo")
EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)
ERROR_PATTERN = '{ $.level = "error" }'
# Como la del panel "Últimos errores" del dashboard y la del runbook de 5xx, con msg y method.
INSIGHTS_QUERY = (
    "fields @timestamp, service, msg, method, path, status, error\n"
    '| filter level = "error"\n'
    "| sort @timestamp desc\n"
    "| limit 50"
)


class Kind(NamedTuple):
    """Cómo se lee cada alarma de Tero en el asunto, según el final de su nombre."""

    what: str  # el nombre corto
    reading: str  # el asunto con valor: {v} es el valor y {t}, el umbral
    unit: str
    scope: str | None  # de quién es la alarma cuando no tiene la dimensión ServiceName
    stopped_tasks: bool  # si el aviso busca las tareas que ECS detuvo


KINDS = {
    "-memoria": Kind("memoria", "memoria al {v} ({t})", " %", None, True),
    "-alb-5xx": Kind("5xx", "{v} de requests con 5xx ({t})", " %", "tienda", False),
}
STATISTICS = {"MAXIMUM": "máximo", "AVERAGE": "promedio", "SUM": "suma", "MINIMUM": "mínimo"}

# ── Logs JSON, con los campos de los servicios: time, level, service y msg ──

_LEVELS = {"WARNING": "warn", "CRITICAL": "error"}
# Atributos que trae todo LogRecord, más los que el runtime de Lambda le agrega a cada registro
# (aws_request_id y tenant_id, en LambdaLoggerFilter): el resto son los campos que se pasan con
# extra=...
_STANDARD = set(vars(logging.LogRecord("", 0, "", 0, "", (), None))) | {
    "message",
    "asctime",
    "aws_request_id",
    "tenant_id",
}
_request = {"id": None}


class JsonFormatter(logging.Formatter):
    def format(self, record):
        entry = {
            "time": datetime.fromtimestamp(record.created, timezone.utc)
            .isoformat(timespec="milliseconds")
            .replace("+00:00", "Z"),
            "level": _LEVELS.get(record.levelname, record.levelname.lower()),
            "service": SERVICE,
            "msg": record.getMessage(),
            "logger": record.name,
        }
        if _request["id"]:
            entry["request_id"] = _request["id"]
        for key, value in vars(record).items():
            if key not in _STANDARD and not key.startswith("_"):
                entry[key] = value
        if record.exc_info:
            entry["error"] = self.formatException(record.exc_info)
        # Sin espacios entre clave y valor, igual que los seis servicios. Termina en un salto de
        # línea, como los formatos del runtime: en Lambda cada registro es un evento aparte igual,
        # pero en el emulador (RIE) las líneas saldrían pegadas.
        return json.dumps(entry, default=str, ensure_ascii=False, separators=(",", ":")) + "\n"


def _configure_logging():
    root = logging.getLogger()
    if not root.handlers:  # fuera de Lambda, en las pruebas
        handler = logging.StreamHandler(sys.stdout)
        handler.terminator = ""  # el salto de línea ya lo pone JsonFormatter
        root.addHandler(handler)
    for handler in root.handlers:
        handler.setFormatter(JsonFormatter())
    # Con el formato de texto de Lambda, el nivel por defecto es WARN: sin esto, no salen los info.
    root.setLevel(logging.INFO)
    # botocore deja en info "Found credentials in environment variables." en cada arranque en frío.
    # Sus warn y sus error siguen saliendo.
    logging.getLogger("botocore").setLevel(logging.WARNING)


_configure_logging()
log = logging.getLogger(SERVICE)

# Timeouts cortos y dos intentos, para que una llamada lenta no se coma el tiempo de publicar: 4 s
# por intento y, entre los dos, la espera del modo standard, al azar y de 1 s como mucho. En total,
# CALL_MAX_MS si AWS no contesta (no es un tope duro: ver más arriba). El segundo intento sirve, por
# ejemplo, para un ThrottlingException cuando suenan varias alarmas a la vez. total_max_attempts
# cuenta el primer intento (max_attempts, en cambio, cuenta solo los reintentos).
_CONFIG = Config(connect_timeout=1, read_timeout=3, retries={"total_max_attempts": 2, "mode": "standard"})
logs = boto3.client("logs", config=_CONFIG)
ecs = boto3.client("ecs", config=_CONFIG)
sns = boto3.client("sns", config=_CONFIG)

# Sale en cada arranque en frío: dice con qué SDK corre la función (el del runtime).
log.info(
    "arranque",
    extra={"python": platform.python_version(), "boto3": boto3.__version__, "botocore": botocore.__version__},
)


def _settings():
    return {
        "environment": os.environ["ENVIRONMENT"],
        "topic": os.environ["ALERTS_TOPIC_ARN"],
        "cluster": os.environ["CLUSTER_NAME"],
        "services": json.loads(os.environ["SERVICES"]),
        "dashboard_url": os.environ["DASHBOARD_URL"],
        "runbooks_url": os.environ["RUNBOOKS_URL"],
        "region": os.environ.get("AWS_REGION") or os.environ.get("AWS_DEFAULT_REGION", "us-east-1"),
        "function": os.environ.get("AWS_LAMBDA_FUNCTION_NAME", "alertas"),
    }


# ── Formatos ──


def _number(value, decimals=1):
    """Con coma decimal, redondeado como se lee (no al par) y sin ceros de más: 91.25 -> '91,3' y
    100.0 -> '100'. Con decimals=2, 85.0390625 -> '85,04'."""
    if not math.isfinite(value):
        return str(value)
    try:
        rounded = Decimal(repr(float(value))).quantize(Decimal(10) ** -decimals, rounding=ROUND_HALF_UP)
    except InvalidOperation:  # tantas cifras que no entran en la precisión de Decimal
        return f"{value:.0f}"
    text = f"{rounded:f}".replace(".", ",")
    return text.rstrip("0").rstrip(",") if "," in text else text


def _value_text(value, threshold):
    """El valor con un decimal, o con más si así se vería igual al umbral sin serlo: un ALARM con
    85,04 % no puede decir "memoria al 85 % (umbral 85 %)"."""
    for decimals in (1, 2, 3):
        text = _number(value, decimals)
        if threshold is None or value == threshold or text != _number(threshold, decimals):
            break
    return text


def _when(moment):
    local = moment.astimezone(LOCAL_TZ)
    day = "" if local.date() == moment.date() else f"{local:%d/%m} "
    return f"{moment:%d/%m} a las {moment:%H:%M} UTC ({day}{local:%H:%M} en Uruguay)"


def _clean(text, limit):
    """Sin caracteres de control ni separadores de línea (pasan a espacios) y con un largo máximo.
    SNS pide un asunto sin saltos de línea ni caracteres de control: se sacan los C0 y los C1, y
    también U+2028 y U+2029, los separadores de línea y de párrafo de Unicode."""
    text = re.sub(r"[\x00-\x1f\x7f-\x9f\u2028\u2029]+", " ", str(text)).strip()
    return text if len(text) <= limit else text[: limit - 3].rstrip() + "..."


def _subject(text):
    text = _clean(text, SUBJECT_MAX)
    if len(text.encode()) <= SUBJECT_MAX:
        return text
    # Con acentos, 99 caracteres pueden pasar los 99 bytes: se corta por bytes, sin partir una letra.
    cut = text.encode()[: SUBJECT_MAX - 3].decode("utf-8", "ignore")
    return cut.rstrip() + "..."


def _epoch_ms(moment):
    """Milisegundos desde 1970, sin el redondeo de un float."""
    return (moment - EPOCH) // timedelta(milliseconds=1)


def _clip_bytes(text, limit):
    data = text.encode()
    if len(data) <= limit:
        return text, False
    return data[:limit].decode("utf-8", "ignore"), True


def _parse_time(*candidates):
    """El primer momento que se pueda leer: el StateChangeTime de la alarma o, si no, el Timestamp
    del evento de SNS. CloudWatch manda "2026-11-28T21:43:12.345+0000"."""
    for text in candidates:
        try:
            moment = datetime.fromisoformat(text)
        except (TypeError, ValueError):
            continue
        return moment if moment.tzinfo else moment.replace(tzinfo=timezone.utc)
    return datetime.now(timezone.utc)


_DATAPOINT = re.compile(r"\[(-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?) \(")


def latest_value(reason):
    """El dato más nuevo que vio la alarma: CloudWatch los lista en el motivo, del más nuevo al más
    viejo. None si no hay ninguno (por ejemplo, con set-alarm-state el motivo es texto libre)."""
    match = _DATAPOINT.search(reason or "")
    return float(match.group(1)) if match else None


def _threshold(trigger):
    try:
        return float(trigger["Threshold"])
    except (KeyError, TypeError, ValueError):
        return None  # por ejemplo, una alarma de detección de anomalías


def _dimensions(trigger):
    """Las dimensiones de la alarma, con una métrica o con una expresión. CloudWatch las manda con
    name y value en minúscula; la API y EventBridge, con mayúscula: se aceptan las dos."""
    dims = list(trigger.get("Dimensions") or [])
    for metric in trigger.get("Metrics") or []:
        if isinstance(metric, dict):
            dims += ((metric.get("MetricStat") or {}).get("Metric") or {}).get("Dimensions") or []
    found = {}
    for dim in dims:
        if isinstance(dim, dict):
            name = dim.get("name", dim.get("Name"))
            if name:
                found.setdefault(name, dim.get("value", dim.get("Value")))
    return found


def _metric_text(trigger):
    if trigger.get("MetricName"):
        raw = trigger.get("Statistic") or trigger.get("ExtendedStatistic") or ""
        stat = STATISTICS.get(str(raw).upper(), raw)
        return f"{trigger.get('Namespace')} {trigger['MetricName']} ({stat}, cada {trigger.get('Period')} s)"
    for metric in trigger.get("Metrics") or []:
        if isinstance(metric, dict) and metric.get("ReturnData"):
            return metric.get("Label") or metric.get("Expression") or metric.get("Id")
    return "sin dato"


def _kind(alarm_name):
    for suffix, kind in KINDS.items():
        if alarm_name.endswith(suffix):
            return kind
    return Kind(alarm_name, "valor {v} ({t})", "", None, False)


def _console(region):
    return f"https://{region}.console.aws.amazon.com/cloudwatch/home?region={region}"


def _component(text):  # encodeURIComponent de JavaScript
    return quote(text, safe="-_.!~*'()")


def _js_escape(text):  # escape() de JavaScript, como lo usa la consola en el fragmento (solo ASCII)
    keep = "@*_+-./"
    return "".join(c if c.isascii() and (c.isalnum() or c in keep) else f"%{ord(c):02X}" for c in text)


def _jsurl(text):
    """Un texto en jsurl, el formato del queryDetail de la consola: quedan las letras, los números
    y _.-, el $ pasa a ! y el resto, a *xx, o a **xxxx arriba de 0xFF (por unidad UTF-16, como en
    JavaScript). Así, un ~ ( ) ! * o ' de la consulta no se confunde con la sintaxis de jsurl."""
    data = text.encode("utf-16-be", "surrogatepass")
    out = []
    for i in range(0, len(data), 2):
        unit = int.from_bytes(data[i : i + 2], "big")
        char = chr(unit)
        if unit < 0x80 and (char.isalnum() or char in "_.-"):
            out.append(char)
        elif char == "$":
            out.append("!")
        else:
            out.append(f"*{unit:02x}" if unit < 0x100 else f"**{unit:04x}")
    return "'" + "".join(out)


def insights_url(region, groups, start, end, query=INSIGHTS_QUERY):
    """Link a Logs Insights con la consulta, los grupos y el rango absoluto ya cargados, en el
    formato que arma la consola: el detalle en jsurl, pasado por escape() y por
    encodeURIComponent, con $ en lugar de %."""
    iso = "%Y-%m-%dT%H:%M:%S.000Z"
    detail = (
        f"~(end~{_jsurl(end.strftime(iso))}~start~{_jsurl(start.strftime(iso))}"
        f"~timeType~{_jsurl('ABSOLUTE')}~tz~{_jsurl('UTC')}"
        f"~editorString~{_jsurl(query)}"
        f"~source~({''.join('~' + _jsurl(g) for g in groups)}))"
    )
    fragment = _component("?queryDetail=" + _js_escape(detail)).replace("%", "$")
    return f"{_console(region)}#logsV2:logs-insights{fragment}"


# ── Datos de los clientes fuera del aviso ──
#
# Los paths de carts y de checkout llevan el id del cliente (/carts/<id>/items, y /api/carts/<id>
# en ui). El aviso va por mail, así que se tapan: el segmento que sigue a carts/ o a checkout/, y
# los segmentos con forma de id (UUID, hexadecimal largo o un número de 6 dígitos o más). La query
# string se saca del path.

_CUSTOMER_SEGMENT = re.compile(r"(/(?:api/)?(?:carts|checkout)/)[^/\s?#:]+")
_ID_SEGMENT = re.compile(
    r"/(?:[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}|[0-9a-fA-F]{16,}|\d{6,})(?=[/\s?#:]|$)"
)


def redact(text):
    text = _CUSTOMER_SEGMENT.sub(r"\1:cliente", str(text))
    return _ID_SEGMENT.sub("/:id", text)


def _redact_path(path):
    return redact(re.split(r"[?#]", str(path), maxsplit=1)[0])


# ── Contexto: cada parte puede fallar sin frenar el aviso ──


def _error_name(exc):
    if isinstance(exc, ClientError):
        return exc.response.get("Error", {}).get("Code", "ClientError")
    return type(exc).__name__


_TRACEBACK = "Traceback (most recent call last):"


def _error_text(error):
    """El error de una línea de log. carts registra la excepción con la traza entera
    (formatException), y en 200 caracteres el principio de la traza no dice nada: se toma la
    excepción, que empieza en la primera línea sin sangría después del último frame."""
    text = str(error)
    if not text.startswith(_TRACEBACK):
        return text
    lines = text.splitlines()
    frames = [i for i, line in enumerate(lines) if line.startswith("  File ")]
    for number in range(frames[-1] + 1 if frames else 1, len(lines)):
        if lines[number] and not lines[number][0].isspace():
            return "\n".join(lines[number:]).strip()
    return text


def _log_line(event, service):
    moment = datetime.fromtimestamp(event["timestamp"] / 1000, timezone.utc)
    try:
        fields = json.loads(event["message"])
        if not isinstance(fields, dict):
            raise ValueError("no es un objeto JSON")
    except (TypeError, ValueError, RecursionError):  # RecursionError: un JSON demasiado anidado
        return moment, f"{moment:%H:%M:%S} {service} {_clean(redact(event.get('message', '')), MAX_LINE)}"
    who = fields.get("service") or service
    path = _redact_path(fields["path"]) if fields.get("path") else ""
    if fields.get("msg") == "request":
        what = " ".join(str(x) for x in (fields.get("method"), path) if x)
        text = f"{who} {what} -> {fields.get('status', '?')}"
    else:
        text = f"{who} {fields.get('msg', '')}" + (f" {path}" if path else "")
    if fields.get("error"):
        text += f": {_error_text(fields['error'])}"
    return moment, f"{moment:%H:%M:%S} {_clean(redact(text), MAX_LINE)}"


def _cut_problem(problem, newest_first, mine):
    """Sin startFromHead, la búsqueda va de los más viejos a los más nuevos: si se corta con errores
    ya leídos, esos pueden no ser los últimos de la ventana, y el aviso lo tiene que decir."""
    if not newest_first and mine:
        return f"{problem}: los errores pueden no ser los últimos"
    return problem


def recent_errors(groups, start, end, remaining_ms):
    """Los errores más nuevos de cada grupo, en la ventana. Devuelve las líneas, los problemas y si
    la búsqueda fue completa (si no, "ninguno" no quiere decir que no haya).

    FilterLogEvents trae los más nuevos primero con startFromHead=False, un parámetro que botocore
    conoce desde junio de 2026. El runtime de Lambda puede traer uno anterior, que lo rechaza: pasó
    en Dev el 2026-11-30. Ahí se repite sin él, los eventos llegan de los más viejos a los más
    nuevos, y de las páginas que se leen se guardan los últimos. Si la búsqueda se corta, esos pueden
    no ser los últimos de la ventana, y el problema lo dice."""
    found, problems, complete = [], [], True
    newest_first = True
    for service, group in groups.items():
        token, pages, mine = None, 0, []
        try:
            while True:
                if remaining_ms() < RESERVE_MS:
                    problems.append(_cut_problem(f"no quedó tiempo para leer {group}", newest_first, mine))
                    complete = False
                    break
                kwargs = {
                    "logGroupName": group,
                    "startTime": _epoch_ms(start),
                    "endTime": _epoch_ms(end),
                    "filterPattern": ERROR_PATTERN,
                    "limit": MAX_ERRORS if newest_first else OLDEST_FIRST_LIMIT,
                }
                if newest_first:
                    kwargs["startFromHead"] = False  # los más nuevos primero
                if token:
                    kwargs["nextToken"] = token
                try:
                    page = logs.filter_log_events(**kwargs)
                except ParamValidationError as exc:
                    if not newest_first or "startFromHead" not in str(exc):
                        raise
                    log.info("el SDK no conoce startFromHead: los logs se leen de los más viejos a los más nuevos")
                    newest_first, token, pages, mine = False, None, 0, []
                    continue
                events = page.get("events", [])
                if newest_first:
                    mine += events[: MAX_ERRORS - len(mine)]
                else:
                    mine = (mine + events)[-MAX_ERRORS:]
                pages += 1
                token = page.get("nextToken")
                if not token or (newest_first and len(mine) >= MAX_ERRORS):
                    break
                if pages >= MAX_PAGES:
                    cut = f"la búsqueda en {group} se cortó a las {MAX_PAGES} páginas"
                    problems.append(_cut_problem(cut, newest_first, mine))
                    complete = False
                    break
        except (BotoCoreError, ClientError) as exc:
            problems.append(f"no pude leer {group}: {_error_name(exc)}")
            complete = False
            log.warning("no se pudieron leer los logs", extra={"grupo": group, "detalle": str(exc)})
        found += [_log_line(e, service) for e in mine]
    found.sort(key=lambda item: item[0], reverse=True)
    return [line for _, line in found[:MAX_ERRORS]], problems, complete


def _short_tag(image):
    """ghcr.io/ignaciocomp/tero-ui:<SHA de 40> -> los primeros 7 caracteres del SHA."""
    last = image.split("@", 1)[0].rsplit("/", 1)[-1]
    tag = last.rsplit(":", 1)[1] if ":" in last else "sin tag"
    return tag[:7] if re.fullmatch(r"[0-9a-f]{40}", tag) else _clean(tag, 40)


def _since(moment, reference):
    minutes = int((reference - moment).total_seconds() // 60)
    if minutes < 0:
        return "después del cambio de estado"
    if minutes < 120:
        return f"hace {minutes} min"
    if minutes < 48 * 60:
        return f"hace {minutes // 60} h"
    return f"hace {minutes // (24 * 60)} días"


def ecs_state(cluster, services, changed_at, remaining_ms):
    """Tareas corriendo y deseadas, el último despliegue y el SHA de cada servicio: el tag de la
    imagen es el SHA del commit (ADR 0003)."""
    lines, problems = [], []
    try:
        response = ecs.describe_services(cluster=cluster, services=services)
    except (BotoCoreError, ClientError) as exc:
        log.warning("no se pudo leer ECS", extra={"detalle": str(exc)})
        return [], [f"no pude leer el estado de ECS: {_error_name(exc)}"]
    for failure in response.get("failures", []):
        problems.append(f"ECS no encontró {failure.get('arn')}: {failure.get('reason')}")
    rows = []
    for s in sorted(response.get("services", []), key=lambda s: s.get("serviceName", "")):
        primary = next((d for d in s.get("deployments", []) if d.get("status") == "PRIMARY"), {})
        rows.append((s, primary))

    images = {}  # servicio -> (SHA corto, familia:revisión)
    for s, primary in rows:
        definition_arn = primary.get("taskDefinition")
        if not definition_arn:
            continue
        if remaining_ms() < RESERVE_MS:
            problems.append("no quedó tiempo para leer las imágenes desplegadas")
            break
        try:
            definition = ecs.describe_task_definition(taskDefinition=definition_arn)["taskDefinition"]
            image = definition["containerDefinitions"][0]["image"]
            images[s["serviceName"]] = (_short_tag(image), f"{definition['family']}:{definition['revision']}")
        except (BotoCoreError, ClientError) as exc:
            problems.append(f"no pude leer la imagen de {s['serviceName']}: {_error_name(exc)}")
            log.warning("no se pudo leer la task definition", extra={"detalle": str(exc)})
        except (KeyError, IndexError):
            problems.append(f"la task definition de {s['serviceName']} no trae la imagen")

    shas = {sha for sha, _ in images.values()}
    if len(rows) == 1 and images:
        sha, revision = next(iter(images.values()))
        lines.append(f"SHA desplegado: {sha} ({revision})")
    elif len(shas) == 1:
        lines.append(f"SHA desplegado: {next(iter(shas))}, el mismo en los {len(images)} servicios")
    elif len(shas) > 1:
        # Pasa, por ejemplo, si el circuit breaker volvió atrás el despliegue de un solo servicio.
        lines.append("SHA desplegado: no es el mismo en todos los servicios (va en cada línea)")

    for s, primary in rows:
        name = s.get("serviceName", "?")
        running, desired = s.get("runningCount", 0), s.get("desiredCount", 0)
        line = f"{name}: {running} de {desired} tareas corriendo"
        if s.get("pendingCount"):
            line += f", {s['pendingCount']} arrancando"
        if len(shas) > 1 and name in images:
            line += f", SHA {images[name][0]} ({images[name][1]})"
        if primary.get("createdAt"):
            created = primary["createdAt"]
            line += f". Último despliegue: {created:%d/%m %H:%M} UTC ({_since(created, changed_at)})"
            if len(s.get("deployments", [])) > 1 or primary.get("rolloutState") == "IN_PROGRESS":
                line += ", todavía en curso"
            elif primary.get("rolloutState") == "FAILED":
                line += ", falló"
        events = s.get("events") or []
        if running < desired and events:
            line += f". Último evento: {_clean(events[0].get('message', ''), 150)}"
        lines.append(line)
    return lines, problems


def _stop_reason(task):
    container = next(
        (c for c in task.get("containers", []) if c.get("reason") or c.get("exitCode") not in (None, 0)),
        {},
    )
    reason = container.get("reason") or task.get("stoppedReason") or task.get("stopCode") or "sin motivo"
    exit_code = container.get("exitCode")
    return _clean(reason, 150) + (f" (exit {exit_code})" if exit_code is not None else "")


def stopped_tasks(cluster, service, start, end, remaining_ms):
    """Las tareas del servicio que ECS detuvo en la ventana, con el motivo: por ejemplo,
    OutOfMemoryError cuando la tarea llegó al límite de memoria. ECS las muestra durante una hora.
    Son dos llamadas, y antes de cada una se mira el tiempo. Devuelve las líneas y los problemas."""
    no_time = "no quedó tiempo para leer las tareas detenidas"
    try:
        if remaining_ms() < RESERVE_MS:
            return [], [no_time]
        listed = ecs.list_tasks(cluster=cluster, serviceName=service, desiredStatus="STOPPED")
        arns, more = listed.get("taskArns", []), bool(listed.get("nextToken"))
        tasks = []
        if arns:
            if remaining_ms() < RESERVE_MS:
                return [], [no_time]
            tasks = ecs.describe_tasks(cluster=cluster, tasks=arns[:100]).get("tasks", [])
    except (BotoCoreError, ClientError) as exc:
        log.warning("no se pudieron leer las tareas detenidas", extra={"detalle": str(exc)})
        return [], [f"no pude leer las tareas detenidas: {_error_name(exc)}"]
    recent = sorted(
        (t for t in tasks if t.get("stoppedAt") and start <= t["stoppedAt"] <= end),
        key=lambda t: t["stoppedAt"],
        reverse=True,
    )
    lines = [f"Tarea detenida a las {t['stoppedAt']:%H:%M:%S}: {_stop_reason(t)}" for t in recent[:MAX_STOPPED]]
    if more:
        # ListTasks devuelve hasta 100 por página, y acá no se pagina: "ninguna" podría ser falso.
        return lines, ["ECS tiene más de 100 tareas detenidas: se miraron las primeras 100"]
    return lines or [f"Ninguna tarea detenida entre las {start:%H:%M} y las {end:%H:%M} UTC."], []


# ── El aviso ──


def build_notice(alarm, cfg, remaining_ms, fallback_time=None):
    # CloudWatch limita el nombre a 255 caracteres, pero otro publicador puede mandar lo que sea.
    name = _clean(alarm["AlarmName"], 255)
    state = _clean(alarm["NewStateValue"], 255)
    old = _clean(alarm.get("OldStateValue") or "?", 255)
    reason = str(alarm.get("NewStateReason") or "")
    trigger = alarm.get("Trigger") if isinstance(alarm.get("Trigger"), dict) else {}
    changed_at = _parse_time(alarm.get("StateChangeTime"), fallback_time)
    service = _dimensions(trigger).get("ServiceName")
    kind = _kind(name)
    value = latest_value(reason)
    threshold = _threshold(trigger)
    runbook = re.search(r"Runbook: (\S+)", str(alarm.get("AlarmDescription") or ""))

    limit_text = f"umbral {_number(threshold)}{kind.unit}" if threshold is not None else "sin umbral"
    if value is None:
        detail = f"{kind.what} (sin valor, ver el motivo)"
    else:
        detail = kind.reading.format(v=_value_text(value, threshold) + kind.unit, t=limit_text)
    subject = _subject(f"[{state}] tero-{cfg['environment']} {service or kind.scope or name}: {detail}")

    services = [service] if service else sorted(cfg["services"])
    groups = {s: cfg["services"][s] for s in services if s in cfg["services"]}
    start, end = changed_at - WINDOW_BEFORE, changed_at + WINDOW_AFTER
    if value is None:
        reading = "sin dato"
    else:
        reading = f"{_value_text(value, threshold)}{kind.unit}, " + (
            f"con umbral de {_number(threshold)}{kind.unit}" if threshold is not None else "sin umbral"
        )
    body = [
        f"La alarma {name} pasó de {old} a {state} el {_when(changed_at)}.",
        "",
        f"Ambiente: {cfg['environment']}",
        f"Servicio: {service or ('todos (ALB público: la tienda y admin)' if kind.scope else 'sin dimensión ServiceName')}",
        f"Métrica:  {_metric_text(trigger)}",
        f"Valor:    {reading}",
        f"Motivo:   {_clean(reason, 400)}",
    ]
    problems = []

    # En ALARM, todo el contexto. Al volver a OK alcanza con el valor y los links, salvo en la de
    # memoria: un OK puede ser la tarea que ECS acaba de matar por falta de memoria (sin tarea no
    # hay dato, y sin dato la alarma vuelve a OK).
    with_ecs = state == "ALARM" or (state == "OK" and kind.stopped_tasks and service)
    if with_ecs:
        if remaining_ms() >= RESERVE_MS:
            lines, missing = ecs_state(cfg["cluster"], services, changed_at, remaining_ms)
        else:
            lines, missing = [], ["no quedó tiempo para leer el estado de ECS"]
        problems += missing
        if kind.stopped_tasks and service:
            stopped, missing = stopped_tasks(cfg["cluster"], service, start, end, remaining_ms)
            lines += stopped
            problems += missing
        if lines:
            body += ["", "ECS"] + [f"- {line}" for line in lines]

    if state == "ALARM" and groups:
        errors, missing, complete = recent_errors(groups, start, end, remaining_ms)
        problems += missing
        body += ["", f"Últimos errores en los logs (de {start:%H:%M} a {end:%H:%M} UTC)"]
        if errors:
            body += [f"- {line}" for line in errors]
        else:
            # Se buscan solo las líneas JSON con level error (ERROR_PATTERN): una traza en texto no
            # aparece nunca. Por eso dice qué se buscó, y no "ningún error".
            where = "en esa ventana" if complete else "en lo que se pudo leer"
            body.append(f"- Ninguna línea con level error {where}.")

    body += [
        "",
        f"Runbook:       {runbook.group(1) if runbook else cfg['runbooks_url']}",
        f"Dashboard:     {cfg['dashboard_url']}",
    ]
    if groups:
        body.append(f"Logs Insights: {insights_url(cfg['region'], list(groups.values()), start, end)}")
    body.append(f"Alarma:        {_console(cfg['region'])}#alarmsV2:alarm/{quote(name, safe='')}")
    if problems:
        body += ["", "Faltó contexto:"] + [f"- {p}" for p in problems]
    body += [
        "",
        "--",
        f"Aviso armado por la Lambda {cfg['function']}. Sus logs: /aws/lambda/{cfg['function']}",
    ]
    # Con un mensaje que no es de CloudWatch (una métrica o una dimensión enorme), el aviso podría
    # pasar lo que acepta SNS: se recorta como el reenvío.
    text, clipped = _clip_bytes("\n".join(body), FORWARD_MAX_BYTES)
    if clipped:
        text += f"\n\n[recortado: el aviso pasaba los {FORWARD_MAX_BYTES:,} bytes]".replace(",", ".")
    return subject, text, problems


def _parse_alarm(message):
    try:
        alarm = json.loads(message)
    except (TypeError, ValueError, RecursionError):  # RecursionError: un JSON demasiado anidado
        return None
    if not isinstance(alarm, dict):
        return None
    if not all(isinstance(alarm.get(k), str) and alarm.get(k) for k in ("AlarmName", "NewStateValue")):
        return None
    return alarm


def _publish(cfg, subject, body, **fields):
    sent = sns.publish(TopicArn=cfg["topic"], Subject=subject, Message=body)
    log.info("aviso enviado", extra={"asunto": subject, "message_id": sent["MessageId"], **fields})


def _handle(record, cfg, remaining_ms):
    sns_record = record.get("Sns") if isinstance(record, dict) else None
    if not isinstance(sns_record, dict):
        sns_record = {}
    if sns_record.get("TopicArn") == cfg["topic"]:
        # Alguien suscribió la función al tópico en el que publica. No se publica ni se levanta una
        # excepción: con on_failure apuntando a ese mismo tópico, una excepción armaría el loop.
        log.error("evento del tópico de avisos: no se publica", extra={"topico": cfg["topic"]})
        return
    message = sns_record.get("Message")
    if message is None or message == "":
        # Sin mensaje no hay nada que avisar: es un evento mal armado, como uno sin Records. Al
        # fallar, Lambda reintenta y manda el evento a on_failure, y suena la alarma de errores.
        raise ValueError("El registro no trae el mensaje de SNS (Sns.Message)")
    if not isinstance(message, str):  # un evento armado a mano: SNS siempre manda texto
        message = json.dumps(message, default=str, ensure_ascii=False)
    alarm = _parse_alarm(message)
    if alarm is None:
        log.warning("mensaje sin formato de alarma", extra={"mensaje": message[:2000]})
        text, clipped = _clip_bytes(message, FORWARD_MAX_BYTES)
        body = "Llegó al tópico de alarmas un mensaje que no es de una alarma. Va tal cual:\n\n" + text
        if clipped:
            body += f"\n\n[recortado: el mensaje pasaba los {FORWARD_MAX_BYTES:,} bytes]".replace(",", ".")
        _publish(cfg, _subject(f"[?] tero-{cfg['environment']}: aviso sin formato conocido"), body)
        return
    log.info(
        "alarma recibida",
        extra={
            "alarma": alarm["AlarmName"],
            "estado": alarm["NewStateValue"],
            "mensaje": message[:LOGGED_MESSAGE_MAX],
        },
    )
    subject, body, problems = build_notice(alarm, cfg, remaining_ms, sns_record.get("Timestamp"))
    _publish(
        cfg,
        subject,
        body,
        alarma=alarm["AlarmName"],
        estado=alarm["NewStateValue"],
        contexto_faltante=problems,
    )


def handler(event, context):
    _request["id"] = getattr(context, "aws_request_id", None)
    records = event.get("Records") if isinstance(event, dict) else None
    if not records:
        # No es un evento de SNS: un error de configuración. Al fallar, Lambda reintenta y manda el
        # evento al destino on_failure, y suena la alarma de errores de la función.
        raise ValueError("El evento no trae Records de SNS")
    cfg = _settings()
    remaining_ms = getattr(context, "get_remaining_time_in_millis", lambda: 30_000)
    for record in records:
        _handle(record, cfg, remaining_ms)
