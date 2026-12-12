# note62d: the headless server of Note62 (docs/13-headless.md).
#
# The build context is the root of the repository (the package depends on ../../Packages/*):
#
#   docker build -f Tools/note62d/Dockerfile -t note62d .
#   docker buildx build --platform linux/amd64,linux/arm64 -f Tools/note62d/Dockerfile -t ghcr.io/note62/note62d .
#
# Run (a vault with .note62/vault.json mounted at /data/vault; the tokens come from the environment or from a
# mounted note62d.toml, see Tools/note62d/note62d.example.toml):
#
#   docker run --rm -p 8062:8062 -v /path/to/vault:/data/vault -v note62d-index:/data/index \
#     -e NOTE62D_TOKENS="agent:read:<a long random secret>" -e NOTE62D_TIMEZONE=Europe/Prague note62d
#
# Not verified in CI yet (issue F6-6 adds the image build). The runtime image uses the system SQLite
# (libsqlite3-0); a bundled SQLite is part of F6-6 (docs/11-distribuce.md).

FROM docker.io/library/swift:6.2-noble AS build
RUN apt-get update && apt-get install -y --no-install-recommends libsqlite3-dev && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY Packages ./Packages
COPY Tools/note62d ./Tools/note62d
WORKDIR /src/Tools/note62d
RUN swift build -c release --static-swift-stdlib --product note62d

FROM docker.io/library/ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends libsqlite3-0 ca-certificates tzdata \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /data/vault /data/index /data/state && chown -R ubuntu:ubuntu /data
COPY --from=build /src/Tools/note62d/.build/release/note62d /usr/local/bin/note62d
ENV NOTE62D_VAULT=/data/vault \
    NOTE62D_INDEX_DIR=/data/index \
    NOTE62D_STATE_DIR=/data/state \
    NOTE62D_HOST=0.0.0.0 \
    NOTE62D_PORT=8062
USER ubuntu
VOLUME ["/data/vault", "/data/index", "/data/state"]
EXPOSE 8062
# A health check needs no tool inside the image: GET /healthz answers 200 once the vault is indexed.
ENTRYPOINT ["note62d"]
