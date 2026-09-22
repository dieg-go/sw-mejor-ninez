#!/bin/sh
# ops.sh — despachador de las operaciones de respaldo y restauracion.
#
# Uso:
#   ops.sh backup  [--no-prune]
#   ops.sh restore --target-db <base> [--from ...] [--with-uploads] [--confirm ...]
#   ops.sh verify  [--from ...] [--skip-uploads] [--keep-db]
#   ops.sh status
#   ops.sh drill   [--skip-uploads]
#
# Corre dentro de un contenedor efimero de la imagen de PostgreSQL 17, que es la
# unica que garantiza que pg_dump/pg_restore sean de la misma version mayor que
# el servidor (pg_dump rechaza volcar un servidor mas nuevo que el cliente). Por
# eso el servicio `ops` de docker-compose.yml y el servicio `db` comparten la
# misma ancla de imagen: no pueden desincronizarse por descuido.
#
#   docker compose run --rm ops backup
#   docker compose run --rm ops status
#   docker compose run --rm ops verify
#
# `drill` es el respaldo completo seguido de su verificacion, y es el comando que
# responde la unica pregunta que importa: ¿este respaldo se puede restaurar?
# Lo usa el servicio `backup-tests` (perfil `test`), que corre contra la base que
# deja la suite de pytest.

set -eu

DIR=$(dirname "$0")
. "$DIR/lib.sh"

uso() {
    cat <<'FIN'
Uso: ops.sh <comando> [opciones]

Comandos:
  backup    Respalda la base de datos y los archivos de /uploads.
            Opciones: --no-prune
  restore   Restaura un respaldo sobre una base LIMPIA (la borra y la recrea).
            Opciones: --target-db <base>  (obligatorio)
                      --from latest|<sello>|<ruta>   (por defecto: latest)
                      --with-uploads
                      --confirm DESTRUIR:<base>      (salvo bases *_verifytest)
  verify    Restaura el respaldo en una base scratch y lo compara con su
            manifiesto. Es la comprobacion de que el respaldo sirve.
            Opciones: --from latest|<sello>|<ruta>, --skip-uploads, --keep-db
  status    Ultimo respaldo, antiguedad y estado. Sale con codigo 1 si no hay
            respaldos o si el ultimo supera BACKUP_MAX_AGE_HOURS.
  drill     backup + verify en una sola corrida.

Variables de entorno: BACKUP_DIR, BACKUP_RETENTION_DAYS, BACKUP_MAX_AGE_HOURS,
UPLOADS_DIR, VERIFY_DB, PGHOST, PGPORT, PGUSER, PGPASSWORD, PGDATABASE.
Ver ops/README.md para el runbook completo.
FIN
}

# drill — respaldo y verificacion de ese mismo respaldo, encadenados.
# En el drill los uploads son archivos de prueba (DRILL_DUMMY_UPLOADS=1): asi se
# cubre la rama de archivos sin leer documentos reales de los NNA ni escribir en
# el volumen del stack de desarrollo. Es la misma decision que toma la suite con
# `uploads` (TESTING.md, seccion de higiene).
drill() {
    _pasar_verify=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --skip-uploads) _pasar_verify="--skip-uploads" ;;
            -h|--help)
                printf 'Uso: ops.sh drill [--skip-uploads]\n'
                exit 0
                ;;
            *) die "opcion desconocida para drill: $1" ;;
        esac
        shift
    done

    if [ "${DRILL_DUMMY_UPLOADS:-0}" = "1" ]; then
        mkdir -p "$UPLOADS_DIR"
        _i=1
        while [ "$_i" -le 3 ]; do
            printf 'archivo de prueba del drill numero %s\n' "$_i" > "$UPLOADS_DIR/drill-prueba-$_i.txt"
            _i=$((_i + 1))
        done
        log "drill: creados 3 archivos de prueba en $UPLOADS_DIR"
    fi

    log "drill: paso 1/2 — respaldo"
    sh "$DIR/backup.sh"

    _sello=$(cat "$BACKUP_DIR/last")
    log "drill: paso 2/2 — verificacion del respaldo $_sello"
    # shellcheck disable=SC2086
    sh "$DIR/verify.sh" --from "$_sello" $_pasar_verify
}

case "${1:-}" in
    backup)
        shift
        exec sh "$DIR/backup.sh" "$@"
        ;;
    restore)
        shift
        exec sh "$DIR/restore.sh" "$@"
        ;;
    verify)
        shift
        exec sh "$DIR/verify.sh" "$@"
        ;;
    status)
        shift
        exec sh "$DIR/status.sh" "$@"
        ;;
    drill)
        shift
        drill "$@"
        ;;
    -h|--help|help)
        uso
        exit 0
        ;;
    "")
        uso >&2
        exit 2
        ;;
    *)
        uso >&2
        die "comando desconocido: $1"
        ;;
esac
