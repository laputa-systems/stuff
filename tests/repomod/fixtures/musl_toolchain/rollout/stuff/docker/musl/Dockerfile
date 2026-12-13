ARG MUSL_TOOLCHAIN_IMAGE="ghcr.io/joshuarli/musl-toolchain@sha256:38625d7a9d0fdba8721e580bea01247719f06aa121c6d126f449f68ba330b607"
FROM ghcr.io/joshuarli/musl-toolchain@sha256:38625d7a9d0fdba8721e580bea01247719f06aa121c6d126f449f68ba330b607 AS build-keygen
FROM ${MUSL_TOOLCHAIN_IMAGE} AS build-rustls
FROM $MUSL_TOOLCHAIN_IMAGE AS build-cargo
