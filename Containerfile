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
    --mount=type=secret,id=davcos-mok-key,target=/run/secrets/davcos-mok.key,required=true \
    --mount=type=secret,id=davcos-mok-cert,target=/run/secrets/davcos-mok.der,required=true \
    DAVCOS_VARIANT="${DAVCOS_VARIANT}" /ctx/build.sh \
    && bash /ctx/build-kernel.sh \
    && bash /ctx/finalize-kernel-image.sh

RUN --network=none bootc container lint
