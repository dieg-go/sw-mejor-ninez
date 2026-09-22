#!/bin/sh
# lib.sh — funciones compartidas por los scripts de ops/.
#
# POSIX sh a proposito: el contenedor que los ejecuta es `postgres:17-alpine`,
# cuya shell es busybox ash. Solo se usan utilidades presentes en esa imagen:
#   psql, pg_dump, pg_restore  (PostgreSQL 17)
#   tar, gzip, sha256sum, find, sed, awk, sort, tail, wc, mkdir, rm, stat  (busybox)
#
# Todos los valores tienen default y se sobreescriben por entorno, de modo que
# el mismo script sirve para el stack de desarrollo (./backups) y para el
# servidor de la institucion.
#
# Convenciones de idioma (ver TESTING.md): mensajes en espanol, sin acentos ni
# enie en el codigo ni en los identificadores.

# Guarda contra doble carga: ops.sh carga lib.sh y despues hace exec del
# subcomando, que la vuelve a cargar.
if [ -n "${OPS_LIB_CARGADA:-}" ]; then
    return 0
fi
OPS_LIB_CARGADA=1

# ── Configuracion (todo sobreescribible por entorno) ─────────────────────────
BACKUP_DIR="${BACKUP_DIR:-/backups}"
BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-30}"
BACKUP_MAX_AGE_HOURS="${BACKUP_MAX_AGE_HOURS:-36}"
UPLOADS_DIR="${UPLOADS_DIR:-/mnt/uploads}"
VERIFY_DB="${VERIFY_DB:-sw_mejor_ninez_verifytest}"
PGDATABASE="${PGDATABASE:-sw_mejor_ninez}"
OPS_LOG="$BACKUP_DIR/ops.log"
LOCK_PATH=""

# ── Salida ───────────────────────────────────────────────────────────────────

ahora_utc() {
    date -u +%Y-%m-%dT%H:%M:%SZ
}

# log <mensaje...> — a stdout y, best-effort, al archivo de bitacora.
# El archivo es best-effort a proposito: si BACKUP_DIR es de solo lectura,
# `status` y `verify` deben seguir informando por stdout.
log() {
    _linea="[$(ahora_utc)] $*"
    printf '%s\n' "$_linea"
    printf '%s\n' "$_linea" >> "$OPS_LOG" 2>/dev/null || true
}

# aviso <mensaje...> — condicion que no impide completar, pero debe quedar dicha.
aviso() {
    _linea="[$(ahora_utc)] AVISO: $*"
    printf '%s\n' "$_linea" >&2
    printf '%s\n' "$_linea" >> "$OPS_LOG" 2>/dev/null || true
}

# die <mensaje...> — termina con codigo 1 y deja el motivo en stderr y en la
# bitacora. Nada que falle debe terminar en silencio.
die() {
    _linea="[$(ahora_utc)] ERROR: $*"
    printf '%s\n' "$_linea" >&2
    printf '%s\n' "$_linea" >> "$OPS_LOG" 2>/dev/null || true
    exit 1
}

# ── Validaciones ─────────────────────────────────────────────────────────────

# validar_nombre_base <nombre> — el nombre se interpola en SQL (CREATE/DROP
# DATABASE no admiten parametros), asi que se restringe a un alfabeto seguro.
validar_nombre_base() {
    case "${1:-}" in
        '')
            die "nombre de base vacio"
            ;;
        *[!A-Za-z0-9_]*)
            die "nombre de base invalido: '$1' (solo letras, digitos y guion bajo)"
            ;;
    esac
}

# ── Base de datos ────────────────────────────────────────────────────────────

# esperar_base [segundos] — el healthcheck de Compose no aplica a un contenedor
# efimero lanzado con `compose run`, asi que la espera se hace aqui.
esperar_base() {
    _limite="${1:-60}"
    _intentos=0
    while [ "$_intentos" -lt "$_limite" ]; do
        if psql -d postgres -Atqc 'select 1' >/dev/null 2>&1; then
            log "PostgreSQL en ${PGHOST:-?}:${PGPORT:-?} responde"
            return 0
        fi
        _intentos=$((_intentos + 1))
        sleep 1
    done
    die "PostgreSQL en ${PGHOST:-?}:${PGPORT:-?} no respondio en ${_limite}s"
}

# ejecutar_sql <base|-> <sql> — imprime el resultado sin encabezado ni filas de
# relleno. Con `-` se conecta a la base de mantenimiento `postgres`
# (indispensable para DROP/CREATE DATABASE, que no corren en la base objetivo).
ejecutar_sql() {
    psql -d "$1" -Atqc "$2"
}

# ── Exclusion mutua ──────────────────────────────────────────────────────────

# bloquear <ruta-del-lock> <descripcion> — `mkdir` es atomico, asi que sirve de
# lock sin necesitar flock (ausente en busybox).
bloquear() {
    _lock="$1"
    _desc="$2"

    if mkdir "$_lock" 2>/dev/null; then
        printf 'pid=%s host=%s inicio=%s\n' "$$" "$(hostname)" "$(ahora_utc)" \
            > "$_lock/info" 2>/dev/null || true
        LOCK_PATH="$_lock"
        trap 'desbloquear' EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
        return 0
    fi

    _mtime=$(stat -c %Y "$_lock" 2>/dev/null || echo 0)
    _ahora=$(date -u +%s)
    _minutos=$(( (_ahora - _mtime) / 60 ))
    _info=$(cat "$_lock/info" 2>/dev/null || echo 'sin informacion')

    if [ "$_minutos" -gt 360 ]; then
        die "lock obsoleto de hace ${_minutos} min en $_lock ($_desc): $_info
       Ningun proceso legitimo tarda tanto: quedo de una corrida interrumpida.
       Para destrabar:  rm -rf $_lock"
    fi
    die "ya hay un proceso en curso ($_desc, iniciado hace ${_minutos} min): $_info
       Si el proceso murio sin liberar el lock:  rm -rf $_lock"
}

desbloquear() {
    if [ -n "${LOCK_PATH:-}" ]; then
        rm -rf "$LOCK_PATH"
        LOCK_PATH=""
    fi
}

# ── Localizacion de respaldos ────────────────────────────────────────────────

# Un directorio de respaldo se llama 20260920T031500Z (UTC, ordenable
# lexicograficamente = ordenable cronologicamente).
listar_respaldos() {
    for _d in "$BACKUP_DIR"/20*T*Z; do
        [ -d "$_d" ] || continue
        basename "$_d"
    done
}

# ultimo_stamp — lee el puntero $BACKUP_DIR/last (lo escribe backup.sh) y, si no
# sirve, cae al listado por nombre, que es cronologico.
ultimo_stamp() {
    if [ -f "$BACKUP_DIR/last" ]; then
        _s=$(tr -d ' \r\n' < "$BACKUP_DIR/last" 2>/dev/null || true)
        if [ -n "$_s" ] && [ -d "$BACKUP_DIR/$_s" ]; then
            printf '%s\n' "$_s"
            return 0
        fi
    fi
    _s=$(listar_respaldos | tail -1)
    [ -n "$_s" ] || return 1
    printf '%s\n' "$_s"
}

# resolver_respaldo <latest|stamp|ruta> — imprime la ruta absoluta.
resolver_respaldo() {
    _arg="${1:-latest}"

    if [ -d "$_arg" ]; then
        printf '%s\n' "$_arg"
        return 0
    fi

    case "$_arg" in
        latest|ultimo)
            _s=$(ultimo_stamp) || die "no hay ningun respaldo en $BACKUP_DIR"
            printf '%s\n' "$BACKUP_DIR/$_s"
            return 0
            ;;
    esac

    [ -d "$BACKUP_DIR/$_arg" ] || die "no existe el respaldo '$_arg' en $BACKUP_DIR"
    printf '%s\n' "$BACKUP_DIR/$_arg"
}

# verificar_sumas <run> — sin SHA256SUMS el respaldo se considera incompleto:
# backup.sh solo lo escribe cuando los dos artefactos ya pasaron su validacion,
# asi que su ausencia delata una corrida interrumpida o un disco lleno.
verificar_sumas() {
    _run="$1"
    [ -f "$_run/SHA256SUMS" ] || die "el respaldo $_run no tiene SHA256SUMS: corrida incompleta o interrumpida; no se verifica ni se restaura"
    ( cd "$_run" && sha256sum -c SHA256SUMS ) || die "las sumas SHA-256 de $_run no coinciden: el respaldo esta corrupto"
    log "sumas SHA-256 verificadas"
}

# ── Manifiesto ───────────────────────────────────────────────────────────────

# manifiesto_valor <manifest> <clave> — comparacion exacta (awk, no sed: las
# claves llevan puntos, p.ej. rows.NNA, y un . de regex casaria de mas).
manifiesto_valor() {
    awk -v k="$2" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' "$1"
}

# comparar_manifiesto <manifest> <base> — la base restaurada contra lo que el
# respaldo declaro tener. Devuelve 1 si hay perdida de datos (falta una tabla,
# o hay menos filas que en el respaldo); las filas de mas solo se avisan, porque
# significan escrituras posteriores al respaldo, no corrupcion.
comparar_manifiesto() {
    _man="$1"
    _db="$2"
    _errores=0
    _avisos=0
    _n_tablas=0

    # La revision de Alembic es el ancla de compatibilidad con el codigo. Pero no
    # toda base tiene la tabla: la suite de pruebas construye el esquema con
    # `create_all` (ver TESTING.md), asi que `alembic_version` no existe y el
    # manifiesto registra <ausente>. Que falte en los DOS lados es consistente y
    # no un fallo; lo que si es un fallo es que el respaldo traiga una revision y
    # la restauracion no, porque ahi se perdio algo. Por eso se normaliza la
    # ausencia en ambos lados antes de comparar.
    _esperado_av=$(manifiesto_valor "$_man" alembic_version)
    case "$_esperado_av" in
        '' | '<ausente>' | '<desconocida>') _esperado_av="" ;;
    esac
    _obtenido_av=$(psql -d "$_db" -Atqc 'select version_num from alembic_version' 2>/dev/null || true)

    if [ -z "$_esperado_av" ] && [ -z "$_obtenido_av" ]; then
        log "la base no tiene tabla alembic_version (se construyo sin migraciones); consistente en ambos lados"
    elif [ "$_esperado_av" != "$_obtenido_av" ]; then
        log "ERROR: alembic_version restaurada '${_obtenido_av:-<ausente>}' != manifiesto '${_esperado_av:-<ausente>}'"
        _errores=$((_errores + 1))
    fi

    _tablas=$(awk -F= '/^rows\./ { sub(/^rows\./, "", $1); print $1 }' "$_man")
    for _t in $_tablas; do
        _n_tablas=$((_n_tablas + 1))
        _esperado=$(manifiesto_valor "$_man" "rows.$_t")
        if [ -z "$_esperado" ]; then
            log "ERROR: el manifiesto no declara rows.$_t"
            _errores=$((_errores + 1))
            continue
        fi

        _existe=$(psql -d "$_db" -Atqc "select to_regclass('public.\"$_t\"') is not null" 2>/dev/null || true)
        if [ "$_existe" != "t" ]; then
            log "ERROR: falta la tabla $_t en la base restaurada"
            _errores=$((_errores + 1))
            continue
        fi

        _real=$(psql -d "$_db" -Atqc "select count(*) from \"$_t\"")
        if [ "$_real" -lt "$_esperado" ]; then
            log "ERROR: $_t tiene $_real fila(s); el respaldo tenia $_esperado (perdida de datos)"
            _errores=$((_errores + 1))
        elif [ "$_real" -gt "$_esperado" ]; then
            log "AVISO: $_t tiene $_real fila(s); el respaldo tenia $_esperado (escrituras posteriores al respaldo)"
            _avisos=$((_avisos + 1))
        fi
    done

    if [ "$_n_tablas" -eq 0 ]; then
        log "ERROR: el manifiesto no tiene ninguna linea rows.* ; no hay nada que comparar"
        _errores=$((_errores + 1))
    fi

    if [ "$_errores" -gt 0 ]; then
        log "comparacion contra el manifiesto: $_errores error(es), $_avisos aviso(s)"
        return 1
    fi
    log "comparacion contra el manifiesto: OK ($_n_tablas tablas, $_avisos aviso(s))"
    return 0
}

# ── Uploads ──────────────────────────────────────────────────────────────────

# Los nombres de archivo los genera upload.py como uuid4().hex + extension
# (backend/app/api/routes/upload.py), es decir sin espacios ni saltos de linea.
# Eso es lo que permite recorrerlos con un `for` simple sin -print0.

contar_archivos() {
    find "$1" -type f 2>/dev/null | wc -l | tr -d ' '
}

sumar_bytes() {
    _total=0
    for _f in $(find "$1" -type f 2>/dev/null); do
        _sz=$(wc -c < "$_f")
        _total=$((_total + _sz))
    done
    printf '%s\n' "$_total"
}

# extraer_uploads <paquete.tar.gz> <destino> — copia el CONTENIDO del paquete
# dentro de <destino>.
#
# El paquete guarda una raiz con el nombre del volumen de origen (`uploads/`).
# La tentacion es extraerlo en dirname(destino), y funciona... solo mientras el
# nombre del volumen de origen coincida con el de destino. Es decir: funciona en
# el caso exacto en que el error no se nota, hasta que alguien apunta UPLOADS_DIR
# a un directorio con otro nombre y la restauracion escribe los archivos donde la
# aplicacion no los busca. Por eso se extrae a un temporal y se copia el
# contenido de la raiz a destino: el nombre del volumen deja de importar.
extraer_uploads() {
    _pkg="$1"
    _destino="$2"

    _tmp=$(mktemp -d) || die "no se pudo crear un directorio temporal para extraer los uploads"

    if ! tar -xzf "$_pkg" -C "$_tmp"; then
        rm -rf "$_tmp"
        die "no se pudo extraer $_pkg"
    fi

    _raices=$(find "$_tmp" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
    _raiz=$(find "$_tmp" -mindepth 1 -maxdepth 1 | head -1)
    if [ -z "$_raiz" ] || [ ! -d "$_raiz" ]; then
        rm -rf "$_tmp"
        die "el paquete $_pkg no contiene un directorio raiz"
    fi
    if [ "$_raices" -gt 1 ]; then
        aviso "el paquete $_pkg trae $_raices directorios raiz; se restaura el contenido de $(basename "$_raiz")"
    fi

    mkdir -p "$_destino" || { rm -rf "$_tmp"; die "no se pudo crear $_destino"; }
    cp -a "$_raiz/." "$_destino/" || { rm -rf "$_tmp"; die "no se pudo copiar los uploads a $_destino"; }
    rm -rf "$_tmp"
}
