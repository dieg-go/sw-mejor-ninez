import re
import uuid
from pathlib import Path
from fastapi import APIRouter, File, HTTPException, UploadFile
from fastapi.responses import FileResponse

from app.core.config import settings

router = APIRouter(prefix="/api/upload")

ALLOWED_EXTENSIONS = {".pdf", ".jpg", ".jpeg", ".png", ".gif", ".webp", ".doc", ".docx", ".xls", ".xlsx"}
MAX_SIZE = 10 * 1024 * 1024

# Nombre aceptado al leer un archivo subido: el que genera `uuid4().hex` + una
# extension permitida. Es una lista blanca estricta, no un saneamiento, asi que
# cualquier intento de travesia (`../`, rutas absolutas, subdirectorios) no
# coincide y termina en 404 sin tocar el disco. La lista de extensiones se
# deriva de ALLOWED_EXTENSIONS para que no pueda quedar desincronizada.
_LARGO_HEX_UUID = 32
_EXTENSIONES = "|".join(sorted(re.escape(e.lstrip(".")) for e in ALLOWED_EXTENSIONS))
NOMBRE_ARCHIVO_VALIDO = re.compile(rf"^[0-9a-f]{{{_LARGO_HEX_UUID}}}\.({_EXTENSIONES})$")

# Router aparte para *leer* los archivos subidos. Se registra junto al resto en
# `routers` (app/api/routes/__init__.py), asi que hereda la dependencia de
# autenticacion. La ruta publica se mantiene identica a la del antiguo mount
# estatico (`/uploads/<nombre>`) a proposito: la base ya guarda esas rutas en
# `url_documento`, `url_documentacion_ingreso`, `url_documento_adjunto` y
# `url_informe_hijo`, y cambiar la forma obligaria a migrar esos datos.
uploads_router = APIRouter(prefix="/uploads")


@router.post("/docs")
async def upload_document(file: UploadFile = File(...)):
    ext = Path(file.filename).suffix.lower()
    if ext not in ALLOWED_EXTENSIONS:
        raise HTTPException(400, f"Tipo de archivo no permitido: {ext}")

    contents = await file.read()
    if len(contents) > MAX_SIZE:
        raise HTTPException(400, "El archivo excede el tamano maximo de 10 MB")

    upload_dir = Path(settings.UPLOAD_DIR).resolve()
    upload_dir.mkdir(parents=True, exist_ok=True)

    unique_name = f"{uuid.uuid4().hex}{ext}"
    file_path = upload_dir / unique_name
    file_path.write_bytes(contents)

    return {"url": f"/uploads/{unique_name}", "filename": file.filename}


@uploads_router.get("/{nombre}")
async def descargar_archivo(nombre: str):
    """Devuelve un archivo subido. Requiere autenticacion.

    Antes esto era un `StaticFiles` montado en la misma ruta, sin ninguna
    comprobacion: cualquiera con la URL leia documentos de NNA sin token. El
    montaje no pasa por las dependencias de FastAPI, asi que `get_current_user`
    nunca se ejecutaba.

    `nombre` se valida contra una lista blanca (UUID hex + extension permitida),
    no se sanea: lo que no calza con el patron no llega al disco.
    """
    if not NOMBRE_ARCHIVO_VALIDO.match(nombre):
        raise HTTPException(404, "Archivo no encontrado")

    ruta = Path(settings.UPLOAD_DIR).resolve() / nombre
    if not ruta.is_file():
        raise HTTPException(404, "Archivo no encontrado")

    # `filename` deja el archivo en descarga con su nombre; el tipo de
    # disposicion por defecto (`attachment`) evita que el navegador renderice
    # HTML servido desde nuestro origen.
    return FileResponse(ruta, filename=nombre)
