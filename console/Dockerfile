# The station console: a FastAPI service that serves the built React app
# and calls the station's API on the browser's behalf.
#
# Stage 1 builds the app; stage 2 carries only the service, the app's
# static files, and nothing to build them with.
# The base images can be replaced at build time, for a host that cannot
# reach Docker Hub and keeps its own copies:
#   docker compose build --build-arg NODE_IMAGE=... --build-arg PYTHON_IMAGE=...
ARG NODE_IMAGE=node:22-alpine
ARG PYTHON_IMAGE=python:3.12-slim
ARG UV_IMAGE=ghcr.io/astral-sh/uv:latest
# Package mirrors, for a host far from PyPI and npm. Unset, the build
# uses the public registries.
ARG NPM_REGISTRY=
ARG PIP_INDEX_URL=

# A stage that is only the image the uv binary is copied from: COPY's
# --from cannot take a build argument, but it can take a stage.
FROM ${UV_IMAGE} AS uv

FROM ${NODE_IMAGE} AS app
WORKDIR /app
COPY console/frontend/package.json console/frontend/package-lock.json ./
RUN if [ -n "$NPM_REGISTRY" ]; then npm config set registry "$NPM_REGISTRY"; fi \
    && npm ci --silent
COPY console/frontend/ ./
RUN npm run build

FROM ${PYTHON_IMAGE} AS service
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg && apt-get clean && rm -rf /var/lib/apt/lists/*
WORKDIR /srv
COPY --from=uv /uv /uvx /bin/
COPY console/backend/pyproject.toml console/backend/uv.lock ./
RUN if [ -n "$PIP_INDEX_URL" ]; then export UV_INDEX_URL="$PIP_INDEX_URL"; fi \
    && uv sync --frozen --no-dev --no-install-project
COPY console/backend/ ./
RUN if [ -n "$PIP_INDEX_URL" ]; then export UV_INDEX_URL="$PIP_INDEX_URL"; fi \
    && uv sync --frozen --no-dev
COPY scripts/install-agent.py scripts/station-edge.py scripts/agent-runner.py /srv/scripts/
COPY --from=app /app/dist ./dist
RUN groupadd -r console --gid 10002 && useradd -r -g console -u 10002 -d /nonexistent console \
    && mkdir -p /srv/state && chown -R console:console /srv
USER console
ENV STATION_STATIC_DIR=/srv/dist \
    PORT=8200
EXPOSE 8200
# The virtualenv is built; uv itself is not needed to run it, and on a
# read-only filesystem it would fail for want of a cache directory.
ENV UV_NO_CACHE=1 \
    PATH="/srv/.venv/bin:${PATH}"
CMD ["uvicorn", "app.main:create_app", "--factory", "--host", "0.0.0.0", "--port", "8200"]
