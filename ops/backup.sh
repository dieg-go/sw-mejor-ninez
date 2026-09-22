#!/bin/sh
# backup.sh — respaldo completo (base de datos + archivos de /uploads).
#
# Uso:  ops.sh backup [--no-prune]
#
# Proceso, en orden y con validacion entre pasos:
#   1. lock + espera de PostgreSQL
#   2. conteos de referencia (antes del volcado: ver nota de concurrencia)
#   3. pg_dump --format=custom  -> db.dump
#   4. tar del volumen de uploads -> uploads.tar.gz
#   5. SHA256SUMS (solo si 3 y 4 validaron)
#   6. manifest.txt (revision de Alembic, conteos, tamanos, version de pg_dump)
#   7. retencion y puntero 'last'
#
# Nota de concurrencia: el respaldo NO detiene la aplicacion. Los conteos del
# manifiesto se toman antes del volcado, asi que una escritura concurrente deja
# el manifiesto *por debajo* de lo que contiene el dump. Es la direccion segura:
# `verify` trata "mas filas que el manifiesto" como aviso (escritura posterior al
# respaldo) y solo falla cuando hay *menos* filas, que si seria perdida de datos.
#
# Escritura atomica: los artefactos se escriben con sufijo .partial, se validan
# y recien entonces se renombran. Una corrida interrumpida (disco lleno, kill)
# deja un directorio SIN SHA256SUMS, y tanto verify como restore lo rechazan por
# eso mismo.
#
# El formato `custom` de pg_dump es comprimido y permite restaurar selectivamente
# con pg_restore; `--no-owner` y `--no-privileges` evitan que la restauracion
# dependa de los roles y permisos de la maquina de origen.

set -eu

. "$(dirname "$0")/lib.sh"

SIN_PURGA=0
while [ $# -gt 0 ]; do
    case "$1" in
        --no-prune) SIN_PURGA=1 ;;
        -h|--help)
            printf 'Uso: ops.sh backup [--no-prune]\n'
            exit 0
            ;;
        *) die "opcion desconocida: $1" ;;
    esac
    shift
done

validar_nombre_base "$PGDATABASE"

INICIO=$(date -u +%s)
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
RUN="$BACKUP_DIR/$STAMP"

mkdir -p "$BACKUP_DIR" || die "no se pudo crear $BACKUP_DIR"

# El lock es un directorio: `mkdir` es atomico. Un segundo proceso simultaneo
# (cron solapado) muere aqui con un mensaje claro en vez de pisar el respaldo.
bloquear "$BACKUP_DIR/.lock" "respaldo"

[ -e "$RUN" ] && die "ya existe un respaldo con el sello $STAMP en $RUN"
mkdir -p "$RUN" || die "no se pudo crear $RUN"

log "respaldando la base '$PGDATABASE' de ${PGHOST:-?}:${PGPORT:-?} en $RUN"

esperar_base

# ── 1. Conteos de referencia ─────────────────────────────────────────────────
CONTEOS="$RUN/.conteos"
: > "$CONTEOS"
TABLAS=$(psql -d "$PGDATABASE" -Atqc "select tablename from pg_tables where schemaname = 'public' order by tablename") \
    || die "no se pudieron listar las tablas de '$PGDATABASE'"
for t in $TABLAS; do
    n=$(psql -d "$PGDATABASE" -Atqc "select count(*) from \"$t\"") \
        || die "no se pudo contar las filas de la tabla $t"
    printf 'rows.%s=%s\n' "$t" "$n" >> "$CONTEOS"
done
N_TABLAS=$(printf '%s\n' "$TABLAS" | grep -c . || true)
log "tablas en public: $N_TABLAS"

# ── 2. Volcado de la base ────────────────────────────────────────────────────
log "ejecutando pg_dump --format=custom..."
pg_dump --format=custom --no-owner --no-privileges \
    --file="$RUN/db.dump.partial" "$PGDATABASE" \
    || die "pg_dump fallo; no se publica ningun respaldo"
pg_restore --list "$RUN/db.dump.partial" >/dev/null 2>&1 \
    || die "el volcado no es un archivo valido de pg_restore; no se publica"
mv "$RUN/db.dump.partial" "$RUN/db.dump"
DB_BYTES=$(wc -c < "$RUN/db.dump")
log "base respaldada: db.dump ($DB_BYTES bytes)"

# ── 3. Archivos de /uploads ──────────────────────────────────────────────────
# La base guarda *rutas* (/uploads/<uuid>.<ext>), no los archivos; sin el
# volumen, esas referencias quedan rotas. Ver backend/app/api/routes/upload.py.
[ -d "$UPLOADS_DIR" ] || die "no existe el directorio de uploads '$UPLOADS_DIR'.
       Si estas en el contenedor ops, el volumen 'uploads' no se monto: sin el,
       el respaldo quedaria sin los documentos adjuntos."
UPLOADS_NOMBRE=$(basename "$UPLOADS_DIR")
UPLOADS_PADRE=$(dirname "$UPLOADS_DIR")
UPLOADS_FILES=$(contar_archivos "$UPLOADS_DIR")
UPLOADS_BYTES=$(sumar_bytes "$UPLOADS_DIR")

if [ "$UPLOADS_FILES" -eq 0 ]; then
    aviso "el volumen de uploads ($UPLOADS_DIR) esta vacio: el respaldo no contendra documentos adjuntos"
fi

tar -czf "$RUN/uploads.tar.gz.partial" -C "$UPLOADS_PADRE" "$UPLOADS_NOMBRE" \
    || die "tar de uploads fallo; no se publica ningun respaldo"
tar -tzf "$RUN/uploads.tar.gz.partial" >/dev/null 2>&1 \
    || die "el paquete de uploads no es un tar.gz valido; no se publica"
mv "$RUN/uploads.tar.gz.partial" "$RUN/uploads.tar.gz"
log "uploads respaldados: uploads.tar.gz ($UPLOADS_FILES archivo(s), $UPLOADS_BYTES bytes)"

# ── 4. Sumas de verificacion ─────────────────────────────────────────────────
# Su presencia es lo que distingue un respaldo completo de una corrida cortada.
( cd "$RUN" && sha256sum db.dump uploads.tar.gz > SHA256SUMS.partial ) \
    || die "no se pudieron calcular las sumas SHA-256"
mv "$RUN/SHA256SUMS.partial" "$RUN/SHA256SUMS"

# ── 5. Manifiesto ────────────────────────────────────────────────────────────
# <ausente> cuando la base no tiene tabla alembic_version: ocurre con una base
# construida con `create_all` (la de la suite), no con una migrada. Se registra
# explicitamente en vez de dejar el campo vacio, para que el manifiesto diga algo.
ALEMBIC_VERSION=$(psql -d "$PGDATABASE" -Atqc 'select version_num from alembic_version' 2>/dev/null) \
    || ALEMBIC_VERSION=""
[ -n "$ALEMBIC_VERSION" ] || ALEMBIC_VERSION="<ausente>"

{
    printf 'backup_stamp=%s\n' "$STAMP"
    printf 'created_utc=%s\n' "$(ahora_utc)"
    printf 'host=%s\n' "$(hostname)"
    printf 'pg_dump_version=%s\n' "$(pg_dump --version)"
    printf 'db_name=%s\n' "$PGDATABASE"
    printf 'db_bytes=%s\n' "$DB_BYTES"
    printf 'alembic_version=%s\n' "$ALEMBIC_VERSION"
    printf 'tablas=%s\n' "$N_TABLAS"
    printf 'uploads_files=%s\n' "$UPLOADS_FILES"
    printf 'uploads_bytes=%s\n' "$UPLOADS_BYTES"
    printf 'uploads_root=%s\n' "$UPLOADS_NOMBRE"
    printf 'retention_days=%s\n' "${BACKUP_RETENTION_DAYS:-30}"
    cat "$CONTEOS"
} > "$RUN/manifest.txt.partial" || die "no se pudo escribir el manifiesto"
mv "$RUN/manifest.txt.partial" "$RUN/manifest.txt"
rm -f "$CONTEOS"

printf '%s\n' "$STAMP" > "$BACKUP_DIR/last.partial" || die "no se pudo escribir el puntero 'last'"
mv "$RUN/../last.partial" "$BACKUP_DIR/last"

# ── 6. Retencion ─────────────────────────────────────────────────────────────
if [ "$SIN_PURGA" -eq 0 ]; then
    RETENCION=${BACKUP_RETENTION_DAYS:-30}
    if [ "$RETENCION" -gt 0 ]; then
        BORRADOS=0
        for d in $(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name '20*T*Z' -mtime +"$RETENCION"); do
            [ "$d" = "$RUN" ] && continue
            log "retencion (${RETENCION} dias): borrando $(basename "$d")"
            rm -rf "$d"
            BORRADOS=$((BORRADOS + 1))
        done
        log "retencion: ${RETENCION} dias, ${BORRADOS} respaldo(s) eliminado(s)"
    else
        log "retencion desactivada (BACKUP_RETENTION_DAYS=$RETENCION): se conservan todos los respaldos"
    fi
else
    log "retencion omitida por --no-prune"
fi

DURACION=$(( $(date -u +%s) - INICIO ))
log "respaldo completo: $RUN (${DB_BYTES} bytes de base, ${UPLOADS_FILES} archivo(s) de uploads, ${DURACION}s)"
log "para restaurar:   ops.sh restore --from $STAMP --target-db <base-limpia>"
log "para verificar:   ops.sh verify --from $STAMP"
