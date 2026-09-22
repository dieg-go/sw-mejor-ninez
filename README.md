# SW Mejor Niñez

Decision Support System for Chilean child protective services.
Monorepo: Next.js 16 frontend + FastAPI backend + PostgreSQL 17.

## Quickstart

```bash
docker compose up -d --build    # http://localhost:3000
```

This starts all three services (db, backend, frontend), runs migrations, and seeds sample data. Access the app at `http://localhost:3000` and the API at `http://localhost:8000`.

Default admin: `admin@mejorninez.cl` / `admin123`

## Structure

```
frontend/    Next.js 16.2 (App Router, TypeScript, Tailwind CSS v4, shadcn/ui)
backend/     FastAPI 0.115 (async, SQLModel, Pydantic v2, Alembic)
```

## Prerequisites

- Docker (for full-stack development)
- Node.js 20+ / pnpm 10+ (for local frontend development)
- Python 3.12+ (for local backend development)

## Commands

| What | Command | Working dir |
|------|---------|-------------|
| Build | `pnpm build` | `frontend/` |
| Lint | `pnpm lint` | `frontend/` |
| Backend tests | `docker compose --profile test run --rm backend-tests` | `.` |
| Backup now | `docker compose run --rm ops backup` | `.` |
| Backup status | `docker compose run --rm ops status` | `.` |
| Verify a backup restores | `docker compose run --rm ops verify` | `.` |
| Restore (clean DB only) | `docker compose run --rm ops restore --target-db <db> --confirm DESTRUIR:<db> --with-uploads` | `.` |
| Seed DB | `python seed.py` | `backend/` |
| Create migration | `python -m alembic revision --autogenerate -m "desc"` | `backend/` |
| Apply migrations | `python -m alembic upgrade head` | `backend/` |

## Backups

Backups cover the database **and** the uploaded documents (the `/uploads` volume),
because the database only stores paths to them. Each run writes a stamped
directory under `backups/` with a `pg_dump`, a tarball of the uploads, SHA-256
sums and a manifest; `ops verify` restores it for real into a scratch database and
fails if the content does not match. Full runbook, including how to schedule it and
the data-protection rules (Ley 19.628): `ops/README.md`.

```bash
docker compose run --rm ops backup     # produce un respaldo
docker compose run --rm ops status     # ¿hay uno reciente? (exit 1 si no)
docker compose run --rm ops verify     # ¿se restaura de verdad?
```

**`backups/` holds data of children: never commit it, never copy it to personal
cloud storage.** It is gitignored.

## Local development (faster iteration)

Run just the database in Docker, then backend and frontend locally with hot-reload:

```bash
# Terminal 1: DB only
docker compose up -d db

# Terminal 2: Backend (requires Python venv + dependencies)
cd backend
uvicorn main:app --reload    # http://localhost:8000

# Terminal 3: Frontend
cd frontend
pnpm install
pnpm dev                     # http://localhost:3000
```

Or use `dev.ps1` (Windows) to launch DB + backend + frontend in separate windows.

## Tech Stack

- **Frontend**: Next.js 16.2, React 19, Tailwind CSS v4, shadcn/ui, next-themes, pnpm
- **Backend**: FastAPI 0.115, SQLModel 0.0.22, Pydantic v2, Alembic 1.14
- **DB**: PostgreSQL 17 (Alpine), exposed on port **5432** locally
- **Auth**: JWT-based (bcrypt + python-jose), 8-hour token expiry
- **Infra**: Docker Compose — three long-running services (db, backend, frontend) plus two ephemeral
  ones that only run when invoked: `ops` (backups, profile `ops`) and `backup-tests` (backup drill,
  profile `test`)
