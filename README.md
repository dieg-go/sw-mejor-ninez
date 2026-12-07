# SW Mejor Niñez — RLP-PER Integrated Case Management System

<p align="center">
  <strong>Full-Stack Clinical &amp; Legal Decision Support System for Chilean Child Protective Services</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Next.js-16.2-000000?style=flat-square&logo=nextdotjs" alt="Next.js 16.2" />
  <img src="https://img.shields.io/badge/React-19-61DAFB?style=flat-square&logo=react&logoColor=black" alt="React 19" />
  <img src="https://img.shields.io/badge/TypeScript-5-3178C6?style=flat-square&logo=typescript&logoColor=white" alt="TypeScript" />
  <img src="https://img.shields.io/badge/FastAPI-0.115-009688?style=flat-square&logo=fastapi&logoColor=white" alt="FastAPI 0.115" />
  <img src="https://img.shields.io/badge/PostgreSQL-17-4169E1?style=flat-square&logo=postgresql&logoColor=white" alt="PostgreSQL 17" />
  <img src="https://img.shields.io/badge/Docker-Compose-2496ED?style=flat-square&logo=docker&logoColor=white" alt="Docker Compose" />
  <img src="https://img.shields.io/badge/Tests-1%2C090%20Passing-22C55E?style=flat-square" alt="1090 Tests" />
</p>

---

## Overview

**SW Mejor Niñez** is a full-stack web platform built to support psychologists, social workers, and legal teams operating in early-childhood residential protection programs (*RLP-PER*, ages 0–6) under Chile's National Specialized Protection Service for Children and Adolescents (*Servicio Nacional de Protección Especializada a la Niñez y Adolescencia — "Mejor Niñez"*).

### The Problem
In residential protection centers, multidisciplinary teams manage complex, time-sensitive legal and clinical workflows across fragmented paper folders, disconnected spreadsheets, manual psychometric scoring against printed reference tables (*baremos*), and manual postal tracking. Delays in scoring assessments or missing judicial deadlines directly prolong a child's institutionalization.

### The Solution
This project replaces passive document storage with an **Active Digital Case File** (*Expediente Digital Activo*):
- **Unified 360° Case View**: Consolidates 13 legal, clinical, health, educational, and family domains into a single reactive dashboard with real-time completion status.
- **Automated Psychometric Scoring**: Implements deterministic scoring pipelines for standardized Chilean and international instruments (**E2P**, **NCFAS**, **PMF**), eliminating manual calculation errors.
- **Legal Deadline & Family Clearance Tracking**: Digitizes the 3-step *Despeje Familiar* workflow, automatically tracking 30-day and 15-day certified-mail statutory windows.
- **ML-Ready Relational Foundation**: Built on a normalized PostgreSQL schema in Python/FastAPI so future supervised ML risk-classification models can consume structured clinical data natively.

---

## Screenshots

### 360° Unified Case File & Case Versioning
Consolidates intake records, required legal documents, clinical assessments, health/school history, and protection-network timelines into a single view with multi-case (`Caso`) switching.

![360° Unified Case File](docs/screenshots/case-file-360.png)

### Automated E2P Psychometric Assessment
Automatically selects the correct E2P questionnaire from 8 age-band versions based on the child's age, scores Likert responses against normative *baremo* tables, and classifies caregiver capacity (*Riesgo*, *Monitoreo*, *Óptimo*).

![E2P Psychometric Assessment](docs/screenshots/e2p-assessment.png)

### Guided 3-Step Family Search & Clearance (*Despeje Familiar*)
Tracks Civil Registry 3-generation lineage (*Informe de Hijo*), extended-family mapping, certified-mail delivery codes, and automated 30-day / 15-day legal deadline alerts.

![Family Search and Clearance](docs/screenshots/family-clearance.png)

### 5-Step Case Intake Wizard
Streamlines dense child-intake workflows (demographics, court order, mandatory documents, protection history, and review) into a single guided flow.

![5-Step Case Intake Wizard](docs/screenshots/intake-wizard.png)

---

## Key Engineering Highlights

| Area | Implementation Details |
| :--- | :--- |
| **Domain-Driven Data Model** | Normalized PostgreSQL 17 schema across **20 SQLModel modules** using **UUID primary keys** on all entities to prevent ID enumeration, composite foreign keys for `Caso` scoping, and **Alembic** migrations verified against model drift (`alembic check`). |
| **Async REST API** | **FastAPI 0.115** backend organized into **18 route modules** covering **123 API operations** with separate Pydantic v2 schemas (`Base` / `Create` / `Update` / `Read`), automatic OpenAPI docs, and `409 Conflict` guards on closed cases. |
| **Clinical Scoring Engine** | Normalized `RespuestaE2P` / `PuntajeE2P` storage with a 3-stage scoring pipeline (age-band selection across 8 ranges, Likert normalization, and `BaremoE2P` decile/zone lookup), plus **NCFAS** (`-3` to `+2` across intake/mid/closure) and **PMF** support. |
| **Security & Privacy (Ley 19.628)** | Stateless **JWT** authentication (`bcrypt` + `python-jose`) with **fail-closed `JWT_SECRET` validation** (refuses startup if missing, weak, or using example defaults). Attachments under `/uploads/*` are served behind `get_current_user` with UUID+extension allowlists and streamed via authenticated `fetch` blobs on the client. |
| **Verified Backup & Restore (`ops/`)** | POSIX shell operational suite (`backup`, `status`, `verify`, `restore`) producing `pg_dump` (`--format=custom`) + `/uploads` tarballs, `SHA256SUMS` completion markers, manifest row-count checks, and automated restore drills into scratch databases. |
| **Automated Testing** | **1,090 tests** across the stack: **856 backend tests** (`pytest` running in Docker against isolated throwaway DBs, covering API operations, scoring, migrations, and seeding) + **234 frontend tests** (`Vitest` + React Testing Library). |

---

## Architecture

```mermaid
flowchart LR
    Client["Next.js 16.2 + React 19<br/>Tailwind CSS v4 · shadcn/ui<br/>(28 App Router Views)"]
    API["FastAPI 0.115 Async API<br/>JWT Auth · E2P/NCFAS/PMF Engine<br/>(18 Route Modules · 123 Operations)"]
    DB[("PostgreSQL 17<br/>Normalized Schema · UUID PKs<br/>Alembic Migrations")]
    Vol[("Protected /uploads Volume<br/>Authenticated File Serving")]
    Ops["Ops Container (ops/)<br/>pg_dump + tar + SHA256SUMS<br/>Automated Restore Drills"]

    Client -- "REST / JSON + Bearer JWT" --> API
    API -- "SQLModel / AsyncPG" --> DB
    API -- "UUID-allowlisted I/O" --> Vol
    Ops -- "Backup & Verify" --> DB
    Ops -- "Archive & Verify" --> Vol
```

<details>
<summary><strong>View Entity-Relationship Diagram (PostgreSQL Schema)</strong></summary>

![Entity-Relationship Diagram](erd-sw-mejor-ninez.pgerd.png)

</details>

---

## Tech Stack

- **Frontend**: Next.js 16.2 (App Router), React 19, TypeScript, Tailwind CSS v4, shadcn/ui, next-themes, pnpm
- **Backend**: Python 3.12, FastAPI 0.115 (async), SQLModel 0.0.22, Pydantic v2, Alembic 1.14
- **Database**: PostgreSQL 17 (Alpine)
- **Auth & Security**: JWT (`python-jose`), `bcrypt`, fail-closed secret validation, authenticated file endpoints
- **Testing**: `pytest` (856 tests in Docker), `Vitest` + React Testing Library (234 tests)
- **Infrastructure**: Docker Compose (`db`, `backend`, `frontend`, plus ephemeral `ops` and `test` profile services)

---

## Quickstart (Docker)

1. **Configure environment variables** (the backend intentionally refuses to start without a strong `JWT_SECRET`):
   ```bash
   cp .env.example .env
   python -c "import secrets; print(secrets.token_urlsafe(48))"
   # Paste the generated value as JWT_SECRET in .env
   ```

2. **Build and launch the full stack**:
   ```bash
   docker compose up -d --build
   ```
   This starts PostgreSQL, runs Alembic migrations, seeds sample data, and serves:
   - **Frontend**: `http://localhost:3000`
   - **API & Swagger Docs**: `http://localhost:8000/docs`

   > **Demo credentials:** `admin@mejorninez.cl` / `admin123`

---

## Running Tests & Operations

```bash
# Backend test suite (856 tests in isolated Docker DBs)
docker compose --profile test run --rm backend-tests

# Frontend test suite (234 tests via Vitest)
cd frontend && pnpm test

# Frontend production build & typecheck
cd frontend && pnpm build

# Create a verified backup (DB + /uploads + SHA-256 manifest)
docker compose run --rm ops backup

# Run a real restore verification drill into a scratch DB
docker compose run --rm ops verify
```

---

## Project Structure

```text
sw-mejor-ninez/
├── backend/
│   ├── app/
│   │   ├── api/routes/      # 18 domain route modules (123 API operations)
│   │   ├── core/            # Settings, async DB engine, JWT security
│   │   ├── data/            # E2P, PMF, and NCFAS normative JSON datasets
│   │   ├── models/          # 20 SQLModel table modules (UUID PKs, Caso scoping)
│   │   ├── schemas/         # Pydantic v2 request/response schemas
│   │   └── services/        # Business logic & automated scoring pipelines
│   ├── migrations/          # Chained Alembic migrations
│   ├── tests/               # 856 pytest integration & unit tests
│   └── seed.py              # Idempotent database seeder
├── frontend/
│   ├── src/app/             # 28 App Router pages (360° case file, wizard, instruments)
│   ├── src/components/ui/   # shadcn/ui component library
│   ├── src/lib/api.ts       # Typed API client & authenticated blob downloads
│   └── tests/               # 234 Vitest unit & component tests
├── ops/                     # POSIX sh backup, restore, verify & status scripts
├── docs/screenshots/        # Application UI screenshots
├── TESTING.md               # Test suite documentation & coverage inventory
└── docker-compose.yml       # Multi-service orchestration
```

---

## Project Context & Roadmap

Originally developed as a Computer Engineering capstone project (*Proyecto de Título, Pontificia Universidad Católica de Valparaíso — 2026*) in collaboration with RLP-PER residential teams, and subsequently hardened with automated testing, multi-case (`Caso`) versioning, security fixes, and verified backup/restore tooling.

**Production Roadmap:**
- [x] Normalized relational data model, 360° case file UI, and automated E2P/NCFAS/PMF scoring
- [x] Fail-closed JWT configuration & authenticated `/uploads` serving
- [x] End-to-end test suite (1,090 tests) & verified backup/restore drills (`ops/`)
- [ ] HTTPS / custom-domain deployment & configurable CORS
- [ ] Role-based access control (RBAC) & case audit trail
- [ ] Automated PDF generation for Family Court progress reports
- [ ] Supervised ML risk-classification model consuming the structured PostgreSQL dataset
