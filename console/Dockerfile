# The station console: a FastAPI service that serves the built React app
# and calls the station's API on the browser's behalf.
#
# Stage 1 builds the app; stage 2 carries only the service, the app's
# static files, and nothing to build them with.
FROM node:22-alpine AS app
WORKDIR /app
COPY console/frontend/package.json console/frontend/package-lock.json ./
RUN npm ci --silent
COPY console/frontend/ ./
RUN npm run build

FROM python:3.12-slim AS service
WORKDIR /srv
COPY --from=ghcr.io/astral-sh/uv:latest /uv /uvx /bin/
COPY console/backend/pyproject.toml console/backend/uv.lock ./
RUN uv sync --frozen --no-dev --no-install-project
COPY console/backend/ ./
RUN uv sync --frozen --no-dev
COPY --from=app /app/dist ./dist
RUN groupadd -r console --gid 10002 && useradd -r -g console -u 10002 -d /nonexistent console \
    && chown -R console:console /srv
USER console
ENV STATION_STATIC_DIR=/srv/dist \
    PORT=8200
EXPOSE 8200
# The virtualenv is built; uv itself is not needed to run it, and on a
# read-only filesystem it would fail for want of a cache directory.
ENV UV_NO_CACHE=1 \
    PATH="/srv/.venv/bin:${PATH}"
CMD ["uvicorn", "app.main:create_app", "--factory", "--host", "0.0.0.0", "--port", "8200"]
