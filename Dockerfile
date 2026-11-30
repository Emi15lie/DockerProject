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
# Toujours passer --build-arg GIT_SHA="$(git rev-parse HEAD)" : la valeur par
# défaut "unknown" signale volontairement un build non traçable.
ARG APP_VERSION=0.1.0-dev
ARG GIT_SHA=unknown
ARG SOURCE_URL=https://github.com/Emi15lie/DockerProject

# Étiquettes OCI conformes aux exigences du TD
LABEL org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.source="${SOURCE_URL}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.title="flask-canonical-api" \
      org.opencontainers.image.description="API Flask minimale sécurisée et conforme OCI"

# APP_VERSION et GIT_SHA sont aussi exportés en variables d'environnement :
# l'application lit /version depuis l'environnement (app/config.py), pas depuis
# les labels. Sans cela /version renvoie "unknown" et ne prouve rien.
ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONPATH=/app/packages \
    APP_VERSION=${APP_VERSION} \
    GIT_SHA=${GIT_SHA}

# Utilisateur non-root (UID/GID 10001), créé avant la copie du code.
RUN groupadd -g 10001 appgroup && \
    useradd -u 10001 -g appgroup -s /usr/sbin/nologin -M appuser

WORKDIR /app

# Code et dépendances appartiennent à root et sont seulement lisibles par
# l'utilisateur 10001 : le processus ne peut pas modifier son propre code.
# (Un chown -R après COPY dupliquait aussi toute la couche : ~100 Mo de plus.)
COPY --from=builder /install /app/packages
COPY gunicorn.conf.py wsgi.py /app/
COPY app/ /app/app/

USER 10001:10001

# Port 8000 et comportement SIGTERM : Gunicorn est PID 1 (forme exec), reçoit
# donc directement le SIGTERM de `docker stop`, arrête d'accepter des requêtes
# et laisse aux workers graceful_timeout=25 s (gunicorn.conf.py) pour finir,
# sous le délai par défaut de 10 s de docker stop -> prévoir --stop-timeout 30.
EXPOSE 8000
STOPSIGNAL SIGTERM

# Liveness bornée sur /healthz (processus seulement, jamais la base de données).
HEALTHCHECK --interval=10s --timeout=3s --start-period=10s --retries=3 \
  CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/healthz', timeout=2)"]

# Gunicorn en forme exec (PID 1) avec la configuration fournie par le cours
# (bind 0.0.0.0:8000, 2 workers, logs JSON de cycle de vie, graceful_timeout).
CMD ["python", "-m", "gunicorn", "--config", "/app/gunicorn.conf.py", "wsgi:application"]
