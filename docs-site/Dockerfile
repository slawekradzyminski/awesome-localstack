# Documentation wiki: MkDocs (Material) build, served by nginx under /docs/.
#
# Build context: docs-site/ (`docker build docs-site`).

FROM python:3.13.18-slim-trixie@sha256:8ecf205d1da0963036b80808e1d91b2a92c6eb305ecf9e663b5b4934e33d0f1f AS build
WORKDIR /site
ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1 \
    PYTHONDONTWRITEBYTECODE=1
COPY requirements.txt ./
RUN pip install --no-compile -r requirements.txt
# Mermaid is served from the site itself (no CDN at view time); the checksum
# pins the exact file.
ADD --checksum=sha256:581ed7d74bd9048d0e3a91363927d72ef22942d7722546b27f7cc29e35390eb8 \
    https://cdn.jsdelivr.net/npm/mermaid@11.17.2/dist/mermaid.min.js \
    /mermaid/mermaid.min.js
COPY mkdocs.yml ./
COPY hooks ./hooks
COPY overrides ./overrides
COPY docs ./docs
# Trainer pages (bug mode answer key) are built only for local bug-mode stacks
# (docker-compose.bugs.yml sets TRAINER_PAGES=true); the production wiki never has them.
ARG TRAINER_PAGES=false
COPY trainer /trainer
RUN if [ "$TRAINER_PAGES" = "true" ]; then cp -R /trainer/. docs/; fi; rm -rf /trainer
RUN mkdir -p docs/assets/javascripts \
    && cp /mermaid/mermaid.min.js docs/assets/javascripts/mermaid.min.js \
    && mkdocs build --strict --site-dir /out/docs

FROM nginx:1.31.11-trixie@sha256:b7045cf4e8f06ed868be035be6769cf74868104a44c0f137edb65385c9ebbae1
COPY nginx.conf /etc/nginx/nginx.conf
COPY --from=build /out /usr/share/nginx/html
EXPOSE 80
