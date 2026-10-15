"""Pruebas de ``POST /api/upload/docs`` y de ``GET /uploads/<nombre>``.

Se comprueban las tres rejas del endpoint de subida: extension permitida,
tamano maximo de 10 MB y autenticacion. El nombre en disco es un UUID, sin
relacion con el nombre original, y el nombre original no se sanea (solo se
guarda en la respuesta).

La descarga tambien exige token: los archivos ya no se sirven con un
`StaticFiles` (ver `test_los_uploads_ya_no_son_publicos_sin_token`).
"""

import uuid
from pathlib import Path

import pytest
from httpx import AsyncClient

from app.api.routes.upload import ALLOWED_EXTENSIONS, NOMBRE_ARCHIVO_VALIDO
from app.core.config import settings

MAX_SIZE = 10 * 1024 * 1024
EXTENSIONES_PERMITIDAS = [
    ".pdf",
    ".jpg",
    ".jpeg",
    ".png",
    ".gif",
    ".webp",
    ".doc",
    ".docx",
    ".xls",
    ".xlsx",
]
EXTENSIONES_PROHIBIDAS = [".exe", ".sh", ".py", ".zip", ".svg", ".html", ".txt"]


def _limpiar(url: str) -> None:
    Path(settings.UPLOAD_DIR, Path(url).name).unlink(missing_ok=True)


async def test_subida_sin_autenticacion_devuelve_403(client: AsyncClient):
    res = await client.post(
        "/api/upload/docs", files={"file": ("informe.pdf", b"contenido", "application/pdf")}
    )
    assert res.status_code == 403


async def test_subida_de_pdf(auth_client: AsyncClient):
    res = await auth_client.post(
        "/api/upload/docs",
        files={"file": ("informe.pdf", b"%PDF-1.4 datos", "application/pdf")},
    )
    assert res.status_code == 200, res.text
    cuerpo = res.json()
    _limpiar(cuerpo["url"])

    assert cuerpo["filename"] == "informe.pdf"
    assert cuerpo["url"].startswith("/uploads/")
    assert cuerpo["url"].endswith(".pdf")


async def test_el_nombre_en_disco_no_usa_el_nombre_original(auth_client: AsyncClient):
    res = await auth_client.post(
        "/api/upload/docs",
        files={"file": ("mi informe confidencial 2024.pdf", b"x", "application/pdf")},
    )
    url = res.json()["url"]
    _limpiar(url)

    assert "confidencial" not in url
    assert Path(url).name != "mi informe confidencial 2024.pdf"


async def test_dos_subidas_del_mismo_nombre_no_se_pisan(auth_client: AsyncClient):
    primera = await auth_client.post(
        "/api/upload/docs", files={"file": ("informe.pdf", b"primero", "application/pdf")}
    )
    segunda = await auth_client.post(
        "/api/upload/docs", files={"file": ("informe.pdf", b"segundo", "application/pdf")}
    )
    url_1, url_2 = primera.json()["url"], segunda.json()["url"]
    _limpiar(url_1)
    _limpiar(url_2)

    assert url_1 != url_2
    assert url_1.endswith(".pdf") and url_2.endswith(".pdf")


async def test_la_extension_se_normaliza_a_minusculas(auth_client: AsyncClient):
    res = await auth_client.post(
        "/api/upload/docs", files={"file": ("INFORME.PDF", b"x", "application/pdf")}
    )
    assert res.status_code == 200, res.text
    url = res.json()["url"]
    _limpiar(url)
    assert url.endswith(".pdf")


@pytest.mark.parametrize("extension", EXTENSIONES_PERMITIDAS)
async def test_extensiones_permitidas(auth_client: AsyncClient, extension: str):
    res = await auth_client.post(
        "/api/upload/docs",
        files={"file": (f"archivo{extension}", b"contenido", "application/octet-stream")},
    )
    assert res.status_code == 200, f"{extension}: {res.text}"
    url = res.json()["url"]
    _limpiar(url)
    assert url.endswith(extension)


@pytest.mark.parametrize("extension", EXTENSIONES_PROHIBIDAS)
async def test_extensiones_prohibidas(auth_client: AsyncClient, extension: str):
    res = await auth_client.post(
        "/api/upload/docs",
        files={"file": (f"archivo{extension}", b"contenido", "application/octet-stream")},
    )
    assert res.status_code == 400
    assert extension in res.json()["detail"]


async def test_archivo_sin_extension_devuelve_400(auth_client: AsyncClient):
    res = await auth_client.post(
        "/api/upload/docs", files={"file": ("sin_extension", b"x", "application/octet-stream")}
    )
    assert res.status_code == 400


async def test_archivo_justo_en_el_limite_es_aceptado(auth_client: AsyncClient):
    res = await auth_client.post(
        "/api/upload/docs",
        files={"file": ("grande.pdf", b"a" * MAX_SIZE, "application/pdf")},
    )
    assert res.status_code == 200, res.text
    _limpiar(res.json()["url"])


async def test_archivo_que_excede_el_limite_devuelve_400(auth_client: AsyncClient):
    res = await auth_client.post(
        "/api/upload/docs",
        files={"file": ("enorme.pdf", b"a" * (MAX_SIZE + 1), "application/pdf")},
    )
    assert res.status_code == 400
    assert "10 MB" in res.json()["detail"]


async def test_archivo_vacio_es_aceptado(auth_client: AsyncClient):
    res = await auth_client.post(
        "/api/upload/docs", files={"file": ("vacio.pdf", b"", "application/pdf")}
    )
    assert res.status_code == 200
    url = res.json()["url"]

    try:
        servido = await auth_client.get(url)
        assert servido.status_code == 200
        assert servido.content == b""
    finally:
        _limpiar(url)


async def test_subida_sin_archivo_devuelve_422(auth_client: AsyncClient):
    res = await auth_client.post("/api/upload/docs")
    assert res.status_code == 422


async def test_el_archivo_subido_se_puede_descargar_con_su_contenido(
    auth_client: AsyncClient,
):
    contenido = b"contenido binario \x00\x01\x02 de prueba"
    subida = await auth_client.post(
        "/api/upload/docs", files={"file": ("datos.pdf", contenido, "application/pdf")}
    )
    url = subida.json()["url"]

    try:
        descarga = await auth_client.get(url)
        assert descarga.status_code == 200
        assert descarga.content == contenido
    finally:
        _limpiar(url)


async def test_el_archivo_se_escribe_en_el_directorio_de_subidas(auth_client: AsyncClient):
    subida = await auth_client.post(
        "/api/upload/docs", files={"file": ("x.pdf", b"hola", "application/pdf")}
    )
    url = subida.json()["url"]
    try:
        ruta = Path(settings.UPLOAD_DIR, Path(url).name)
        assert ruta.is_file()
        assert ruta.read_bytes() == b"hola"
    finally:
        _limpiar(url)


@pytest.mark.characterization
async def test_un_nombre_con_travesia_de_directorios_no_escapa_del_directorio(
    auth_client: AsyncClient,
):
    """El nombre original nunca se usa como ruta: el archivo se guarda como UUID.

    El endpoint no sanea el nombre (lo devuelve tal cual), pero tampoco lo usa
    para construir la ruta, asi que no hay escritura fuera de ``uploads/``.
    """
    subida = await auth_client.post(
        "/api/upload/docs",
        files={"file": ("../../fuera.pdf", b"malicioso", "application/pdf")},
    )
    assert subida.status_code == 200
    url = subida.json()["url"]

    try:
        assert ".." not in url
        ruta = Path(settings.UPLOAD_DIR, Path(url).name).resolve()
        assert ruta.parent == Path(settings.UPLOAD_DIR).resolve()
        # El nombre original se devuelve sin sanear.
        assert subida.json()["filename"] == "../../fuera.pdf"
    finally:
        _limpiar(url)


async def test_los_uploads_ya_no_son_publicos_sin_token(client: AsyncClient):
    """Regresion del defecto del mount estatico: sin token no se lee un archivo.

    Antes este test afirmaba lo contrario (200 sin token), porque *era* el
    comportamiento del `StaticFiles`. El montaje resolvia la peticion por fuera
    del enrutador, asi que `get_current_user` nunca corria y cualquiera con la
    URL leia documentos de NNA.

    Ojo con el cliente: el fixture `auth_client` muta `client.headers` (son el
    mismo objeto), asi que este test pide **solo** `client` y escribe el archivo
    directo en disco. Pedir `auth_client` haria que la peticion viaje con token
    y la prueba no probaria nada — que es exactamente por lo que el agujero
    sobrevivio a la suite.
    """
    nombre = f"{uuid.uuid4().hex}.pdf"
    ruta = Path(settings.UPLOAD_DIR, nombre)
    ruta.parent.mkdir(parents=True, exist_ok=True)
    ruta.write_bytes(b"documento de un nna")
    try:
        res = await client.get(f"/uploads/{nombre}")
        # HTTPBearer sin cabecera responde 403 (convencion del proyecto).
        assert res.status_code == 403, res.text
        assert res.content != b"documento de un nna"
    finally:
        ruta.unlink(missing_ok=True)


async def test_la_descarga_con_token_invalido_devuelve_401(client: AsyncClient):
    nombre = f"{uuid.uuid4().hex}.pdf"
    ruta = Path(settings.UPLOAD_DIR, nombre)
    ruta.parent.mkdir(parents=True, exist_ok=True)
    ruta.write_bytes(b"contenido")
    try:
        res = await client.get(
            f"/uploads/{nombre}", headers={"Authorization": "Bearer token-falso"}
        )
        assert res.status_code == 401
    finally:
        ruta.unlink(missing_ok=True)


async def test_la_descarga_autenticada_devuelve_los_mismos_bytes(
    auth_client: AsyncClient,
):
    """El contenido servido es identico al subido, byte a byte."""
    contenido = bytes(range(256)) * 4
    subida = await auth_client.post(
        "/api/upload/docs", files={"file": ("binario.pdf", contenido, "application/pdf")}
    )
    url = subida.json()["url"]
    try:
        res = await auth_client.get(url)
        assert res.status_code == 200
        assert res.content == contenido
    finally:
        _limpiar(url)


async def test_la_descarga_va_como_adjunto_y_no_se_renderiza(
    auth_client: AsyncClient,
):
    """`Content-Disposition: attachment` evita renderizar HTML desde el origen.

    Con `inline`, un archivo subido con extension permitida podria ejecutarse en
    el origen de la aplicacion en vez de descargarse.
    """
    subida = await auth_client.post(
        "/api/upload/docs", files={"file": ("doc.pdf", b"%PDF-1.4", "application/pdf")}
    )
    url = subida.json()["url"]
    try:
        res = await auth_client.get(url)
        assert res.status_code == 200
        assert res.headers["content-disposition"].startswith("attachment")
    finally:
        _limpiar(url)


async def test_la_descarga_de_un_archivo_inexistente_devuelve_404(
    auth_client: AsyncClient,
):
    """Nombre valido pero sin archivo en disco: 404, no 500 ni listado."""
    res = await auth_client.get(f"/uploads/{uuid.uuid4().hex}.pdf")
    assert res.status_code == 404


@pytest.mark.parametrize(
    "nombre",
    [
        pytest.param("informe_hijo_ana.pdf", id="nombre-sembrado-de-la-base"),
        pytest.param("../../etc/passwd", id="travesia-con-barras"),
        pytest.param("..%2f..%2fetc%2fpasswd", id="travesia-codificada"),
        pytest.param("/etc/passwd", id="ruta-absoluta"),
        pytest.param("sub/dir/archivo.pdf", id="subdirectorio"),
        pytest.param("abc123.exe", id="extension-prohibida"),
        pytest.param("abc123.svg", id="svg-que-era-publico"),
        pytest.param("abc123", id="sin-extension"),
        pytest.param(f"{uuid.uuid4().hex.upper()}.pdf", id="hex-en-mayusculas"),
        pytest.param(f"{uuid.uuid4().hex}.pdf.exe", id="extension-doble"),
        pytest.param(f"{uuid.uuid4().hex[:-1]}.pdf", id="hex-corto"),
        pytest.param(f"{uuid.uuid4().hex}b.pdf", id="hex-largo"),
    ],
)
async def test_un_nombre_fuera_de_la_lista_blanca_se_rechaza(
    auth_client: AsyncClient, nombre: str
):
    """La lista blanca es el control de acceso al disco: lo que no calza, 404.

    No se sanean los nombres; se rechazan. Por eso ninguna de estas formas
    (travesia, ruta absoluta, extension no permitida) llega a tocar el sistema
    de archivos.
    """
    res = await auth_client.get("/uploads/" + nombre)
    assert res.status_code == 404, f"{nombre} -> {res.status_code}"


def test_el_patron_de_nombres_coincide_con_lo_que_genera_la_subida():
    """La lista blanca acepta exactamente lo que produce `POST /api/upload/docs`.

    Si `ALLOWED_EXTENSIONS` crece, el patron crece con el: la lista de
    extensiones se deriva de esa constante, no se repite a mano.
    """
    for extension in ALLOWED_EXTENSIONS:
        assert NOMBRE_ARCHIVO_VALIDO.match(f"{uuid.uuid4().hex}{extension}"), extension


@pytest.mark.parametrize(
    "nombre",
    [
        "../../etc/passwd",
        "..\\..\\windows\\win.ini",
        "/etc/passwd",
        "/uploads/" + uuid.uuid4().hex + ".pdf",
        "sub/dir/archivo.pdf",
        "informe_hijo_ana.pdf",
        "abc123.exe",
        "abc123.svg",
        "abc123",
        uuid.uuid4().hex.upper() + ".pdf",
        uuid.uuid4().hex + ".pdf.exe",
    ],
)
def test_el_patron_rechaza_travesia_y_extensiones_prohibidas(nombre: str):
    """El control vive en el patron, no en el enrutador.

    Se comprueba aqui, sin HTTP, porque un cliente HTTP normaliza ``../`` en la
    URL antes de enviarla: por esa via la peticion ni siquiera llega a la ruta,
    y la prueba no diria nada del filtro real.
    """
    assert NOMBRE_ARCHIVO_VALIDO.match(nombre) is None, nombre
