# Respaldos y restauración — runbook operativo

Este directorio contiene las operaciones de respaldo del sistema. El objetivo no es
«tener un `pg_dump`»: es poder **recuperar la instalación completa** y saber, sin
suposiciones, que el respaldo sirve.

> **Los respaldos contienen datos de niños, niñas y adolescentes.** Ley 19.628 sobre
> protección de la vida privada. Léase la sección [Datos sensibles](#datos-sensibles-ley-19628)
> antes de copiar un respaldo a cualquier otro lugar.

---

## 1. Qué contiene un respaldo

Un respaldo **no** es solo la base de datos. La base guarda *rutas* a archivos
(`/uploads/<uuid>.<ext>`), no los archivos: los documentos adjuntos de ingreso,
documentación, informes y antecedentes viven en el volumen Docker `uploads`. Un
`pg_dump` sin ese volumen deja esas referencias rotas.

Cada corrida produce un directorio con el sello UTC del momento:

```
backups/20260920T031500Z/
  db.dump           # pg_dump --format=custom (comprimido, restaurable con pg_restore)
  uploads.tar.gz    # el volumen de uploads completo, con raíz `uploads/`
  SHA256SUMS        # sha256sum db.dump uploads.tar.gz
  manifest.txt      # revisión de Alembic, conteos por tabla, tamaños, host de origen
backups/ops.log     # bitácora de todas las corridas (append)
backups/last        # puntero al último respaldo correcto
```

`manifest.txt` es lo que hace verificable al respaldo: sin él no habría contra qué
comparar una restauración. Además, **la presencia de `SHA256SUMS` es la señal de que la
corrida terminó bien**: los artefactos se escriben con sufijo `.partial`, se validan y
recién entonces se renombran. Un respaldo cortado (disco lleno, `kill`, corte de luz) no
tiene `SHA256SUMS`, y ni `verify` ni `restore` lo aceptan.

---

## 2. Comandos

Todos se ejecutan desde la raíz del repositorio. Son contenedores efímeros: terminan
solos y no quedan corriendo.

| Qué | Comando |
|---|---|
| Respaldar ahora | `docker compose run --rm ops backup` |
| Estado del último respaldo | `docker compose run --rm ops status` |
| **Verificar que el respaldo se restaura** | `docker compose run --rm ops verify` |
| Restaurar en una base limpia | `docker compose run --rm ops restore --target-db <base> --confirm DESTRUIR:<base>` |
| Restaurar incluyendo los archivos | `... restore --target-db <base> --confirm DESTRUIR:<base> --with-uploads` |
| Restaurar un respaldo concreto | `... restore --from 20260920T031500Z --target-db <base> ...` |
| Respaldar sin purgar los antiguos | `docker compose run --rm ops backup --no-prune` |
| Drill completo (respaldo + verificación) | `docker compose --profile test run --rm backup-tests` |

`ops.sh --help` lista lo mismo dentro del contenedor.

### Códigos de salida de `status`

- `0` — hay un respaldo reciente y completo.
- `1` — no hay respaldos, el último supera `BACKUP_MAX_AGE_HOURS`, o le faltan artefactos
  o sumas (corrida interrumpida).

Ese código es lo que convierte «el respaldo dejó de correr» en algo observable. Un cron
que falla en silencio no avisa; `status` sí.

---

## 3. Programación

Hoy el respaldo se lanza a mano. El servidor de la institución todavía no tiene sistema
operativo decidido (es el ítem 2 del roadmap: despliegue), así que quedan las dos recetas.
Ambas son la misma orden; solo cambia el programador.

**Frecuencia sugerida: diaria, fuera del horario de uso.** El respaldo es consistente sin
detener la aplicación (`pg_dump` usa MVCC), pero un horario fijo hace predecible la
antigüedad máxima de lo recuperable.

### Linux (cron)

```cron
# /etc/cron.d/sw-mejor-ninez-backup   (o `crontab -e` del usuario que opera Docker)
# Respaldo diario a las 03:15, registrando la salida.
15 3 * * *  cd /opt/sw-mejor-ninez && /usr/bin/docker compose run --rm ops backup >> /var/log/sw-mejor-ninez-backup.log 2>&1
```

Requisitos que suelen olvidarse:

- El usuario del cron debe poder usar Docker (grupo `docker`) y tener el `PATH` con
  `/usr/bin`. En cron el `PATH` es mínimo: por eso la ruta completa a `docker`.
- `docker compose` debe ser el plugin v2 (no el `docker-compose` v1).
- Docker debe estar corriendo al momento de la tarea. Si el servidor reinició y Docker
  tarda en levantar, la corrida puede fallar: `status` lo detecta.

### Windows (Programador de tareas)

```powershell
schtasks /Create /TN "SW Mejor Ninez - Respaldo" /SC DAILY /ST 03:15 /RL HIGHEST `
  /TR "cmd /c cd /d C:\sw-mejor-ninez && docker compose run --rm ops backup >> C:\sw-mejor-ninez\backups\cron.log 2>&1"
```

Y un chequeo de estado (por ejemplo cada mañana), que falla con código 1 si el respaldo
está viejo:

```powershell
schtasks /Create /TN "SW Mejor Ninez - Estado respaldo" /SC DAILY /ST 09:00 `
  /TR "cmd /c cd /d C:\sw-mejor-ninez && docker compose run --rm ops status"
```

> `docker compose run` devuelve el código de salida del contenedor, así que el
> Programador de tareas deja el resultado en su historial. Se puede condicionar una
> segunda tarea a ese resultado, o enviar un correo con un script aparte.

---

## 4. Verificación: el paso que no se puede saltar

```bash
docker compose run --rm ops verify
```

Restaura el último respaldo en la base desechable `sw_mejor_ninez_verifytest` y comprueba:

1. Que existan las sumas y que los artefactos coincidan (SHA-256).
2. Que el volcado sea legible por `pg_restore`.
3. Que el nombre de la base scratch termine en `_verifytest` (**antes** de borrar nada:
   misma guarda que `backend/tests/conftest.py`).
4. Que `pg_restore` termine sin errores sobre una base recién creada.
5. Que la base restaurada coincida con el manifiesto: revisión de Alembic, tablas
   presentes y conteos de filas. Falla si hay **menos** filas (pérdida de datos); avisa si
   hay más (escrituras posteriores al respaldo).
6. Que los archivos de `uploads.tar.gz` sean extraíbles y cuadren en cantidad y bytes con
   el manifiesto.

Termina con `RESULTADO: OK` y código 0, o con `RESULTADO: FALLO` y código 1 detallando
cada comprobación fallida — informa *todos* los problemas de la corrida, no solo el
primero. La base scratch se borra al salir, incluso si algo falla (`--keep-db` la
conserva para inspeccionarla).

**Cuándo correrlo:** después de cada cambio de esquema (una migración nueva), antes de
cada respaldo que se vaya a archivar como hito, y como parte del drill periódico. La
prueba que lo cubre de punta a punta en la suite es
`docker compose --profile test run --rm backup-tests` (necesita haber corrido antes la
suite de backend, que es la que deja `sw_mejor_ninez_test`).

---

## 5. Restauración real (recuperación de un desastre)

Se restaura siempre **sobre una base limpia**: el script hace
`DROP DATABASE ... WITH (FORCE)` + `CREATE DATABASE` + `pg_restore`. Restaurar *encima* de
una base con datos produce errores de objetos duplicados y deja un estado mixto; el único
camino verificado por este proyecto es la base limpia.

### 5.1. Ensayo en una base aparte (recomendado primero, siempre)

```bash
# 1. Restaurar el último respaldo en una base de prueba, con sus archivos
docker compose run --rm ops restore \
  --target-db sw_mejor_ninez_restorecheck \
  --confirm DESTRUIR:sw_mejor_ninez_restorecheck \
  --with-uploads

# 2. Comprobar que el esquema restaurado coincide con los modelos
docker compose run --rm -e DB_NAME=sw_mejor_ninez_restorecheck backend python -m alembic check

# 3. Comprobar que la aplicación funciona contra la base restaurada (sin migrar ni sembrar)
docker compose run --rm -p 8001:8000 -e DB_NAME=sw_mejor_ninez_restorecheck \
  backend uvicorn app.main:app --host 0.0.0.0 --port 8000
#    y en otra terminal:
#    Invoke-RestMethod -Uri http://127.0.0.1:8001/api/auth/login -Method Post `
#      -ContentType 'application/json' `
#      -Body '{"email":"admin@mejorninez.cl","password":"admin123"}'
#    (en Linux/macOS: curl -s -X POST http://127.0.0.1:8001/api/auth/login \
#      -H 'Content-Type: application/json' \
#      -d '{"email":"admin@mejorninez.cl","password":"admin123"}')
```

Que ese login devuelva un token es la prueba de que la restauración sirve: la base
restaurada tiene el usuario admin con su hash de contraseña, y la aplicación lo autentica
sin haber migrado ni sembrado nada.

### 5.2. Recuperación sobre la base real

```bash
# 1. Detener lo que escribe (la base debe quedar sin clientes)
docker compose stop backend frontend

# 2. Restaurar sobre la base de la aplicación
docker compose run --rm ops restore \
  --target-db sw_mejor_ninez \
  --confirm DESTRUIR:sw_mejor_ninez \
  --with-uploads

# 3. Volver a levantar
docker compose up -d
```

Notas:

- Sin el sufijo `_verifytest`, el nombre de la base hay que escribirlo **dos veces**
  (`--target-db X --confirm DESTRUIR:X`). Es deliberado: destruir la base de producción
  no debe poder ocurrir por un descuido.
- `--with-uploads` es **aditivo**: extrae los archivos del paquete encima del volumen,
  pero no borra archivos que no estén en el paquete. En un servidor nuevo el volumen está
  vacío y el resultado es exactamente el del respaldo; sobre un volumen con archivos de
  más, esos archivos de más permanecen (y el script lo avisa).
- Un respaldo de la revisión X restaurado sobre código de una revisión **anterior** a X no
  está soportado. Tras restaurar, el código debe ser el del mismo momento o posterior, y
  `entrypoint.sh` aplica `alembic upgrade head` al arrancar.

---

## 6. Configuración

Todo por variables de entorno en el servicio `ops` de `docker-compose.yml`:

| Variable | Por defecto | Qué hace |
|---|---|---|
| `BACKUP_DIR` | `/backups` | Dónde se escriben los respaldos (bind mount a `./backups` del host). |
| `BACKUP_RETENTION_DAYS` | `30` | Días que se conserva cada respaldo. `0` = conservar todo. |
| `BACKUP_MAX_AGE_HOURS` | `36` | Umbral de `status`: pasado este tiempo sin respaldo, sale con código 1. |
| `UPLOADS_DIR` | `/mnt/uploads` | Volumen con los archivos adjuntos que se empaquetan. |
| `VERIFY_DB` | `sw_mejor_ninez_verifytest` | Base desechable donde `verify` restaura. Debe terminar en `_verifytest`. |
| `PGDATABASE` | `sw_mejor_ninez` | Base que se respalda. |

La retención borra por fecha de modificación de los directorios con nombre de sello, nunca
el recién creado, y registra en `ops.log` cada directorio eliminado.

**Ajuste del destino.** Para llevar los respaldos a otro disco, se cambia el bind mount
del servicio `ops` (`./backups:/backups` → `/mnt/respaldos:/backups`). Se dejó apuntando a
`./backups` en el repositorio porque es lo que funciona sin configuración previa; un disco
externo que no esté montado hace fallar el respaldo, y eso es preferible a que se escriba
sin que nadie lo note. **Copia fuera del servidor, cifrado y alerta por correo todavía no
están implementados** (ver pendientes, sección 8).

> En Windows, los archivos que escribe el contenedor en el bind mount quedan propiedad de
> `root` dentro de la VM Linux. Borrarlos desde el Explorador puede pedir permisos de
> administrador; lo normal es dejar que la retención los purgue desde el contenedor.

---

## 7. Diagnóstico

| Síntoma | Causa probable | Qué hacer |
|---|---|---|
| `docker compose run` dice que no puede conectar al daemon | Docker Desktop / el demonio no está corriendo | Arrancar Docker y comprobar con `docker ps` |
| «PostgreSQL ... no respondio en 60s» | El servicio `db` no está arriba o no está sano | `docker compose up -d db`, luego `docker compose ps` |
| «ya hay un proceso en curso» | Otra corrida simultánea (cron solapado) | Esperar; si el proceso murió, `rm -rf backups/.lock` |
| «lock obsoleto de hace N min» | Una corrida quedó interrumpida | El mensaje indica el comando exacto para destrabar |
| `status` con código 1 y «supera el umbral» | El respaldo programado no está corriendo | Revisar el cron / la tarea programada; mirar `backups/ops.log` |
| `verify` con «no tiene SHA256SUMS» | Corrida interrumpida (disco lleno, kill) | Revisar espacio en disco y volver a respaldar |
| «no existe el directorio de uploads» | El volumen `uploads` no se montó en el contenedor | Revisar los `volumes` del servicio `ops` |
| `pg_dump: server version: 18; pg_dump version: 17` | El tag de `db` se subió sin subir el de `ops` | Deben compartir el ancla `&postgres-image` en `docker-compose.yml` |

La bitácora completa de todas las corridas está en `backups/ops.log`.

---

## 8. Pendientes (no implementado, no confundir con hecho)

Lista honesta de lo que este trabajo **no** hace todavía:

1. **Copia fuera del servidor (off-site).** Un respaldo en el mismo disco no protege
   contra la falla de ese disco ni contra un robo del servidor. La estructura está lista
   para apuntar `BACKUP_DIR` a otro montaje, pero sincronizar a un disco de red o a otro
   equipo no está implementado.
2. **Cifrado en reposo.** Los respaldos están en claro. Para copiarlos fuera del servidor
   hay que cifrarlos (`age`/`gpg`) y definir dónde vive la llave. Hoy no se hace.
3. **Alerta cuando el respaldo falla.** `status` expone el problema vía código de salida;
   nadie está obligado a mirarlo. Falta que alguien o algo lo revise (correo, monitoreo).
4. **Instalación del cron / la tarea programada.** Las recetas están en la sección 3, pero
   no se instalan solas: dependen del servidor, que todavía no existe (ítem 2 del roadmap).
5. **Botón de respaldo en la aplicación.** Un endpoint que dispare `pg_dump` es superficie
   de ataque y requiere permisos por rol (ítem 3 del roadmap: multi-usuario). No se hizo.
6. **Prueba de carga/estrés del respaldo** con el volumen de datos real de la institución
   (hoy son 3 NNA de seed). El tiempo de respaldo y de restauración se midió con datos de
   desarrollo, no de producción.

---

## 9. Datos sensibles (Ley 19.628)

Un respaldo es una copia completa de la base: datos de identificación de niños, niñas y
adolescentes, sus familias, antecedentes de salud, escolaridad, consumo, discapacidad,
informes de tribunales y documentos adjuntos. Las mismas obligaciones que aplican a la
base aplican a cada copia.

Reglas:

1. **Nunca al repositorio.** `backups/` está en `.gitignore`; verificar con
   `git check-ignore -v backups/<sello>/db.dump` antes de dar por hecho que no se subió.
   El repositorio no debe contener datos de NNA en ningún caso.
2. **Nunca a nubes o correos personales.** Sin cifrado, un respaldo fuera del servidor es
   una fuga esperando ocurrir.
3. **Cifrar cualquier copia externa**, con la llave fuera del servidor y respaldada por
   separado (si se pierde la llave, se pierden los respaldos).
4. **Borrar al término de la retención.** Un respaldo viejo ya no sirve para recuperarse
   (los datos cambiaron) y sigue siendo un riesgo. Por eso la retención por defecto son 30
   días y la purga es automática.
5. **Restringir el acceso al servidor y al directorio `backups/`** al personal autorizado.
6. **Registrar quién restaura.** Hoy no hay auditoría (ítem 3 del roadmap): una
   restauración queda en `ops.log` con fecha, host y base destino, no con la persona que
   la ejecutó.
