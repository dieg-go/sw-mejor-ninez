#!/bin/sh
# restore.sh — restauracion de un respaldo sobre una base LIMPIA.
#
# Uso:
#   ops.sh restore --target-db <base> [--from latest|<sello>|<ruta>]
#                  [--with-uploads] [--confirm DESTRUIR:<base>]
#
# Por que sobre una base limpia: es el unico camino que el proyecto puede
# afirmar como verificado (AGENTS.md). Restaurar *encima* de una base con datos
# produce errores de objetos duplicados y deja un estado mixto; por eso el script
# hace DROP DATABASE ... WITH (FORCE) + CREATE DATABASE y luego pg_restore.
#
# Guardas:
#   - El nombre de la base destino se valida contra un alfabeto seguro, porque
#     CREATE/DROP DATABASE no admiten parametros y se interpolan en SQL.
#   - Una base cuyo nombre termina en _verifytest se considera desechable y no
#     exige confirmacion (es la misma guarda que usa backend/tests/conftest.py
#     antes de borrar nada). Cualquier otro nombre exige:
#         --confirm DESTRUIR:<nombre-de-la-base>
#     asi que destruir la base de produccion exige escribir su nombre dos veces,
#     de forma deliberada.
#   - Las sumas SHA-256 se comprueban antes de tocar la base.
#
# La restauracion de uploads es ADITIVA: extrae el paquete encima del volumen
# pero no borra archivos que no esten en el paquete. En un servidor nuevo (o con
# el volumen vacio) el resultado es exactamente el del respaldo; sobre un volumen
# con archivos de mas, esos archivos de mas permanecen (y se avisa).

set -eu

. "$(dirname "$0")/lib.sh"

ORIGEN="latest"
DESTINO=""
CON_UPLOADS=0
CONFIRMA=""

while [ $# -gt 0 ]; do
    case "$1" in
        --from)
            [ $# -ge 2 ] || die "--from necesita un valor"
            ORIGEN="$2"
            shift
            ;;
        --target-db|--target)
            [ $# -ge 2 ] || die "--target-db necesita un valor"
            DESTINO="$2"
            shift
            ;;
        --with-uploads) CON_UPLOADS=1 ;;
        --confirm)
            [ $# -ge 2 ] || die "--confirm necesita un valor"
            CONFIRMA="$2"
            shift
            ;;
        -h|--help)
            printf 'Uso: ops.sh restore --target-db <base> [--from latest|<sello>|<ruta>] [--with-uploads] [--confirm DESTRUIR:<base>]\n'
            exit 0
            ;;
        *) die "opcion desconocida: $1" ;;
    esac
    shift
done

[ -n "$DESTINO" ] || die "falta --target-db <base>.
       La restauracion se hace siempre sobre una base limpia distinta de la de
       desarrollo, para poder verificarla antes de conmutar la aplicacion."

validar_nombre_base "$DESTINO"

case "$DESTINO" in
    *_verifytest)
        log "base destino '$DESTINO' es de verificacion: no se exige confirmacion"
        ;;
    *)
        [ "$CONFIRMA" = "DESTRUIR:$DESTINO" ] || die "la base destino '$DESTINO' NO parece desechable.
       Esta operacion borra y recrea esa base por completo.
       Si es lo que quieres, repite con:  --confirm DESTRUIR:$DESTINO"
        ;;
esac

RUN=$(resolver_respaldo "$ORIGEN")
log "restaurando el respaldo $RUN"
verificar_sumas "$RUN"

esperar_base

if [ "$DESTINO" = "$PGDATABASE" ]; then
    aviso "estas restaurando sobre la misma base configurada en \$PGDATABASE ($PGDATABASE)."
    aviso "Si la aplicacion esta corriendo contra ella, detenla antes de continuar."
fi

# ── Base limpia ──────────────────────────────────────────────────────────────
log "borrando y recreando la base '$DESTINO'..."
psql -d postgres -qc "DROP DATABASE IF EXISTS \"$DESTINO\" WITH (FORCE)" \
    || die "no se pudo borrar la base '$DESTINO'"
psql -d postgres -qc "CREATE DATABASE \"$DESTINO\"" \
    || die "no se pudo crear la base '$DESTINO'"

# ── Contenido ────────────────────────────────────────────────────────────────
log "ejecutando pg_restore (--exit-on-error)..."
pg_restore --no-owner --no-privileges --exit-on-error \
    --dbname="$DESTINO" "$RUN/db.dump" \
    || die "pg_restore fallo; la base '$DESTINO' quedo en estado incompleto.
       Revisala o borrala, y no la pongas en servicio."

if comparar_manifiesto "$RUN/manifest.txt" "$DESTINO"; then
    log "restauracion de la base: OK"
else
    die "la base '$DESTINO' no coincide con el manifiesto del respaldo (ver los ERROR de arriba).
       NO la pongas en servicio."
fi

# ── Uploads ──────────────────────────────────────────────────────────────────
if [ "$CON_UPLOADS" -eq 1 ]; then
    _antes=$(contar_archivos "$UPLOADS_DIR")
    log "extrayendo uploads en $UPLOADS_DIR (aditivo: no se borra nada)..."
    extraer_uploads "$RUN/uploads.tar.gz" "$UPLOADS_DIR"
    _despues=$(contar_archivos "$UPLOADS_DIR")

    _esperado=$(manifiesto_valor "$RUN/manifest.txt" uploads_files)
    log "uploads: $_antes archivo(s) antes, $_despues despues; el respaldo tenia ${_esperado:-?}"
    if [ -n "$_esperado" ] && [ "$_despues" -lt "$_esperado" ]; then
        die "hay menos archivos de uploads ($_despues) que en el respaldo ($_esperado)"
    fi
    if [ -n "$_esperado" ] && [ "$_despues" -gt "$_esperado" ]; then
        aviso "hay mas archivos de uploads que en el respaldo: la restauracion es aditiva y no borra archivos ajenos al paquete"
    fi
else
    aviso "no se restauraron los uploads (--with-uploads). La base referencia /uploads/<uuid>, asi que los documentos adjuntos quedaran rotos hasta restaurarlos."
fi

# ── Resumen ──────────────────────────────────────────────────────────────────
NNA=$(psql -d "$DESTINO" -Atqc 'select count(*) from "NNA"' 2>/dev/null || echo '?')
CASOS=$(psql -d "$DESTINO" -Atqc 'select count(*) from "Caso"' 2>/dev/null || echo '?')
AV=$(psql -d "$DESTINO" -Atqc 'select version_num from alembic_version' 2>/dev/null || echo '?')

log "restauracion completa en '$DESTINO': NNA=$NNA Caso=$CASOS alembic_version=$AV"
log "siguientes pasos sugeridos:"
log "  1) comprobar el esquema:   DB_NAME=$DESTINO python -m alembic check"
log "  2) comprobar la app:       arrancar el backend con DB_NAME=$DESTINO y hacer login"
log "  3) conmutar a produccion:  detener backend/frontend, restaurar sobre la base real y volver a levantar"
