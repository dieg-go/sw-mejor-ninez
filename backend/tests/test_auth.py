"""Pruebas de autenticacion: ``POST /api/auth/login`` y ``GET /api/auth/me``."""

from __future__ import annotations

import uuid
from datetime import datetime, timedelta, timezone

import pytest
from httpx import AsyncClient
from jose import jwt
from pydantic import ValidationError
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import (
    SECRETO_JWT_DE_EJEMPLO,
    SECRETO_JWT_DE_PLANTILLA,
    SECRETOS_JWT_PROHIBIDOS,
    Settings,
    settings,
)
from app.core.security import hash_password
from app.models.usuario import Usuario
from tests.conftest import ADMIN_EMAIL, ADMIN_PASSWORD


def _token_expirado(sub: str) -> str:
    payload = {
        "sub": sub,
        "email": "expirado@mejorninez.cl",
        "exp": datetime.now(timezone.utc) - timedelta(minutes=5),
    }
    return jwt.encode(payload, settings.JWT_SECRET, algorithm=settings.JWT_ALGORITHM)


def _token_firmado_con_otro_secreto(sub: str) -> str:
    payload = {
        "sub": sub,
        "email": "falso@mejorninez.cl",
        "exp": datetime.now(timezone.utc) + timedelta(hours=1),
    }
    return jwt.encode(payload, "secreto-incorrecto", algorithm=settings.JWT_ALGORITHM)


# ── Login ────────────────────────────────────────────────────────────────────


async def test_login_exitoso_devuelve_token_bearer(client: AsyncClient):
    res = await client.post(
        "/api/auth/login", json={"email": ADMIN_EMAIL, "password": ADMIN_PASSWORD}
    )
    assert res.status_code == 200, res.text
    cuerpo = res.json()
    assert cuerpo["token_type"] == "bearer"
    assert cuerpo["access_token"]


async def test_login_no_expone_el_hash_de_la_password(client: AsyncClient):
    res = await client.post(
        "/api/auth/login", json={"email": ADMIN_EMAIL, "password": ADMIN_PASSWORD}
    )
    assert "hashed_password" not in res.text
    assert "password" not in res.json()


async def test_el_token_contiene_sub_email_y_una_expiracion_de_ocho_horas(
    client: AsyncClient,
):
    res = await client.post(
        "/api/auth/login", json={"email": ADMIN_EMAIL, "password": ADMIN_PASSWORD}
    )
    claims = jwt.decode(
        res.json()["access_token"], settings.JWT_SECRET, algorithms=[settings.JWT_ALGORITHM]
    )

    assert claims["email"] == ADMIN_EMAIL
    uuid.UUID(claims["sub"])  # el sub debe ser un UUID valido

    exp = datetime.fromtimestamp(claims["exp"], tz=timezone.utc)
    delta = exp - datetime.now(timezone.utc)
    esperado = timedelta(minutes=settings.JWT_EXPIRE_MINUTES)
    assert timedelta(hours=7, minutes=50) < delta <= esperado
    assert settings.JWT_EXPIRE_MINUTES == 480


async def test_login_con_password_incorrecta_devuelve_401(client: AsyncClient):
    res = await client.post(
        "/api/auth/login", json={"email": ADMIN_EMAIL, "password": "no-es-la-password"}
    )
    assert res.status_code == 401
    assert res.json()["detail"] == "Email o contraseña incorrectos"


async def test_login_con_email_inexistente_devuelve_401(client: AsyncClient):
    res = await client.post(
        "/api/auth/login", json={"email": "nadie@mejorninez.cl", "password": "x"}
    )
    assert res.status_code == 401
    assert res.json()["detail"] == "Email o contraseña incorrectos"


async def test_login_sin_campos_requeridos_devuelve_422(client: AsyncClient):
    res = await client.post("/api/auth/login", json={"email": ADMIN_EMAIL})
    assert res.status_code == 422


async def test_login_de_usuario_inactivo_devuelve_403(
    client: AsyncClient, db_session: AsyncSession
):
    inactivo = Usuario(
        email=f"inactivo-{uuid.uuid4().hex[:8]}@mejorninez.cl",
        hashed_password=hash_password("secreta123"),
        nombre="Usuario Inactivo",
        is_active=False,
    )
    db_session.add(inactivo)
    await db_session.commit()

    res = await client.post(
        "/api/auth/login", json={"email": inactivo.email, "password": "secreta123"}
    )
    assert res.status_code == 403
    assert res.json()["detail"] == "Usuario inactivo"


async def test_login_no_distingue_entre_email_y_password_incorrectos(client: AsyncClient):
    """No debe filtrarse si el email existe (enumeracion de usuarios)."""
    inexistente = await client.post(
        "/api/auth/login", json={"email": "nadie@mejorninez.cl", "password": "x"}
    )
    mala_password = await client.post(
        "/api/auth/login", json={"email": ADMIN_EMAIL, "password": "mala"}
    )
    assert inexistente.status_code == mala_password.status_code == 401
    assert inexistente.json() == mala_password.json()


# ── /me ──────────────────────────────────────────────────────────────────────


async def test_me_devuelve_el_usuario_autenticado(
    client: AsyncClient, auth_headers: dict[str, str]
):
    res = await client.get("/api/auth/me", headers=auth_headers)
    assert res.status_code == 200
    cuerpo = res.json()
    assert cuerpo["email"] == ADMIN_EMAIL
    assert cuerpo["is_active"] is True
    assert "hashed_password" not in cuerpo


async def test_me_sin_header_devuelve_403(client: AsyncClient):
    res = await client.get("/api/auth/me")
    assert res.status_code == 403


async def test_me_con_token_basura_devuelve_401(
    client: AsyncClient, token: str
):
    res = await client.get("/api/auth/me", headers={"Authorization": "Bearer no-es-un-jwt"})
    assert res.status_code == 401
    assert res.json()["detail"] == "Token inválido o expirado"


async def test_me_con_token_expirado_devuelve_401(
    client: AsyncClient, db_session: AsyncSession
):
    usuario = Usuario(
        email=f"expira-{uuid.uuid4().hex[:8]}@mejorninez.cl",
        hashed_password=hash_password("secreta123"),
    )
    db_session.add(usuario)
    await db_session.commit()

    res = await client.get(
        "/api/auth/me", headers={"Authorization": f"Bearer {_token_expirado(str(usuario.id_usuario))}"}
    )
    assert res.status_code == 401


async def test_me_con_token_firmado_con_otro_secreto_devuelve_401(
    client: AsyncClient, db_session: AsyncSession
):
    usuario = Usuario(
        email=f"firma-{uuid.uuid4().hex[:8]}@mejorninez.cl",
        hashed_password=hash_password("secreta123"),
    )
    db_session.add(usuario)
    await db_session.commit()

    res = await client.get(
        "/api/auth/me",
        headers={"Authorization": f"Bearer {_token_firmado_con_otro_secreto(str(usuario.id_usuario))}"},
    )
    assert res.status_code == 401


async def test_me_con_usuario_inexistente_devuelve_401(client: AsyncClient):
    """Token bien firmado pero cuyo usuario ya no existe."""
    from app.core.security import create_access_token

    token_huerfano = create_access_token(uuid.uuid4(), "fantasma@mejorninez.cl")
    res = await client.get(
        "/api/auth/me", headers={"Authorization": f"Bearer {token_huerfano}"}
    )
    assert res.status_code == 401
    assert res.json()["detail"] == "Usuario no encontrado o inactivo"


async def test_me_con_usuario_desactivado_devuelve_401(
    client: AsyncClient, db_session: AsyncSession
):
    """El usuario existe pero fue desactivado despues de emitir el token."""
    from app.core.security import create_access_token

    usuario = Usuario(
        email=f"baja-{uuid.uuid4().hex[:8]}@mejorninez.cl",
        hashed_password=hash_password("secreta123"),
        is_active=True,
    )
    db_session.add(usuario)
    await db_session.commit()

    token_previo = create_access_token(usuario.id_usuario, usuario.email)

    usuario.is_active = False
    db_session.add(usuario)
    await db_session.commit()

    res = await client.get("/api/auth/me", headers={"Authorization": f"Bearer {token_previo}"})
    assert res.status_code == 401
    assert res.json()["detail"] == "Usuario no encontrado o inactivo"


async def test_me_con_token_sin_sub_devuelve_401(client: AsyncClient):
    sin_sub = jwt.encode(
        {"email": ADMIN_EMAIL, "exp": datetime.now(timezone.utc) + timedelta(hours=1)},
        settings.JWT_SECRET,
        algorithm=settings.JWT_ALGORITHM,
    )
    res = await client.get("/api/auth/me", headers={"Authorization": f"Bearer {sin_sub}"})
    assert res.status_code == 401
    assert res.json()["detail"] == "Token inválido"


# ── El secreto por defecto no debe poder forjar tokens ───────────────────────
#
# `JWT_SECRET` tenia el valor `cambiar-en-produccion-secreto-jwt` hardcodeado como
# default y nada lo sobrescribia, asi que el stack real firmaba con un valor
# publicado en el repositorio. Estas pruebas fijan el cierre de ese agujero: el
# valor de ejemplo ya no sirve, la app se niega a arrancar sin secreto, y un
# token forjado con el valor viejo es rechazado.


async def test_un_token_forjado_con_el_secreto_publicado_es_rechazado(
    client: AsyncClient, db_session: AsyncSession
):
    """El ataque exacto: firmar un token con el default del repo y usarlo.

    Antes esto devolvia 200 con los datos de un NNA real, sin conocer ninguna
    contrasena. Ahora la firma no valida contra el secreto efectivo.
    """
    victima = Usuario(
        email=f"victima-{uuid.uuid4().hex[:8]}@mejorninez.cl",
        hashed_password=hash_password("secreta123"),
    )
    db_session.add(victima)
    await db_session.commit()

    token_forjado = jwt.encode(
        {
            "sub": str(victima.id_usuario),
            "email": victima.email,
            "exp": datetime.now(timezone.utc) + timedelta(hours=1),
        },
        SECRETO_JWT_DE_EJEMPLO,
        algorithm=settings.JWT_ALGORITHM,
    )

    res = await client.get(
        "/api/nna", headers={"Authorization": f"Bearer {token_forjado}"}
    )
    assert res.status_code == 401, "el secreto publicado permite forjar tokens"
    assert res.json()["detail"] == "Token inválido o expirado"


def test_el_secreto_efectivo_no_es_ningun_valor_publicado():
    """Red de seguridad: el stack en ejecucion no firma con un valor del repo."""
    assert settings.JWT_SECRET not in SECRETOS_JWT_PROHIBIDOS
    assert len(settings.JWT_SECRET) >= 32


def test_la_configuracion_rechaza_el_secreto_de_ejemplo():
    with pytest.raises(ValidationError):
        Settings(JWT_SECRET=SECRETO_JWT_DE_EJEMPLO, _env_file=None)


def test_la_configuracion_rechaza_el_placeholder_de_la_plantilla():
    """Copiar `.env.example` sin editarlo no debe dejar la app forjable."""
    with pytest.raises(ValidationError):
        Settings(JWT_SECRET=SECRETO_JWT_DE_PLANTILLA, _env_file=None)


def test_la_configuracion_rechaza_un_secreto_corto():
    with pytest.raises(ValidationError):
        Settings(JWT_SECRET="corto", _env_file=None)


@pytest.mark.parametrize("escenario", ["falta", "vacio"])
def test_la_configuracion_falla_sin_un_secreto_utilizable(
    monkeypatch: pytest.MonkeyPatch, escenario: str
):
    """Sin default: la app no arranca en vez de usar un valor por defecto.

    Se cubren los dos modos de "no hay secreto": la variable ausente (compose
    interpola `${JWT_SECRET:-}` cuando falta el `.env`, asi que llega vacia) y la
    variable presente pero vacia. El primero falla por campo requerido; el
    segundo, por el largo minimo. Los dos deben impedir el arranque.
    """
    monkeypatch.delenv("JWT_SECRET", raising=False)
    if escenario == "vacio":
        monkeypatch.setenv("JWT_SECRET", "")
    with pytest.raises(ValidationError):
        Settings(_env_file=None)


def test_la_configuracion_acepta_un_secreto_generado():
    generado = "v" * 43
    config = Settings(JWT_SECRET=generado, _env_file=None)
    assert config.JWT_SECRET == generado

