# ============================================================================
# playsense - multi-stage Dockerfile
#
#   docker compose build api        -> target backend
#   docker compose build frontend   -> target frontend
#   docker compose up --build       -> both
# ============================================================================
# syntax=docker/dockerfile:1

# ---- Base: Python with backend deps ----
FROM python:3.12-slim AS base
ENV PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    WORKER_CONCURRENCY=4
WORKDIR /app
RUN apt-get update \
    && apt-get install -y --no-install-recommends curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*
COPY backend/requirements.txt ./requirements.txt
RUN pip install --no-cache-dir -r requirements.txt
COPY backend/ ./backend

# ---- Target: backend API server ----
# Runs as an unprivileged user (uid/gid 1000). /data (SQLite) and /spotify-tracker (credentials.json) are the only paths it
# writes; bind-mount or volume-mount them writable by uid 1000 (e.g. `chown -R 1000:1000 data`). With a read-only root
# filesystem, also give it a writable /tmp.
FROM base AS backend
EXPOSE 8000
RUN groupadd --gid 1000 playsense \
    && useradd --uid 1000 --gid 1000 --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin playsense \
    && mkdir -p /data /spotify-tracker \
    && chown 1000:1000 /data /spotify-tracker
ENV DATABASE_URL="sqlite:////data/playsense.db"
WORKDIR /app/backend
USER 1000:1000
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]

# ---- Stage: build the React SPA ----
FROM node:20-bookworm AS frontend-build
WORKDIR /build
COPY docker/frontend/package.json docker/frontend/package-lock.json* ./
RUN npm install --ignore-scripts
COPY docker/frontend/ ./
RUN npx tsc --noEmit && npm run build

# ---- Target: nginx serving the SPA + proxying /api ----
# Runs as the image's unprivileged nginx user (uid 101) on port 8080 (not 80: no privileged port, no capabilities needed).
# The full nginx.conf keeps every writable path (pid, temp dirs) in /tmp, so a read-only root filesystem works when /tmp is
# writable. The proxy target is the hostname "api" (port 8000).
FROM nginx:1.27-alpine AS frontend
COPY docker/frontend/nginx.conf /etc/nginx/nginx.conf
COPY --from=frontend-build /build/dist /usr/share/nginx/html
EXPOSE 8080
USER 101:101
CMD ["nginx", "-g", "daemon off;"]