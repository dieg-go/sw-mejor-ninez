#!/bin/sh
# verify.sh — verificacion de un respaldo: restauracion real sobre una base
# scratch y comparacion contra el manifiesto.
#
# Uso:
#   ops.sh verify [--from latest|<sello>|<ruta>] [--skip-uploads] [--keep-db]
#
# Es el paso que AGENTS.md exige para el roadmap de respaldos: "verificar la
# restauracion con una restauracion real, no confiando en la cadena de
# migraciones". Comprueba, en este orden:
#
#   1. Que existan las sumas y que los artefactos coincidan (SHA-256).
#   2. Que el dump sea legible por pg_restore.
#   3. Que la base scratch se llame *_verifytest (guarda antes de borrar nada;
#      la misma que usa backend/tests/conftest.py).
#   4. Que pg_restore termine sin errores sobre una base recien creada.
#   5. Que la base restaurada coincida con el manifiesto: revision de Alembic,
#      tablas presentes y conteos de filas. Falla si hay MENOS filas (perdida de
#      datos); avisa si hay mas (escrituras posteriores al respaldo).
#   6. Que los uploads del paquete sean extraibles y cuadren en cantidad y bytes
#      con el manifiesto.
#
# Este script NO toca la base de desarrollo: la restauracion va a $VERIFY_DB.
# Termina con codigo 0 solo si todo lo anterior pasa.

set -eu

. "$(dirname "$0")/lib.sh"

ORIGEN="latest"
CON_UPLOADS=1
MANTENER_DB=0

while [ $# -gt 0 ]; do
    case "$1" in
        --from)
            [ $# -ge 2 ] || die "--from necesita un valor"
            ORIGEN="$2"
            shift
            ;;
        --skip-uploads) CON_UPLOADS=0 ;;
        --keep-db) MANTENER_DB=1 ;;
        -h|--help)
            printf 'Uso: ops.sh verify [--from latest|<sello>|<ruta>] [--skip-uploads] [--keep-db]\n'
            exit 0
            ;;
        *) die "opcion desconocida: $1" ;;
    esac
    shift
done

# La guarda se evalua ANTES de cualquier DROP: si el nombre no termina en
# _verifytest, este script no borra nada. Igual que conftest.py.
case "$VERIFY_DB" in
    *_verifytest) ;;
    *) die "VERIFY_DB='$VERIFY_DB' no termina en '_verifytest'.
       Este script borra y recrea esa base; se exige el sufijo para que un error
       de configuracion no pueda destruir una base con datos reales." ;;
esac

RUN=$(resolver_respaldo "$ORIGEN")
log "verificando el respaldo $RUN"

FALLOS=0
ERRORES=""

# anotar_fallo <descripcion> — acumula el fallo y sigue, para poder informar
# TODOS los problemas de una corrida y no solo el primero. La limpieza final
# (bases scratch, temporales) tiene que ocurrir incluso cuando algo falla.
anotar_fallo() {
    FALLOS=$((FALLOS + 1))
    ERRORES="$ERRORES
  - $1"
    log "FALLO: $1"
}

# ── 1. Integridad de los artefactos ──────────────────────────────────────────
# verificar_sumas llama a die() (que aborta sin limpiar) si el respaldo esta
# incompleto. Aqui se quiere distinguir "respaldo invalido" de "restauracion
# incorrecta", asi que se replica la comprobacion sin abortar.
if [ ! -f "$RUN/SHA256SUMS" ]; then
    log "RESULTADO: FALLO"
    die "el respaldo $RUN no tiene SHA256SUMS: corrida incompleta o interrumpida.
       No hay nada que verificar: un respaldo sin sumas no es un respaldo."
fi
if ( cd "$RUN" && sha256sum -c SHA256SUMS ); then
    log "sumas SHA-256: OK"
else
    anotar_fallo "las sumas SHA-256 no coinciden: los artefactos estan corruptos o fueron alterados"
fi

# ── 2. Legibilidad del dump ──────────────────────────────────────────────────
if pg_restore --list "$RUN/db.dump" >/dev/null 2>&1; then
    log "el dump es legible por pg_restore: OK"
else
    anotar_fallo "pg_restore no puede leer el volcado $RUN/db.dump"
fi

# ── 3. Restauracion sobre una base limpia ────────────────────────────────────
esperar_base

# La base scratch se borra al salir pase lo que pase: exito, fallo o Ctrl-C.
# Sin esto, un `die` a mitad de camino dejaria una base de verificacion colgada.
_borrar_verify_db() {
    psql -d postgres -qc "DROP DATABASE IF EXISTS \"$VERIFY_DB\" WITH (FORCE)" >/dev/null 2>&1 || true
}

if [ "$MANTENER_DB" -eq 0 ]; then
    trap '_borrar_verify_db' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
fi

if [ "$FALLOS" -eq 0 ]; then
    log "recreando la base scratch '$VERIFY_DB'..."
    _borrar_verify_db
    if psql -d postgres -qc "CREATE DATABASE \"$VERIFY_DB\"" >/dev/null; then
        log "restaurando el respaldo en '$VERIFY_DB'..."
        if pg_restore --no-owner --no-privileges --exit-on-error \
            --dbname="$VERIFY_DB" "$RUN/db.dump" >/dev/null 2>&1; then
            log "pg_restore termino sin errores: OK"
        else
            anotar_fallo "pg_restore fallo sobre una base recien creada (la base $VERIFY_DB quedo incompleta)"
        fi
    else
        anotar_fallo "no se pudo crear la base scratch '$VERIFY_DB'"
    fi
fi

# ── 4. Contenido restaurado contra el manifiesto ─────────────────────────────
if [ "$FALLOS" -eq 0 ]; then
    if ! comparar_manifiesto "$RUN/manifest.txt" "$VERIFY_DB"; then
        anotar_fallo "el contenido restaurado no coincide con el manifiesto (ver los ERROR de arriba)"
    elif psql -d "$VERIFY_DB" -Atqc 'select 1' >/dev/null 2>&1; then
        log "conteos por tabla, tablas presentes y alembic_version: OK"
    else
        anotar_fallo "no se puede consultar la base restaurada '$VERIFY_DB'"
    fi
fi

# ── 5. Uploads ───────────────────────────────────────────────────────────────
if [ "$CON_UPLOADS" -eq 1 ] && [ "$FALLOS" -eq 0 ]; then
    _esperados=$(manifiesto_valor "$RUN/manifest.txt" uploads_files)
    _bytes_esperados=$(manifiesto_valor "$RUN/manifest.txt" uploads_bytes)
    _raiz=$(manifiesto_valor "$RUN/manifest.txt" uploads_root)
    [ -n "$_raiz" ] || _raiz=$(basename "$UPLOADS_DIR")

    TMP_UPLOADS=$(mktemp -d)
    if tar -xzf "$RUN/uploads.tar.gz" -C "$TMP_UPLOADS" 2>/dev/null; then
        _dir="$TMP_UPLOADS/$_raiz"
        if [ -d "$_dir" ]; then
            _n=$(contar_archivos "$_dir")
            _b=$(sumar_bytes "$_dir")
            if [ -n "$_esperados" ] && [ "$_n" -ne "$_esperados" ]; then
                anotar_fallo "el paquete de uploads trae $_n archivo(s); el manifiesto declara $_esperados"
            elif [ -n "$_bytes_esperados" ] && [ "$_b" -ne "$_bytes_esperados" ]; then
                anotar_fallo "el paquete de uploads suma $_b bytes; el manifiesto declara $_bytes_esperados"
            else
                log "uploads: $_n archivo(s) y $_b bytes, coinciden con el manifiesto: OK"
            fi
        else
            anotar_fallo "el paquete de uploads no contiene el directorio '$_raiz'"
        fi
    else
        anotar_fallo "no se pudo extraer $RUN/uploads.tar.gz"
    fi
    rm -rf "$TMP_UPLOADS"
fi

# ── 6. Limpieza ──────────────────────────────────────────────────────────────
if [ "$MANTENER_DB" -eq 0 ]; then
    _borrar_verify_db
    log "base scratch '$VERIFY_DB' eliminada"
else
    aviso "se conserva la base scratch '$VERIFY_DB' (--keep-db); borrala cuando termines:
       psql -d postgres -c 'DROP DATABASE IF EXISTS \"$VERIFY_DB\" WITH (FORCE)'"
fi

if [ "$FALLOS" -gt 0 ]; then
    log "RESULTADO: FALLO ($FALLOS comprobacion(es)):$ERRORES"
    exit 1
fi

log "RESULTADO: OK — el respaldo $RUN se restaura y su contenido cuadra con el manifiesto"
