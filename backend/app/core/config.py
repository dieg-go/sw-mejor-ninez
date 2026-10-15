from pydantic import field_validator
from pydantic_settings import BaseSettings

# Valores que NUNCA deben usarse como secreto real. El primero estuvo
# hardcodeado como default en este archivo; el segundo es el placeholder de
# `.env.example`. Ambos estan publicados en el repositorio, asi que cualquiera
# que los conozca puede forjar un token valido para un usuario real y leer los
# datos de los NNA. Se rechazan explicitamente para que copiar la plantilla sin
# editarla falle al arrancar en vez de quedar en silencio.
SECRETO_JWT_DE_EJEMPLO = "cambiar-en-produccion-secreto-jwt"
SECRETO_JWT_DE_PLANTILLA = "genera-el-tuyo-con-secrets-token-urlsafe-48"
SECRETOS_JWT_PROHIBIDOS = frozenset({SECRETO_JWT_DE_EJEMPLO, SECRETO_JWT_DE_PLANTILLA})
LARGO_MINIMO_SECRETO_JWT = 32


class Settings(BaseSettings):
    APP_NAME: str = "SW Mejor Niñez"
    DEBUG: bool = False

    DB_HOST: str = "localhost"
    DB_PORT: int = 5433
    DB_USER: str = "postgres"
    DB_PASSWORD: str = "postgres"
    DB_NAME: str = "sw_mejor_ninez"

    @property
    def database_url(self) -> str:
        return f"postgresql+asyncpg://{self.DB_USER}:{self.DB_PASSWORD}@{self.DB_HOST}:{self.DB_PORT}/{self.DB_NAME}"

    UPLOAD_DIR: str = "uploads"

    # Sin default a proposito: si falta, `Settings()` falla al importar y la app
    # no arranca. Un secreto por defecto es un secreto publicado (ver el
    # hallazgo en AGENTS.md -> Authentication).
    JWT_SECRET: str
    JWT_ALGORITHM: str = "HS256"
    JWT_EXPIRE_MINUTES: int = 480

    @field_validator("JWT_SECRET")
    @classmethod
    def _jwt_secret_fuerte(cls, valor: str) -> str:
        """Rechaza el secreto de ejemplo y los demasiado cortos.

        Sin esto, declarar la variable con el valor de ejemplo (o vacia) da un
        arranque exitoso que sigue siendo forjable. Se exige que un despliegue
        real genere su propio secreto.
        """
        if valor in SECRETOS_JWT_PROHIBIDOS:
            raise ValueError(
                "JWT_SECRET es un valor de ejemplo publicado en el repositorio, "
                "asi que cualquiera puede forjar tokens con el. Genera uno propio: "
                "python -c \"import secrets; print(secrets.token_urlsafe(48))\""
            )
        if len(valor) < LARGO_MINIMO_SECRETO_JWT:
            raise ValueError(
                f"JWT_SECRET debe tener al menos {LARGO_MINIMO_SECRETO_JWT} caracteres "
                f"(tiene {len(valor)})."
            )
        return valor

    @property
    def database_url_sync(self) -> str:
        return f"postgresql+psycopg2://{self.DB_USER}:{self.DB_PASSWORD}@{self.DB_HOST}:{self.DB_PORT}/{self.DB_NAME}"

    model_config = {"env_file": ".env", "env_file_encoding": "utf-8", "extra": "allow"}


settings = Settings()
