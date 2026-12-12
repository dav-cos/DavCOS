# DavCOS AMD / standard image.
# Both variants intentionally use the same Bazzite DX base.

FROM scratch AS ctx
COPY build_files /
COPY system_files /system_files

FROM ghcr.io/ublue-os/bazzite-dx:stable AS base

FROM base AS davcos
ARG DAVCOS_VARIANT=amd

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    --mount=type=tmpfs,dst=/tmp \
    DAVCOS_VARIANT="${DAVCOS_VARIANT}" /ctx/build.sh

RUN --network=none bootc container lint
