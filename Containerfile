ARG CRYSTAL_IMAGE=docker.io/crystallang/crystal:1-alpine
FROM ${CRYSTAL_IMAGE} AS build
WORKDIR /app
COPY src src
RUN --mount=type=cache,target=/root/.cache/crystal \
    crystal build src/server.cr -o /app/fud --release --static -Dwithout_openssl \
    && mkdir -p /app/data/files /app/data/tmp \
    && chown -R 65532:65532 /app/data

FROM scratch
WORKDIR /app
COPY --from=build /app/fud /app/fud
COPY --from=build --chown=65532:65532 /app/data /app/data
USER 65532:65532
ENV HOST=127.0.0.1 PORT=8080 STORAGE_DIR=/app/data
ENTRYPOINT ["/app/fud"]
