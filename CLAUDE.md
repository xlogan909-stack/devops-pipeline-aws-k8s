# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository overview

This repo actually contains **two unrelated projects**:

1. **Root project (`/`, `backend/`)** — a small "Weather & Tasks" full-stack demo (package.json name is `dev-ops`) used to practice a Docker Hub + Jenkins + Docker Compose deployment pipeline. Frontend is React/Vite, backend is Express/MySQL.
2. **`project-2/`** — a standalone recipe-finder app (React + TypeScript + Vite, Spoonacular API) with its **own nested git repository** (`git@github.com:xlogan909-stack/project-2.git`, own remote/history, separate from this repo's git). It is not a submodule — it's just a plain nested `.git` folder. Treat it as an independent codebase: run its commands from inside `project-2/`, and don't assume changes there are tracked by the outer repo.

## Root project: Weather & Tasks app

### Commands (run from repo root)
- `npm run dev` — start Vite dev server (frontend only, port 5173)
- `npm run build` — production build
- `npm run lint` — ESLint (flat config, `eslint.config.js`)
- `npm run preview` — preview production build
- Backend: `cd backend && npm start` — runs `node index.js` (Express API, port 5000), requires a reachable MySQL instance
- No test suite exists for the frontend or backend in this project.

### Architecture
- `src/App.jsx` is the entire frontend: a single component combining a geolocation-based weather widget (calls Open-Meteo + Nominatim directly from the browser, no backend involved) and a todo list backed by the Express API.
- Frontend talks to the backend via `VITE_API_URL` (`.env`), defaulting to `http://localhost:5000`.
- `backend/index.js` is a single-file Express API (`/api/todos` CRUD) using `mysql2/promise`. It retries the DB connection up to 10 times on startup (`connectDB`) since MySQL takes time to become ready in Compose, and auto-creates the `todos` table if missing.
- Styling uses Tailwind v4 via `@tailwindcss/vite`; the Vite config also wires up the React Compiler through `@rolldown/plugin-babel` (`reactCompilerPreset`) — keep both plugins if touching `vite.config.js`.
- `Dockerfile` (root) builds a **dev-mode** frontend container (`npm run dev -- --host`, port 5173) — it does not match the production port (80) that `docker-compose.yml`'s `frontend` service expects, since that service instead pulls a prebuilt image from Docker Hub. Don't assume the root Dockerfile is what's deployed by Compose/Jenkins.
- `backend/Dockerfile` is a standard Node 20-alpine image running `node index.js` on port 5000.

### Deployment pipeline (Jenkins + Docker Compose)
- `docker-compose.yml` defines three services: `mysql` (8.0), `backend` (`todo-backend`), `frontend` (`react-app`), on a shared `app-network` bridge, with `mysql`/`backend` healthchecks gating startup order.
- Images for `backend`/`frontend` are pulled from Docker Hub as `${DOCKER_HUB_USER}/backend:${BACKEND_VERSION}` / `${DOCKER_HUB_USER}/frontend:${FRONTEND_VERSION}` — they are built/pushed elsewhere, not by this Compose file.
- `Jenkinsfile` pipeline: logs into Docker Hub using the `dockerhub-creds` credential, pulls both images, materializes `.env` from the `env-file` Jenkins credential, runs `docker compose up -d --remove-orphans`, then health-checks that `todo-backend`/`react-app`/`mysql` are up. On failure it runs `docker compose down`; it always logs out of Docker Hub and deletes the local `.env` afterward.
- Required env vars at deploy time: `MYSQL_ROOT_PASSWORD`, `MYSQL_DATABASE`, `DOCKER_HUB_USER`, `FRONTEND_VERSION`, `BACKEND_VERSION`.

## `project-2/`: Recipe app

### Commands (run from `project-2/`)
- `npm run dev` — Vite dev server
- `npm run build` — `tsc -b && vite build`
- `npm run lint` — ESLint
- `npm test` — run Vitest suite once (`vitest run`)
- `npm run test:watch` — Vitest watch mode
- `npm run test:coverage` — Vitest with coverage
- `npm run test:changed` — Vitest against files changed since `HEAD~1`
- To run a single test file: `npx vitest run src/test/components/Header.test.tsx`
- `npm run deploy` — builds, then syncs `dist/` to `s3://recipe-app-2024/` (`ap-south-1`) via AWS CLI; requires AWS credentials configured locally
- Requires `VITE_SPOONACULAR_API_KEY` in `.env` (see `.env.example`) to hit the Spoonacular recipe API

### Architecture
- Routing lives in `src/pages/Pages.tsx` (React Router): `Home`, `Cuisine`, `Searched`, and `Recipe` pages, all wrapped by a persistent `Header`/`Search`/`Category` layout.
- Recipe data shapes are centralized in `src/types/recipe.ts` (`Recipe`, `Ingredient`, `AnalyzedInstruction`, `RecipeResult`, `SearchResults`, `RandomResults`) — these mirror the Spoonacular API response shapes, so update them if API calls change.
- Tests live under `src/test/` (mirroring `components/` and `pages/`), with shared fixtures in `src/test/mocks/data.ts` and Testing Library setup in `src/test/setup.ts`. Test environment is `jsdom` (configured in `vite.config.ts`'s `test` block, not a separate Vitest config).
- Uses MUI + Emotion for some components, Framer Motion for animation, and `@splidejs/react-splide` for carousels.
- `Dockerfile` here is a multi-stage build: stage 1 builds the app with `VITE_SPOONACULAR_API_KEY` as a build ARG, stage 2 is an `amazon/aws-cli` image that `s3 sync`s the built `dist/` to the same S3 bucket as `npm run deploy` — i.e. there are two independent ways to deploy this app (local script vs. Docker), keep them in sync if changing the bucket/region.
