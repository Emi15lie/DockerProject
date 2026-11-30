# syntax=docker/dockerfile:1.7

# Frozen by the semester version manifest. Students may override this build
# argument only with another instructor-approved digest.
ARG PYTHON_IMAGE=python:3.12-slim@sha256:44ff437bba879d4941b710a369a8f19266aea34b29002807f0c487fabc9eec9b

# ==========================================
# ÉTAPE 1 : Builder (Installation dépendances)
# ==========================================
FROM ${PYTHON_IMAGE} AS builder

ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1 \
    PYTHONDONTWRITEBYTECODE=1

WORKDIR /build

COPY requirements.txt ./

# Build-kit mount ou installation isolée des dépendances verrouillées
RUN pip install --require-hashes --target=/install -r requirements.txt

# ==========================================
# ÉTAPE 2 : Runtime (Image finale minimale)
# ==========================================
FROM ${PYTHON_IMAGE} AS runtime

# Arguments de build configurables pour les métadonnées OCI
ARG APP_VERSION=1.0.0
ARG GIT_SHA=unknown
ARG SOURCE_URL=https://github.com/votre-org/votre-repo

# Étiquettes OCI conformes aux exigences du TD
LABEL org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.source="${SOURCE_URL}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.title="flask-canonical-api" \
      org.opencontainers.image.description="API Flask minimale sécurisée et conforme OCI"

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONPATH=/app/packages \
    PORT=8000

WORKDIR /app

# Copie de l'artefact de dépendances du builder
COPY --from=builder /install /app/packages

# Copie stricte des fichiers applicatifs requis
COPY wsgi.py /app/wsgi.py
COPY app/ /app/app/

# Création et bascule sur l'utilisateur non-root (UID/GID 10001)
RUN groupadd -g 10001 appgroup && \
    useradd -u 10001 -g appgroup -s /sbin/nologin appuser && \
    chown -R 10001:10001 /app

USER 10001:10001

# Documente le port 8000 et le comportement SIGTERM
# Note: Gunicorn gère nativement le signal SIGTERM pour effectuer un graceful shutdown
EXPOSE 8000

# Test de santé (Liveness Check) borné sur /healthz
HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/healthz')" || exit 1

# Démarrage de Gunicorn sous forme exec (PID 1)
CMD ["python", "-m", "gunicorn.app.wsgiapp", "--bind", "0.0.0.0:8000", "wsgi:application"]
