# TESTING.md — Suite de pruebas de SW Mejor Niñez

Documentación viva de la suite de pruebas. Cubre las 123 operaciones de la API
(70 rutas), las reglas de negocio transversales, las migraciones, el seed y la
lógica pura del frontend.

| Capa | Runner | Pruebas | Estado |
|------|--------|---------|--------|
| Backend | `pytest` dentro de Docker | 856 | verde |
| Frontend | `vitest` | 234 (1 `expected fail`) | verde |

Ninguna prueba toca la base de datos de desarrollo.

---

## 1. Cómo se ejecutan

### Backend

```bash
# Suite completa (desde la raíz del repo)
docker compose --profile test run --rm backend-tests

# Un archivo o un test concreto: todo lo que siga a `backend-tests` es el
# comando que se ejecuta dentro del contenedor.
docker compose --profile test run --rm backend-tests pytest tests/test_e2p_scoring.py -q
docker compose --profile test run --rm backend-tests pytest -k "caso_cerrado" -q

# Solo lo lento (migraciones y seed sobre bases scratch)
docker compose --profile test run --rm backend-tests pytest -m slow -q

# Todo menos lo lento
docker compose --profile test run --rm backend-tests pytest -m "not slow" -q
```

El servicio `backend-tests` vive bajo el perfil `test`, así que **no** arranca con
`docker compose up`. Su `command` sobrescribe el `CMD` de la imagen, de modo que
tampoco corre `entrypoint.sh`: no migra ni siembra nada por su cuenta.

### Frontend

```bash
cd frontend
pnpm test          # una pasada, para CI o verificación
pnpm test:watch    # modo interactivo
```

#### Entorno de los tests

El entorno por defecto es `node`. Los tests de componente piden jsdom **archivo
por archivo** con el docblock:

```ts
// @vitest-environment jsdom
```

Así la suite de lógica pura (la mayoría) no paga el costo de jsdom ni cambia de
comportamiento. `tests/setup.ts` registra los matchers de `jest-dom`, hace
`cleanup` de React Testing Library solo cuando hay DOM, e instala **shims** de
APIs que jsdom no implementa y que Radix necesita (`ResizeObserver`,
`scrollIntoView`, pointer capture, `matchMedia`). Sin esos shims, montar un
`Select`, un `Popover` o un `Calendar` revienta con
`ResizeObserver is not defined`. Todo va detrás de un guard para no afectar al
entorno `node`.

#### Tests de componente

Existen desde 2026-09. Tres páginas cubiertas (las que más patrones ejercitan) más
el componente compartido `FileUpload`:

| Archivo | Página | Qué cubre |
|---|---|---|
| `componentes-discapacidades.test.tsx` | `nna/[id]/discapacidades` | Inputs, alta, edición en línea, errores de API |
| `componentes-documentacion.test.tsx` | `nna/[id]/documentacion` | Input, **Select**, **date picker**, **FileUpload**, botón de icono |
| `componentes-consumo.test.tsx` | `nna/[id]/consumo` | **Checkbox**, Select con `useId()` inline, y **dos formularios montados a la vez** |
| `componentes-file-upload.test.tsx` | componente `FileUpload` | Que la etiqueta resuelva al `<input type="file">` real, **no** a la zona de dropzone |

Corren con `@testing-library/react` + `jsdom`, mockeando `@/lib/api` (sin red ni
backend).

Dos cosas que hay que saber al escribir uno, ambas por `use(params)` (API de
Next 16):

1. **Hace falta un `<Suspense>` explícito.** `use` suspende mientras la promesa
   está pendiente; en la app lo aporta el framework, en un test no existe.
2. **El `render` va dentro de `await act(async () => ...)`.** Con un `render`
   normal, React 19 no reintenta el árbol suspendido y el fallback queda pegado
   para siempre (verificado aislando el mecanismo).

Además, los tests **consultan por etiqueta** (`getByLabelText`) siempre que
pueden. Eso es deliberado: es la red que detecta si un `<Label>` deja de estar
asociado a su control. Para eso los campos usan los componentes de
`@/components/ui/form-field`, que atan etiqueta y control con un id de `useId()`
(necesario porque el formulario de alta y el de edición conviven en la misma
página, así que los ids fijos colisionarían).

El único acoplamiento al router es `@/lib/navigation`, que reexporta
`Link`/`useRouter`/`usePathname`. Al escribir tests de página se mockea ese
módulo, no `next/link` ni `next/navigation`.

### Drill del respaldo (no es pytest)

```bash
# Deja la base de pruebas y luego verifica un respaldo de punta a punta
docker compose --profile test run --rm backend-tests   # crea sw_mejor_ninez_test
docker compose --profile test run --rm backup-tests
```

`backup-tests` es un contenedor de la imagen de PostgreSQL 17 que corre
`ops/ops.sh drill`: respalda la base que dejó la suite (más 3 archivos de prueba
en `/tmp/uploads`), restaura ese respaldo en `sw_mejor_ninez_verifytest` y
compara el contenido con el manifiesto. **No es un test de pytest** y no puede
serlo: la imagen `backend-tests` (`python:3.12-slim`) no trae binarios de
PostgreSQL y el contenedor no monta el repo raíz. Ver `ops/README.md`.

### Cuándo hay que reconstruir la imagen

El servicio `backend-tests` monta por bind **solo** `backend/tests/` y
`backend/pytest.ini`. Eso permite editar pruebas y configuración sin
reconstruir, pero implica:

| Cambio | ¿Reconstruir? |
|--------|---------------|
| `backend/tests/**`, `backend/pytest.ini` | No |
| `backend/app/**`, `backend/migrations/**`, `backend/seed.py` | **Sí**: `docker compose --profile test build backend-tests` |
| `backend/requirements.txt` | **Sí** (además de `docker compose build backend`) |

El código de `app/` sí viene de la imagen a propósito: así la suite valida el
mismo artefacto que se despliega.

---

## 2. Diseño del aislamiento

### Base de datos desechable

`backend/tests/conftest.py` fuerza `DB_NAME=sw_mejor_ninez_test` **antes** de
importar cualquier módulo de `app`, de modo que el engine global y `Settings`
apuntan a la base de pruebas. Una fixture de sesión (`base_de_datos`) la
recrea entera:

1. `DROP DATABASE ... WITH (FORCE)` + `CREATE DATABASE` sobre
   `sw_mejor_ninez_test`.
2. `SQLModel.metadata.create_all()` construye el esquema. Los modelos declaran
   las columnas igual que la base —incluido `id_caso NOT NULL`—, así que no hace
   falta endurecer nada a mano (hasta el arreglo del defecto B2 había que
   repetir aquí un `ALTER TABLE`, y esa base más permisiva ocultó el fallo de
   `seed` de B1).
3. Siembra solo los datos estáticos reutilizando las funciones de `seed.py`:
   `seed_admin_user`, `seed_e2p_static`, `seed_pmf_static`,
   `seed_ncfas_items`, `seed_catalogs`. **No** se llama `seed.seed()` porque
   insertaría los 3 NNA de demostración.

Al principio de `_recreate_database()` hay una guarda dura:

```python
assert settings.DB_NAME.endswith("_test")
```

Si alguien apunta la suite a otra base, falla antes de borrar nada.

### Una transacción por prueba

```python
engine = create_async_engine(settings.database_url, poolclass=NullPool)
conn = await engine.connect()
trans = await conn.begin()
session = AsyncSession(bind=conn, join_transaction_mode="create_savepoint",
                       expire_on_commit=False)
```

Los `commit()` que hacen las rutas liberan *savepoints*, no la transacción
externa. El teardown hace `rollback()`. Consecuencias prácticas:

- cada prueba parte de un mundo limpio, sin `TRUNCATE` ni orden obligatorio
  entre archivos;
- se puede correr un solo test sin preparar nada;
- `NullPool` + `dispose()` evitan conexiones colgadas que bloqueen el
  `DROP DATABASE` de la siguiente corrida.

### Cliente HTTP y autenticación

- `app.dependency_overrides[get_db]` apunta a la sesión de la prueba, así que
  el cliente y la prueba comparten transacción (y por eso las pruebas pueden
  leer con el ORM lo que la API acaba de escribir).
- El token se obtiene con un `POST /api/auth/login` real. **No** se sobrescribe
  `get_current_user`: cada request autenticado recorre el camino completo de
  JWT.
- Fixtures disponibles: `client` (anónimo), `auth_headers`, `auth_client`
  (cliente con el Bearer ya puesto), `token`, `nna`, `familiar`, `db_session`.

### Bases scratch

Las pruebas de migraciones y de seed crean y destruyen bases propias
(`sw_mejor_ninez_migtest`, `sw_mejor_ninez_seedtest`). Son desechables y se
recrean en cada corrida.

---

## 3. Inventario de la suite

### Backend (`backend/tests/`)

| Archivo | Pruebas | Qué cubre |
|---------|---------|-----------|
| `conftest.py` | — | Fixtures, aislamiento, siembra estática |
| `factories.py` | — | Factorías HTTP: `crear_nna`, `crear_e2p`, `escenario_caso_cerrado`, … |
| `test_health_cors_uploads.py` | 6 | `/health`, CORS permitido y rechazado, `/uploads` autenticado |
| `test_auth.py` | 24 | Login, `/me`, token expirado, firma ajena, usuario inactivo o borrado, no-enumeración de usuarios; **rechazo del secreto publicado y del forjado con él** |
| `test_autorizacion.py` | 244 | 121 rutas × (sin token → 403, token inválido → 401); esquema Bearer en OpenAPI; ausencia de `DELETE` |
| `test_nna.py` | 21 | CRUD, `estado_caso` del listado, paginación, alta del caso activo, duplicados de `run`/`id_sis`, edición con caso cerrado |
| `test_casos.py` | 19 | Ciclo de vida del caso, un solo caso activo (409), cierre con fecha, reapertura, orden del listado |
| `test_caso_cerrado.py` | 49 | Matriz 409 de las 10 tablas agrupadas + notificaciones y comentarios NCFAS; contrato de las entidades NNA-level; altas que abren caso nuevo |
| `test_familiares.py` | 21 | CRUD del Familiar y de sus antecedentes penales; flag desnormalizado |
| `test_catalogos.py` | 25 | Solicitantes, establecimientos y centros de salud (contrato común parametrizado) |
| `test_ingreso.py` | 28 | Ingreso + Diagnóstico automático a 30 días, causales, derechos, documentación, `?id_caso` |
| `test_historial.py` | 26 | Red proteccional, informes, encadenamiento a 90 días / 3 meses, alertas de atrasados y próximos |
| `test_busqueda_familiar.py` | 24 | Despeje único por caso, notificaciones, resolución del caso por defecto |
| `test_consumo.py` | 14 | Historial de consumo del NNA y del adulto |
| `test_discapacidades.py` | 14 | Discapacidad del NNA y del adulto |
| `test_antecedentes.py` | 19 | Salud, escolar, familiar (agrupados) y vínculo familiar (no agrupado) |
| `test_vinculos_nna.py` | 14 | Vínculo entre NNA: orden forzado, visibilidad bidireccional, duplicados |
| `test_upload.py` | 59 | 10 extensiones permitidas, 7 prohibidas, límite de 10 MB, nombre en disco como UUID, lista blanca del nombre al descargar (travesía, rutas absolutas, extensiones prohibidas), `/uploads` **exige token** |
| `test_e2p_questions.py` | 39 | `GET /api/e2p/versions/{rango}`: 8 rangos, numeración de ítems, `versions/1` → 404 |
| `test_e2p_crud.py` | 25 | Cabecera, sellado de `id_caso`, normalización de respuestas, reescritura idempotente |
| `test_e2p_scoring.py` | 34 | Tabla de verdad de `_determinar_resultado`, clasificación por baremos, colapso de `0-3_meses`, endpoint de puntaje |
| `test_pmf.py` | 20 | Preguntas desde tabla y **fallback al JSON**, CRUD, respuestas booleanas |
| `test_ncfas.py` | 33 | 10 dimensiones, fallback al JSON, filtrado de puntajes y momentos inválidos, upsert de comentarios |
| `test_services.py` | 61 | `_add_months`, `create_nna_child`, `update_child`, `_assert_caso_abierto`, encadenamiento, servicios de clase, cascadas del ORM |
| `test_migrations.py` | 22 | Forma de la cadena, paridad modelos↔esquema, índices y FKs compuestas, reproducibilidad desde base vacía, ausencia de deriva para `--autogenerate` |
| `test_seed.py` | 15 | Conteos exactos, idempotencia, guard `>=2 NNA`, sellado de `id_caso` sobre esquema endurecido, coherencia del mensaje final |

### Respaldo (`ops/`, fuera de pytest)

| Comando | Qué cubre |
|---------|-----------|
| `docker compose --profile test run --rm backup-tests` | `ops/ops.sh drill`: respaldo de `sw_mejor_ninez_test` + 3 archivos de prueba, verificación de sumas SHA-256, `pg_restore --list`, restauración real en `sw_mejor_ninez_verifytest`, comparación de tablas/conteos/`alembic_version` contra el manifiesto, y de la cantidad y bytes de los uploads |

Es la prueba de que un respaldo **se restaura**, no de que un script lo parece.
Depende de que la suite haya corrido antes (la base de pruebas la crea
`conftest.py`). Detalle completo en `ops/README.md`.

### Frontend (`frontend/tests/`)

| Archivo | Pruebas | Qué cubre |
|---------|---------|-----------|
| `utils.test.ts` | 22 | `cn`, `calcularEdad` (incluido el corrimiento de zona horaria), `iniciales` |
| `catalogos.test.ts` | 13 | `detectTipoCausa` y los cinco catálogos |
| `auth.test.ts` | 18 | `getToken`/`getUser`/`isAuthenticated`, `login` (token + `/me`), `logout` |
| `api.test.ts` | 69 | Bearer, manejo de 401/403, descarga autenticada de adjuntos como blob (`abrir`), y tabla dirigida por datos con la ruta y el método HTTP de 45 grupos de métodos del cliente |
| `nna-resumen-utils.test.ts` | 24 | `diasDesde` y `getAlertaResumen` (verde/rojo/naranja y su precedencia) |
| `e2p-utils.test.ts` | 42 | `ageToRangoEtario` y `edadEnMeses`: los 16 bordes de mes, cobertura de 0 a 204 meses, fechas inválidas, etiquetas |
| `ncfas-utils.test.ts` | 18 | `isDimensionVisible`, `makeItemKey`, `buildEmptyRespuestas` |
| `busqueda-familiar-utils.test.ts` | 8 | `formatDate`, `diasDesde`, catálogo de resultados de contacto |

Las pruebas viven en `frontend/tests/`, **fuera** de `src/app`, para no
interferir con el escaneo de rutas del App Router.

---

## 4. Convenciones

### Marcadores

- `@pytest.mark.characterization` — fija el comportamiento **actual
  observado**, que puede ser un defecto que se decidió no corregir todavía.
  No debe leerse como contrato deseado: si se cambia el comportamiento, hay
  que actualizar la prueba.
- `@pytest.mark.slow` — toca bases scratch (ciclo de migraciones o seed).
  Excluible con `-m "not slow"`.

### Defectos conocidos

Un defecto descubierto se registra con una prueba que **falla a propósito** y
que hace ruido cuando se arregle:

- Backend: `@pytest.mark.xfail(strict=True)`. Si el defecto se corrige, la
  prueba pasa y `strict` la reporta como fallo, obligando a quitar el marcador.
- Frontend: `it.fails(...)`, el equivalente en Vitest.

En ambos casos se deja el diagnóstico en el docstring o en el `reason`.

**No se modifica código de producción para hacer pasar una prueba.** Si el
arreglo es deseable, se hace como un cambio aparte y deliberado.

### Idioma

Docstrings, nombres de prueba y mensajes en español, sin acentos ni `ñ` en los
identificadores (solo en el texto).

### Estilo de las pruebas

- Se pega contra la API con `httpx.AsyncClient` siempre que exista endpoint; el
  ORM (`db_session`) se usa para preparar escenarios que la API no permite,
  para verificar el estado normalizado (`RespuestaE2P`, `PuntajeE2P`) y para
  las pruebas unitarias de servicios.
- Las factorías de `factories.py` usan la API para que el sellado de `id_caso`
  y la creación del caso activo ocurran como en producción.
- Los contratos repetidos se parametrizan (catálogos, matriz de caso cerrado,
  matriz de rutas del cliente) en vez de copiarse.

---

## 5. Defectos conocidos

### B1 — RESUELTO: `alembic upgrade head` no construía una base desde cero

Era el defecto bloqueante: impedía un despliegue nuevo y la restauración de un
`pg_dump` en una base limpia.

`0b733fafb9a6_initial.py` ejecutaba `SQLModel.metadata.create_all(...)`, que crea
el esquema **actual** —incluida la tabla `Caso` y las columnas `id_caso`—.
Después `3f2e134a5977_caso_grouping.py` intentaba `op.create_table('Caso', ...)`
y fallaba con `DuplicateTable: relation "Caso" already exists`. `downgrade base`
fallaba por el motivo inverso.

**Arreglo aplicado.** `0b733fafb9a6` ahora crea el esquema **previo** a la
agrupación por caso como DDL congelado. El DDL histórico real no existía en el
repo (nunca se escribió: lo generaba `create_all`), así que se reconstruyó de
forma determinista: se construyó el esquema de los modelos en una base
desechable, se le quitó la tabla `Caso` y las columnas `id_caso` con SQL
(`DROP ... CASCADE`, para que PostgreSQL resolviera las dependencias) y se volcó
con `pg_dump --schema-only`. Ver la cabecera de la migración.

Se descartó la alternativa de volver idempotentes las migraciones 2 y 3: además
de exigir guardas para casi todo (la tabla, el índice parcial, el unique, las
columnas, las FK), el problema era estructural y habría vuelto. Con `create_all`
dentro de una migración, cualquier columna agregada a los modelos en el futuro
la crearía la migración inicial por adelantado, y la migración que la introduce
chocaría con ella: el mismo fallo, otra vez, en el próximo despliegue limpio.

**Pruebas.** `test_migrations.py`: `::test_upgrade_head_construye_el_esquema_desde_una_base_vacia`,
`::test_downgrade_base_no_deja_tablas_de_la_aplicacion`,
`::test_la_migracion_inicial_crea_el_esquema_previo_a_la_agrupacion`,
`::test_el_ciclo_upgrade_downgrade_upgrade_es_estable` y
`::test_el_esquema_construido_por_la_cadena_coincide_con_los_modelos`.

### B2 — RESUELTO: deriva entre modelos y migraciones en `id_caso`

Los 10 modelos agrupados declaraban `id_caso: Optional[uuid.UUID] = None`, que
`SQLModel.metadata` describe como *nullable*, mientras la base lo exigía
`NOT NULL` porque `bbf68836b0d8` lo imponía con un `ALTER TABLE`.

**Impacto (medido, no supuesto).** `alembic revision --autogenerate` proponía
*quitar* el `NOT NULL`. Sobre una base migrada a head, la comparación de
metadata daba **10 entradas, todas `modify_nullable` sobre `id_caso`**, es decir:
un `--autogenerate` rutinario habría revertido el endurecimiento sin que nadie
lo notara. Además, cualquier esquema construido con `create_all` (el de las
pruebas) quedaba más permisivo que producción, y un `NULL` ahí escapaba de la FK
compuesta contra `Caso`.

**Arreglo aplicado.** Los 10 modelos declaran ahora
`sa_column_kwargs={"nullable": False}`. La anotación sigue siendo `Optional` a
propósito: el registro se arma en memoria sin caso y se sella antes del INSERT
(`create_nna_child` y el `before_flush` del seed), así que en memoria sí puede
ser `None`; lo que no puede es llegar `NULL` a la base.

Se descartó declararlo `uuid.UUID` sin default (lo que Pydantic marcaría
`required=True`): se comprobó que **SQLModel no valida en modelos `table=True`**,
así que `Modelo()` y `Modelo(id_caso=None)` siguen aceptándose igual con ambas
formas. La única diferencia es la anotación, y `uuid.UUID` sería la mentira en
ese caso, porque describe como imposible un estado que el código usa a diario.
El `required=True` no aporta nada aquí: estos son modelos de tabla, no schemas
de API, y ningún schema `Create`/`Update` expone `id_caso` (verificado).

**Efecto secundario buscado.** La suite ya no necesita replicar el `NOT NULL` a
mano: `conftest._create_schema` y `test_seed._recrear_scratch` construyen la base
sólo con `create_all` y queda tan estricta como la migrada. Esa base permisiva
fue justo lo que ocultó el fallo de `seed` descrito en B1.

**Pruebas.** `test_migrations.py::test_alembic_no_detecta_deriva_entre_los_modelos_y_el_esquema_migrado`
(la comparación de metadata debe quedar vacía), `::test_los_modelos_declaran_id_caso_no_nulo`
y `::test_las_tablas_agrupadas_tienen_id_caso_no_nulo`.

**Hallazgo asociado: la base de desarrollo no había sido migrada nunca.** Al medir el drift contra
`sw_mejor_ninez` aparecieron 10 entradas en la dirección **contraria** (`existing=True` → `False`): la
base tenía todas las restricciones de `bbf68836b0d8` —las 10 FK compuestas, `uq_caso_nna_caso`,
`uq_despeje_nna_caso`— pero **ningún `NOT NULL`**, y su `alembic_version` decía `bbf68836b0d8`. Es
decir: se construyó con `create_all` (que sí crea las restricciones declaradas en los modelos) y se
marcó la revisión, sin ejecutar la cadena. Eso explica por qué B1 tardó tanto en aparecer: el trabajo
diario nunca pasó por `alembic upgrade head`; la cadena sólo se ejercitaba en el despliegue, que es
justo donde fallaba.

Se corrigió en el sitio con 10 `ALTER TABLE ... SET NOT NULL`, previa comprobación de que no hubiera
ningún `NULL` que lo impidiera (no había: 0 filas). La base quedó con `alembic check` limpio.

**Para comprobar cualquier base**: `python -m alembic check` dentro de `backend/` con el `DB_NAME`
adecuado. Falla ruidosamente si el esquema y los modelos discrepan, en cualquier dirección.

### B3 — `GET /api/nna/{id}/despeje` no filtra por caso cuando no hay caso activo

La ruta sólo agrega `WHERE id_caso = ...` si encuentra un caso `En Progreso`.
Si el único caso está cerrado, la consulta queda **sin filtrar** y devuelve el
primer despeje del NNA: la vista por defecto mostraría el despeje de un caso
cerrado.

**Prueba.** `test_busqueda_familiar.py::test_sin_caso_activo_el_despeje_se_resuelve_sin_filtrar_por_caso`.

### B4 — Borrar un `NNA` por el ORM pone en `NULL` las FK de sus hijos

Ninguna relación de `NNA` declara `cascade="delete"` ni `passive_deletes`, así
que el ORM intenta "desvincular" a los hijos escribiendo `NULL` en sus columnas
FK, lo que choca con el `NOT NULL` de `id_nna` y con la FK compuesta contra
`Caso`.

**Impacto.** No hay `DELETE /api/nna/{id}` hoy, pero quien lo agregue chocará
con esto: hay que borrar los hijos explícitamente o añadir
`ON DELETE CASCADE`. También afecta a cualquier script de mantenimiento que
borre un NNA.

**Contraste.** `NCFAS` sí arrastra sus respuestas y comentarios, porque
`respuestas_list` y `comentarios` declaran `cascade="all, delete-orphan"`.

**Pruebas.** `test_services.py::test_borrar_un_nna_por_el_orm_falla_porque_nulea_las_fk_de_sus_hijos`
y `::test_borrar_un_ncfas_por_el_orm_arrastra_sus_respuestas_y_comentarios`.

### B5 — Sin manejo de errores de integridad: el duplicado da 500 con traza

No hay `exception_handler` para `IntegrityError`. Los casos alcanzables desde
la UI o desde un cliente descuidado devuelven un error sin capturar:

- `POST /api/nna` con `run` o `id_sis` repetido;
- `POST /api/nna/{id}/casos` para un NNA inexistente;
- `POST /api/nna/{id}/vinculos-nna` con el par ya vinculado, consigo mismo o
  con un NNA inexistente.

Lo esperable sería `409` con un `detail` legible. Hay un `409` manual para el
caso activo duplicado y para el despeje duplicado, así que el patrón existe:
falta aplicarlo a los errores de la base.

**Pruebas.** `test_nna.py::test_alta_con_run_duplicado_propaga_el_error_de_integridad`,
`test_casos.py::test_alta_de_caso_para_un_nna_inexistente_propaga_el_error_de_integridad`,
`test_vinculos_nna.py::test_el_mismo_par_no_se_puede_vincular_dos_veces`,
`::test_un_nna_no_se_puede_vincular_consigo_mismo`.

### B6 — Campos de dominio sin validar en el schema

- `CasoUpdate.estado` es `str`, sin `Literal`: `PUT {"estado": "Suspendido"}`
  llega a la base y falla por `CheckConstraint`.
- `E2PCreate.rango_etario` es `str`, sin `Literal`: un rango inventado falla por
  `CheckConstraint` en lugar de devolver `422`.

En ambos casos el error real es de base, no de validación, así que la respuesta
al cliente es un 500 y no un 422 explicativo.

**Pruebas.** `test_casos.py::test_estado_fuera_del_dominio_falla_en_la_base`,
`test_e2p_crud.py::test_alta_con_rango_invalido_falla_en_la_base`.

### B7 — El encadenamiento de informes no tiene guard a nivel de servicio

`update_informe` evita re-encadenar comparando `was_enviado`, pero
`chain_next_informe` en sí no comprueba nada: llamada dos veces con el mismo
informe crea dos avances `Pendiente`. El flujo HTTP está protegido; cualquier
otro consumidor del servicio no lo está.

**Prueba.** `test_services.py::test_los_informes_encadenados_no_se_duplican_en_la_base`.

### B8 — `PUT` de un ingreso no recalcula el Diagnóstico

El `InformeTribunal` de Diagnóstico se crea sólo en el `POST` del ingreso, a
partir de `fecha_ingreso_residencia`. Corregir esa fecha después no ajusta el
vencimiento del informe ya creado.

**Prueba.** `test_ingreso.py::test_actualizar_la_fecha_no_recalcula_el_informe_ya_creado`.

### B9 — Un alta tras cerrar el caso abre un caso nuevo sin avisar

`create_nna_child` busca un caso activo y, si no lo encuentra, **crea uno**. Por
eso un `POST` de salud, documentación, E2P, etc. sobre un NNA con el caso
cerrado no da 409: abre un caso nuevo en silencio. El despeje es la excepción
(exige caso activo → 409).

Es una decisión de producto, no necesariamente un error, pero conviene saberlo:
la UI puede quedar mostrando el caso cerrado mientras se escriben registros en
un caso nuevo.

**Pruebas.** `test_caso_cerrado.py::test_un_alta_tras_cerrar_el_caso_abre_uno_nuevo`,
`::test_un_despeje_tras_cerrar_el_caso_devuelve_409_por_falta_de_caso_activo`.

### B10 — `tiene_antecedentes_penales` no se recalcula

El flag del `Familiar` es desnormalizado: crear o borrar un
`AntecedentesPenales` no lo actualiza. Ya estaba anotado en `AGENTS.md`; la
prueba lo fija.

**Prueba.** `test_familiares.py::test_el_flag_tiene_antecedentes_penales_no_se_recalcula`.

### B11 — RESUELTO: los uploads eran públicos

`/uploads/*` se montaba como `StaticFiles` sin dependencia de autenticación:
cualquiera con la URL descargaba el documento, sin token. El nombre es un UUID
(no enumerable), pero para documentos de NNA la decisión merecía revisión
explícita.

**Por qué no lo detectó la suite.** El único test que lo cubría pedía a la vez
los fixtures `client` y `auth_client`, y `auth_client` **muta `client.headers`**
(son el mismo objeto). La petición viajaba con token, así que la prueba
afirmaba `200` sobre un acceso que en realidad nunca fue anónimo. Se reescribió
para pedir solo `client` y escribir el archivo directo en disco.

**Arreglo aplicado.**

1. Se elimina el `app.mount("/uploads", StaticFiles(...))` de `app/main.py`. Un
   montaje resuelve la petición **por fuera del enrutador**, así que no ejecuta
   las dependencias y `get_current_user` nunca corría. Se reemplaza por
   `uploads_router` (`APIRouter(prefix="/uploads")`), registrado en `routers` y
   por tanto protegido como el resto.
2. La ruta se mantiene **idéntica** (`/uploads/<nombre>`) a propósito: la base ya
   guarda esas cadenas en `url_documento`, `url_documentacion_ingreso`,
   `url_documento_adjunto` y `url_informe_hijo`, y cambiar la forma obligaría a
   migrar datos sin ganar nada. Solo cambia *quién puede leer*.
3. El nombre se valida con una **lista blanca** (`NOMBRE_ARCHIVO_VALIDO`:
   UUID hex de 32 + extensión permitida), no se sanea. `../`, rutas absolutas y
   subdirectorios no coinciden y terminan en 404 sin tocar el disco. La lista de
   extensiones se deriva de `ALLOWED_EXTENSIONS` para que no pueda
   desincronizarse.
4. `FileResponse(..., filename=...)` deja `Content-Disposition: attachment`, así
   que un archivo subido no se renderiza como HTML/script en el origen propio.
5. En el frontend, un `<a href>` **no puede mandar** la cabecera `Authorization`.
   Se agrega `api.upload.abrir(url)`, que baja el archivo con `fetch` y el Bearer
   y lo abre como blob local (`<DocumentoAdjunto>` en las 3 páginas que
   enlazaban documentos). Se descartó pasar el token por query string: un token
   de 8 horas con acceso total quedaría en logs, historial y `Referer`, o sea
   cambiar un agujero por otro.
6. Se conservan los rewrites de `next.config.ts`: en Docker el navegador pide
   `/uploads/...` relativo y Next lo proxya al backend **con** el header.

**Verificado contra la API en vivo** (no inferido): el JPEG real del volumen
(2.686.221 bytes) → sin token **403** (30 bytes de cuerpo), token inválido
**401**, con token **200** con los 2.686.221 bytes exactos y
`Content-Disposition: attachment`; `informe_hijo_ana.pdf` (nombre sembrado,
fuera de la lista blanca) → 404; el mismo ciclo a través del proxy de Next →
403 sin token / 200 con token.

**Pruebas.** `test_upload.py::test_los_uploads_ya_no_son_publicos_sin_token`,
`::test_la_descarga_con_token_invalido_devuelve_401`,
`::test_la_descarga_autenticada_devuelve_los_mismos_bytes`,
`::test_la_descarga_va_como_adjunto_y_no_se_renderiza`,
`::test_la_descarga_de_un_archivo_inexistente_devuelve_404`,
`::test_un_nombre_fuera_de_la_lista_blanca_se_rechaza` (12 casos),
`::test_el_patron_rechaza_travesia_y_extensiones_prohibidas` (11 casos, a nivel
de patrón porque un cliente HTTP normaliza `../` antes de enviar),
`::test_el_patron_de_nombres_coincide_con_lo_que_genera_la_subida`;
`test_autorizacion.py` incorpora `GET /uploads/<nombre>` a `RUTAS_PROTEGIDAS`;
`frontend/tests/api.test.ts` cubre `abrir` (Bearer en cabecera y no en la URL,
ambas formas de URL, apertura de la pestaña, errores 403/404/401 y que el blob
no se revoque antes de tiempo).

**Límite.** Cualquier usuario autenticado puede leer cualquier adjunto: sigue
sin haber autorización por registro (roadmap ítem 3). Esto cierra el acceso
**anónimo**, no el de un usuario con cuenta.

### B12 — `seed.py` exagera en su mensaje final

Imprime `"6 notificaciones"` y crea 5 (2 + 1 + 2). Es cosmético, pero engaña a
quien lea el log del despliegue.

**Prueba.** `test_seed.py::test_el_mensaje_final_del_seed_exagera_el_numero_de_notificaciones`.

### B13 — RESUELTO: `JWT_SECRET` tenía un valor por defecto publicado en el repositorio

`app/core/config.py` declaraba `JWT_SECRET: str = "cambiar-en-produccion-secreto-jwt"`
y **nada lo sobrescribía**: `docker-compose.yml` no pasaba la variable y
`.dockerignore` excluye `.env` de la imagen, así que el stack real firmaba con el
valor del repositorio. `JWT_SECRET` es la única clave de firma del sistema
(`HS256`), de modo que quien la conociera —cualquiera con el código— podía
**forjar un token válido para un usuario real** y leer los datos de los NNA sin
conocer ninguna contraseña.

**Reproducido contra la API en vivo, no inferido.** Con el `id_usuario` real que
devuelve `GET /api/auth/me`, un token firmado con el valor por defecto contra
`GET /api/nna` devolvía **200 con los datos de los NNA**. La autenticación se
anulaba por completo, y `get_current_user` no lo detenía porque el token era
criptográficamente válido: solo comprueba que el usuario exista y esté activo.

**Arreglo aplicado.**

1. `JWT_SECRET: str` **sin default**. Si falta, `Settings()` falla al importar
   `app.main`, así que el proceso no arranca. Es *fail-closed* y no depende de que
   nadie recuerde configurar nada: el despliegue no puede quedar forjable en
   silencio.
2. Un `field_validator` rechaza los valores publicados en el repositorio (el
   default histórico y el placeholder de `.env.example`) y los menores a 32
   caracteres. Copiar `.env.example` sin editarlo **falla al arrancar** en vez de
   dejar la app forjable.
3. `docker-compose.yml` inyecta `JWT_SECRET=${JWT_SECRET:-}` en `backend`. El
   valor vive en el `.env` de la raíz (ignorado por git), **nunca en la imagen**.
   El servicio `backend-tests` recibe un secreto de test fijo para que la suite no
   dependa del `.env` de quien la ejecuta.
4. `.env.example` documenta el requisito y cómo generar el secreto
   (`python -c "import secrets; print(secrets.token_urlsafe(48))"`).

Se usa `${JWT_SECRET:-}` y no `${JWT_SECRET:?}` a propósito: el fallo ocurre en el
validador de Python, por donde pasan todos los caminos, y no en la interpolación de
Compose, que también corre para los servicios `ops` y `backup-tests` —que no
importan `app` y no tienen nada que ver con JWT—.

**Pruebas.** `test_auth.py`: `::test_un_token_forjado_con_el_secreto_publicado_es_rechazado`
(el ataque exacto: firma con el valor del repo y exige 401),
`::test_el_secreto_efectivo_no_es_ningun_valor_publicado`,
`::test_la_configuracion_rechaza_el_secreto_de_ejemplo`,
`::test_la_configuracion_rechaza_el_placeholder_de_la_plantilla`,
`::test_la_configuracion_rechaza_un_secreto_corto`,
`::test_la_configuracion_falla_sin_un_secreto_utilizable` (2 casos: variable ausente
y variable vacía) y `::test_la_configuracion_acepta_un_secreto_generado`.

**Verificado en vivo** (stack reconstruido, no solo la suite): el token forjado con
el secreto viejo devuelve **401**; el login real devuelve **200**; el token legítimo
lee los 3 NNA; un token firmado con otro secreto devuelve **401**; sin token sigue
siendo **403** (convención de `HTTPBearer`). Además, con la variable vacía, en
`''`, en el valor de ejemplo o en el placeholder, `import app.main` falla; con un
secreto generado arranca.

**Rotación.** Cambiar `JWT_SECRET` en el `.env` e invalida todos los tokens
emitidos (los usuarios vuelven a entrar). No hay tokens de refresco ni revocación
individual: eso sigue pendiente y pertenece al ítem 3 del roadmap.

**Lo que este arreglo NO cierra.** El secreto deja de ser público, pero el sistema
sigue **sin autorización por registro**: cualquier usuario autenticado es admin
para todo (`test_autorizacion.py` solo comprueba que exista un token válido, no qué
puede hacer). Eso es el ítem 3 del roadmap (multi-usuario + auditoría), no este
defecto.

### F1 — `iniciales("   ")` devuelve cadena vacía, no el placeholder

`iniciales()` comprueba `if (!nombre)`, y `"   "` es truthy. Tras el `trim()` la
cadena queda vacía, así que el avatar del NNA se muestra en blanco en vez de
con `"—"`. El arreglo sería usar `nombre.trim()` en la guarda.

**Prueba.** `tests/utils.test.ts` → `it.fails("DEFECTO: un nombre de solo espacios deberia devolver el placeholder")`.

### F2 — RESUELTO: `ageToRangoEtario` con fecha inválida devolvía el cuestionario de 13-17

Con una fecha de nacimiento inválida los meses calculados eran `NaN`; `NaN` no
entra en ningún rango y tampoco es `< 0`, así que la función devolvía el
**último** elemento de `RANGOS_ETARIOS`: `13-17_anos`. Era el peor fallback
posible —a un NNA con la fecha mal ingresada se le aplicaba el instrumento de un
adolescente, sin aviso—, y en un sistema de apoyo a decisiones sobre niños eso no
es cosmético: el tramo etario determina qué cuestionario se aplica y contra qué
baremos se puntúa.

**Arreglo aplicado.** Se extrajo `edadEnMeses(fechaNacimiento, evalDate)` en
`e2p-utils.ts`, que devuelve `null` si **cualquiera** de las dos fechas es
inválida (guarda `isNaN(fecha.getTime())`, el mismo patrón que `calcularEdad` en
`src/lib/utils.ts`). `ageToRangoEtario` la usa y propaga el `null`.

**Segunda instancia del mismo error, en el mismo formulario.** `buildPayload` de
`e2p-form-dialog.tsx` repetía la aritmética de meses sin guarda alguna:
`p.edad_meses_evaluacion = NaN`, que `JSON.stringify` convierte en `null`, y el
backend responde **422** porque `E2PCreate.edad_meses_evaluacion` es un `int`
obligatorio (verificado contra la API: 422 y ninguna fila creada). El usuario
veía un error de validación incomprensible. Ahora usa el mismo helper y sólo
envía la edad cuando es un número.

**Efecto en la UI.** Sin rango etario fiable no se carga ningún cuestionario y el
diálogo muestra un aviso explícito con la fecha problemática y la consecuencia,
en vez de aplicar el instrumento equivocado o fallar al guardar con un mensaje
vago.

**Pruebas.** `tests/e2p-utils.test.ts`: `ageToRangoEtario` → `"con una fecha de
nacimiento invalida devuelve null"` y `"con una fecha de evaluacion invalida
devuelve null"`; `edadEnMeses` (5 casos, incluido el negativo). Las pruebas del
defecto se convirtieron en aserciones normales. **Nota**: el aviso del diálogo no
tiene prueba automática —la suite de componentes existe desde 2026-09 pero es un
piloto sobre `nna/[id]/discapacidades`, no cubre E2P—, así que esa
parte está verificada por typecheck y lectura, no por test.

### F3 — `isAuthenticated()` da `true` con un token de cadena vacía

`getToken()` devuelve `""` (no `null`) cuando `localStorage["auth_token"]` es
una cadena vacía, y `isAuthenticated()` sólo comprueba `!== null`. En la
práctica el API devolvería 403 y `auth-provider` limpiaría la sesión, así que el
impacto es bajo; queda documentado.

**Prueba.** `tests/auth.test.ts` → `"es false con cadena vacia como token"`.

### Pendientes ya conocidos en `AGENTS.md`, ahora fijados por pruebas

- **Sin `ondelete` en E2P**: `RespuestaE2P` y `PuntajeE2P` no tienen
  `ON DELETE CASCADE` mientras PMF y NCFAS sí.
  → `test_migrations.py::test_los_instrumentos_cascada_declaran_ondelete`.
- **Sin endpoint de borrado de E2P**: no hay `DELETE` en ninguna ruta.
  → `test_autorizacion.py::test_no_existen_rutas_delete`.
- **El seed no llena instrumentos**: `RespuestaE2P`, `RespuestaPMF` y
  `RespuestaNCFAS` quedan vacías, así que `GET /api/e2p/{id}/puntaje` devuelve
  400 con los datos sembrados.
  → `test_seed.py::test_el_seed_no_crea_respuestas_de_instrumentos`.
- **Entidades NNA-level editables con el caso cerrado**: consumo, discapacidad,
  red proteccional, vínculos y antecedentes penales siguen siendo editables.
  Estaba abierto como pregunta de producto; las pruebas fijan el contrato
  actual.
  → `test_caso_cerrado.py` (sección "Contrato de las entidades NO agrupadas").

### Encontrados y corregidos al arreglar B1

Los dos aparecieron **al hacer que la cadena corriera por primera vez**, y los
dos habrían roto un despliegue nuevo.

**El `downgrade` de `bbf68836b0d8` no se podía ejecutar.** Borraba
`uq_caso_nna_caso` en medio de la lista de FK compuestas, y esa restricción es
el destino de las diez: PostgreSQL lo rechaza con *"cannot drop constraint ...
because other objects depend on it"*. El orden venía de `--autogenerate` y nunca
se había ejecutado, porque B1 impedía que la cadena llegara tan lejos. Arreglado
en la propia migración (las diez FK primero) y fijado por
`test_migrations.py::test_downgrade_base_no_deja_tablas_de_la_aplicacion` y
`::test_el_ciclo_upgrade_downgrade_upgrade_es_estable`.

**El `seed` fallaba sobre un esquema migrado.** `seed.py` creaba los registros
agrupados sin `id_caso` y los sellaba con un recorrido posterior, pero entre
medio hace varios `flush()` (para obtener PKs) que insertan los pendientes
mucho antes: en un esquema con `id_caso NOT NULL` eso es
`NotNullViolationError` — el despliegue fallaba un paso después de migrar.
Ahora la carpeta activa de cada NNA se abre al crear el NNA, se inserta en el
acto, y un `before_flush` sella cada registro agrupado antes de su INSERT.

La razón de que la suite no lo detectara es la deriva B2 (ya resuelta):
`test_seed.py` construía su base con `create_all`, y como los modelos declaraban
`id_caso` como `Optional`, la columna quedaba *nullable* y un `NULL` pasaba sin
ruido. Ahora los modelos lo declaran `NOT NULL`, así que la base scratch es tan
estricta como la de producción sin ningún parche, y
`test_seed.py::test_el_seed_sella_el_caso_de_todos_los_registros_agrupados`
comprueba que cada `id_caso` está puesto y apunta a un caso del mismo NNA.

---

## 6. Verificación manual de referencia

```powershell
# 1) Reconstruir las imágenes afectadas
docker compose build backend
docker compose --profile test build backend-tests

# 2) Suite de backend
docker compose --profile test run --rm backend-tests

# 3) Suite de frontend
cd frontend; $env:CI='true'; pnpm test

# 4) El build del frontend sigue limpio
pnpm build
cd ..; docker compose build frontend

# 5) La aplicación sigue arrancando e importando
docker compose up -d backend
docker exec sw-mejor-ninez-backend python -c "import app.main"
(Invoke-WebRequest -Uri "http://127.0.0.1:8000/health" -UseBasicParsing).Content

# 5b) El secreto de firma es obligatorio y fuerte (defecto B13)
#     Todo lo que NO sea un secreto propio debe impedir el arranque:
docker compose run --rm --no-deps --entrypoint python -e JWT_SECRET= backend `
  -c "import app.main"                              # falla: 0 caracteres
docker compose run --rm --no-deps --entrypoint python `
  -e JWT_SECRET=cambiar-en-produccion-secreto-jwt backend -c "import app.main"   # falla
docker compose run --rm --no-deps --entrypoint python `
  -e JWT_SECRET=genera-el-tuyo-con-secrets-token-urlsafe-48 backend -c "import app.main"  # falla
#     Y el ataque concreto: un token forjado con el valor viejo debe dar 401,
#     no 200 con los datos de un NNA.

# 6) La base de desarrollo quedó intacta
docker exec sw-mejor-ninez-db psql -U postgres -d sw_mejor_ninez -At `
  -c 'SELECT count(*) FROM "NNA"'      # 3
docker exec sw-mejor-ninez-db psql -U postgres -d sw_mejor_ninez -At `
  -c 'SELECT count(*) FROM "Caso"'     # 4

# 7) El respaldo se produce, se verifica y se restaura de verdad
docker compose run --rm ops backup      # exit 0; deja backups/<sello>/
docker compose run --rm ops status      # exit 0 (exit 1 si falta o está añoso)
docker compose run --rm ops verify      # exit 0; restaura en *_verifytest y compara
docker compose --profile test run --rm backup-tests   # drill completo, exit 0

# 8) La aplicación funciona contra una base RESTAURADA (sin migrar ni sembrar)
docker compose run --rm ops restore --from latest `
  --target-db sw_mejor_ninez_restorecheck `
  --confirm DESTRUIR:sw_mejor_ninez_restorecheck --with-uploads
docker compose run --rm -e DB_NAME=sw_mejor_ninez_restorecheck backend python -m alembic check
#   "No new upgrade operations detected."
docker compose run -d --name restorecheck-app -p 8001:8000 `
  -e DB_NAME=sw_mejor_ninez_restorecheck backend uvicorn app.main:app --host 0.0.0.0 --port 8000
#   y luego: POST http://127.0.0.1:8001/api/auth/login con admin@mejorninez.cl / admin123
#   debe devolver access_token; /uploads/<uuid>.<ext> debe servir el adjunto
#   CON el token y rechazarlo SIN el (403): los uploads ya no son publicos
docker rm -f restorecheck-app
docker exec sw-mejor-ninez-db psql -U postgres -d postgres `
  -c 'DROP DATABASE IF EXISTS sw_mejor_ninez_restorecheck WITH (FORCE)'
```

> Nota: al usar la API desde Windows hay que usar **`127.0.0.1`**, no
> `localhost` (ver `AGENTS.md`).

---

## 7. Mantenimiento

### Al agregar un endpoint

1. Si es un CRUD simple, una fila nueva en la tabla parametrizada del archivo
   correspondiente.
2. Añadir la ruta a `RUTAS_PROTEGIDAS` en `test_autorizacion.py`: eso cubre
   gratis el 403 sin token y el 401 con token inválido.
3. Cubrir camino feliz, `404`, `422` de validación y, si el recurso es
   agrupado, el filtro `?id_caso` y el `409` con caso cerrado.

### Al agregar una tabla agrupada por `Caso`

1. Añadir el nombre a `TABLAS_AGRUPADAS` en `conftest.py` (para el `ALTER
   TABLE ... SET NOT NULL`), en `test_migrations.py` y en
   `factories.escenario_caso_cerrado`.
2. Añadir la fila correspondiente a `ESCRITURAS_BLOQUEADAS` en
   `test_caso_cerrado.py` (clave, ruta de escritura, ruta de lectura, payload).
   La matriz de `409` se amplía sola.
3. Añadir la ruta a `RUTAS_PROTEGIDAS`.

### Al agregar un método al cliente del frontend

Añadir una fila a `CASOS` en `frontend/tests/api.test.ts` con el nombre, la
invocación, el método HTTP y la ruta esperada.

### Al agregar una migración o cambiar el esquema

Correr la suite **y después el drill**: `ops verify` es lo único que comprueba que
un respaldo del esquema nuevo se restaura. Un respaldo viejo no cubre una tabla
nueva, y un respaldo nuevo puede fallar al restaurar si el `pg_dump` quedó
desalineado de la versión del servidor (por eso `db` y `ops` comparten la imagen
ancla). Detalle en `ops/README.md`.

### Al arreglar un defecto de la sección 5

Quitar el marcador (`xfail(strict=True)` o `it.fails`) y convertir la prueba en
una afirmación normal del comportamiento correcto. Actualizar la entrada
correspondiente aquí.

### Higiene

- Las bases `sw_mejor_ninez_test` y `sw_mejor_ninez_seedtest` se recrean en
  cada corrida; no hace falta limpiarlas a mano. Si alguna queda bloqueada:
  `docker compose down` y volver a correr.
- Los archivos subidos por `test_upload.py` se borran en el propio test. El
  contenedor `backend-tests` no monta el volumen `uploads`, así que no
  contamina el stack de desarrollo.
