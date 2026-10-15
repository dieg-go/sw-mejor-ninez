from fastapi import Depends, FastAPI
from fastapi.middleware.cors import CORSMiddleware

from app.api.routes import auth_router, routers
from app.core.config import settings
from app.core.security import get_current_user

app = FastAPI(title=settings.APP_NAME, version="0.1.0")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["http://localhost:3000"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

app.include_router(auth_router)

# Todo lo demas exige token, incluido `uploads_router` (GET /uploads/<nombre>).
# Los archivos subidos NO se sirven con un `StaticFiles`: un montaje resuelve la
# peticion por fuera del enrutador, asi que no ejecuta las dependencias y
# `get_current_user` nunca corria -> cualquiera con la URL leia documentos de NNA.
for router in routers:
    app.include_router(router, dependencies=[Depends(get_current_user)])


@app.get("/health")
async def health_check():
    return {"status": "ok"}
