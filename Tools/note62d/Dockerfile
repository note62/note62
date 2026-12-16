# note62d: the headless server of Note62 (docs/13-headless.md).
#
# The build context is the root of the repository (the package depends on ../../Packages/*):
#
#   docker build -f Tools/note62d/Dockerfile -t note62d .
#   docker buildx build --platform linux/amd64,linux/arm64 -f Tools/note62d/Dockerfile -t note62d .
#
# The image bundles its own SQLite (version, checksum and flags: Tools/note62d/sqlite, docs/11-distribuce.md) and
# has no SQLite package of the system. CI builds it on pull requests (.github/workflows/ci.yml) and publishes it by
# hand (.github/workflows/note62d-image.yml). Running it: docs/13-headless.md, "Nasazení".
#
# No secrets in the image: the tokens come from the environment or from a mounted note62d.toml at run time.

ARG SWIFT_IMAGE=mirror.gcr.io/library/swift:6.2-noble
ARG RUNTIME_IMAGE=mirror.gcr.io/library/ubuntu:24.04

# Stage 1: the SQLite of the image. Its own layer, so it is rebuilt only when sqlite.env or build.sh change.
FROM ${SWIFT_IMAGE} AS sqlite
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl unzip openssl gcc libc6-dev \
    && rm -rf /var/lib/apt/lists/*
COPY Tools/note62d/sqlite/sqlite.env Tools/note62d/sqlite/build.sh /sqlite/
RUN /sqlite/build.sh /opt/sqlite

# Stage 2: note62d. GRDB links "-lsqlite3" and reads <sqlite3.h>; the two flags point it at the library of stage 1
# (the system SQLite is not installed here, libsqlite3-dev is not needed). The .build folder is removed in the same
# step, so the layer (and the build cache) holds only the binary.
FROM ${SWIFT_IMAGE} AS build
COPY --from=sqlite /opt/sqlite /opt/sqlite
WORKDIR /src
COPY Packages ./Packages
COPY Tools/note62d ./Tools/note62d
WORKDIR /src/Tools/note62d
RUN swift build -c release --static-swift-stdlib --product note62d \
        -Xcc -I/opt/sqlite/include -Xlinker -L/opt/sqlite/lib \
    && mkdir /out \
    && cp .build/release/note62d /out/note62d \
    && rm -rf .build /root/.cache /root/.swiftpm
# The check that the build did not pick up another SQLite: the version is the pinned one, and the binary does not
# need a shared libsqlite3. `ldd` is printed for the log.
RUN . ./sqlite/sqlite.env \
    && ldd /out/note62d \
    && if ldd /out/note62d | grep -qi sqlite; then echo "note62d needs a shared SQLite" >&2; exit 1; fi \
    && report="$(/out/note62d --check-sqlite)" \
    && echo "$report" \
    && echo "$report" | grep -q "^SQLite ${SQLITE_VERSION} "

# Stage 3: the runtime. The Swift runtime is static, but FoundationNetworking needs libcurl and FoundationXML needs
# libxml2 as shared libraries (SyncKit links both). The build stage has them, so a missing one shows only here: the
# checks after the COPY fail the build (and so every publication) when the binary cannot run in this image.
FROM ${RUNTIME_IMAGE}
LABEL org.opencontainers.image.title="note62d" \
      org.opencontainers.image.description="Headless server of Note62: MCP, iCal and WebDAV sync over a vault of Markdown notes" \
      org.opencontainers.image.source="https://github.com/note62/note62" \
      org.opencontainers.image.documentation="https://github.com/note62/note62/blob/main/docs/13-headless.md"
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates tzdata libcurl4t64 libxml2 \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /data/vault /data/index /data/state \
    && chown -R ubuntu:ubuntu /data
COPY --from=build /out/note62d /usr/local/bin/note62d
RUN if ldd /usr/local/bin/note62d | grep "not found"; then echo "a shared library is missing in the runtime image" >&2; exit 1; fi \
    && note62d --check-sqlite
COPY Tools/note62d/docker-healthcheck.sh /usr/local/bin/note62d-healthcheck
ENV NOTE62D_VAULT=/data/vault \
    NOTE62D_INDEX_DIR=/data/index \
    NOTE62D_STATE_DIR=/data/state \
    NOTE62D_HOST=0.0.0.0 \
    NOTE62D_PORT=8062
# The image runs as `ubuntu` (uid 1000), never as root. Mounted folders must be writable for this user.
USER ubuntu
WORKDIR /data
VOLUME ["/data/vault", "/data/index", "/data/state"]
EXPOSE 8062
# GET /healthz answers 200 once every vault is indexed; the first index of a big vault takes a while (minutes
# on a slow disk or CPU), so failures in the start period do not count.
HEALTHCHECK --interval=30s --timeout=5s --start-period=300s --retries=3 CMD ["note62d-healthcheck"]
ENTRYPOINT ["note62d"]
