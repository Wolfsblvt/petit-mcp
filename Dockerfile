FROM python:3.12-slim-bookworm@sha256:44cf1793efa7c7a476bb0f2cff81443f4a072c90c1cb127e2924933daa3e8c64 AS python

FROM python AS build
WORKDIR /src
ENV UV_PROJECT_ENVIRONMENT=/opt/venv UV_PYTHON_DOWNLOADS=never
RUN python -m pip install --no-cache-dir uv==0.13.14
COPY pyproject.toml uv.lock README.md LICENSE ./
COPY products/ios/Sources/PlanetCore/event-activities.json \
     products/ios/Sources/PlanetCore/game-guide-topics.json products/ios/Sources/PlanetCore/gift-hints.json \
     products/ios/Sources/PlanetCore/launch-rewards.json products/ios/Sources/PlanetCore/rebella-stones-guide.json \
     products/ios/Sources/PlanetCore/mining-spots-guide.json \
     products/ios/Sources/PlanetCore/neighbor-offers-guide.json \
     products/ios/Sources/PlanetCore/msafiri-expedition-guide.json \
     products/ios/Sources/PlanetCore/tree-inspo-guide.json \
     products/ios/Sources/PlanetCore/first-day-cooking-guide.json \
     products/ios/Sources/PlanetCore/friend-gift-guide.json \
     products/ios/Sources/PlanetCore/meteorite-terraforming-guide.json \
     products/ios/Sources/PlanetCore/
COPY products/mcp/petit_mcp/*.py products/mcp/petit_mcp/*.html products/mcp/petit_mcp/
COPY products/mcp/petit_mcp/templates/*.html products/mcp/petit_mcp/templates/
RUN uv sync --locked --no-dev --no-editable --extra community

FROM python AS runtime
LABEL org.opencontainers.image.title="Petit Planet MCP" \
      org.opencontainers.image.source="https://github.com/Wolfsblvt/petit-mcp" \
      org.opencontainers.image.licenses="AGPL-3.0-or-later"
ENV PATH="/opt/venv/bin:${PATH}" PETIT_STATE_DIR=/var/lib/petit-planet \
    PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
RUN groupadd --system --gid 10001 petit && \
    useradd --system --uid 10001 --gid petit --home-dir /var/lib/petit-planet --no-create-home petit && \
    install -d -o petit -g petit -m 0700 /var/lib/petit-planet
COPY --from=build /opt/venv /opt/venv
COPY LICENSE /usr/share/doc/petit-planet-mcp/LICENSE
USER petit:petit
CMD ["petit-mcp"]
