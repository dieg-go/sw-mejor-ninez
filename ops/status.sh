#!/bin/sh
# status.sh — estado del respaldo: cual es el ultimo, que antiguedad tiene y si
# esta completo.
#
# Uso:  ops.sh status
#
# CODIGO DE SALIDA: 0 si hay un respaldo reciente y completo; 1 si no hay
# respaldos, si el ultimo supera BACKUP_MAX_AGE_HOURS o si le faltan las sumas
# (corrida interrumpida).
#
# El codigo de salida es el punto de este script. Un respaldo programado que deja
# de correr no avisa por si solo: el cron falla en silencio y nadie lo nota hasta
# que hay que restaurar. Con `status` eso se convierte en algo observable —una
# tarea programada que revisa el codigo de salida, un chequeo manual, o el
# monitoreo que se agregue mas adelante.
#
# No recalcula las sumas SHA-256 (seria leer el respaldo completo cada vez):
# comprueba que existan, que es lo que delata una corrida interrumpida, e indica
# `ops.sh verify` para la comprobacion real de que el respaldo se restaura.

set -eu

. "$(dirname "$0")/lib.sh"

campo() {
    printf '%-22s %s\n' "$1" "$2"
}

if [ ! -d "$BACKUP_DIR" ]; then
    log "ERROR: no existe el directorio de respaldos '$BACKUP_DIR'"
    log "RESULTADO: FALLO — esta instalacion no tiene ningun respaldo"
    exit 1
fi

CANTIDAD=$(listar_respaldos | grep -c . || true)
if [ "$CANTIDAD" -eq 0 ]; then
    log "ERROR: no hay ningun respaldo en $BACKUP_DIR"
    log "RESULTADO: FALLO — esta instalacion no tiene ningun respaldo"
    exit 1
fi

STAMP=$(ultimo_stamp)
RUN="$BACKUP_DIR/$STAMP"
MANIFEST="$RUN/manifest.txt"

# Antiguedad por mtime del directorio: es lo mismo que usa la retencion, asi que
# `status` informa exactamente la magnitud con la que se purga.
_mtime=$(stat -c %Y "$RUN")
_ahora=$(date -u +%s)
_seg=$((_ahora - _mtime))
_horas=$(awk -v s="$_seg" 'BEGIN { printf "%.1f", s / 3600 }')
_limite=$((BACKUP_MAX_AGE_HOURS * 3600))

echo ""
campo "ultimo respaldo:" "$STAMP"
campo "directorio:" "$RUN"
campo "antiguedad:" "${_horas} h (umbral: ${BACKUP_MAX_AGE_HOURS} h)"

PROBLEMAS=0

if [ -f "$MANIFEST" ]; then
    campo "creado (UTC):" "$(manifiesto_valor "$MANIFEST" created_utc)"
    campo "esquema (alembic):" "$(manifiesto_valor "$MANIFEST" alembic_version)"
    campo "tablas:" "$(manifiesto_valor "$MANIFEST" tablas)"
    campo "servidor de origen:" "$(manifiesto_valor "$MANIFEST" host)"
    campo "pg_dump:" "$(manifiesto_valor "$MANIFEST" pg_dump_version)"
else
    campo "manifiesto:" "AUSENTE (respaldo incompleto)"
    PROBLEMAS=$((PROBLEMAS + 1))
fi

for _art in db.dump uploads.tar.gz; do
    if [ -f "$RUN/$_art" ]; then
        campo "$_art:" "$(wc -c < "$RUN/$_art") bytes"
    else
        campo "$_art:" "AUSENTE (respaldo incompleto)"
        PROBLEMAS=$((PROBLEMAS + 1))
    fi
done

if [ -f "$RUN/SHA256SUMS" ]; then
    campo "integridad:" "SHA256SUMS presente"
    campo "" "(comprobacion real: ops.sh verify)"
else
    campo "integridad:" "SIN SUMAS — corrida interrumpida o disco lleno"
    PROBLEMAS=$((PROBLEMAS + 1))
fi

MAS_ANTIGUO=$(listar_respaldos | head -1)
campo "respaldos guardados:" "$CANTIDAD (mas antiguo: $MAS_ANTIGUO)"
campo "retencion:" "${BACKUP_RETENTION_DAYS} dias"

echo ""

if [ "$PROBLEMAS" -gt 0 ]; then
    aviso "el ultimo respaldo '$STAMP' esta incompleto ($PROBLEMAS artefacto(s) faltante(s))"
    log "RESULTADO: FALLO — el ultimo respaldo no sirve; revisa $OPS_LOG y vuelve a respaldar"
    exit 1
fi

if [ "$_seg" -gt "$_limite" ]; then
    log "RESULTADO: FALLO — el ultimo respaldo tiene ${_horas} h y supera el umbral de ${BACKUP_MAX_AGE_HOURS} h"
    log "  El respaldo programado no esta corriendo. Revisa el cron / la tarea programada."
    exit 1
fi

log "RESULTADO: OK — ultimo respaldo hace ${_horas} h (umbral ${BACKUP_MAX_AGE_HOURS} h)"
exit 0
