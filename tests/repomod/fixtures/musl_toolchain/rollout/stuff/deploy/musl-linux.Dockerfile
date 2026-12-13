FROM ghcr.io/joshuarli/musl-toolchain@sha256:5f6f992eb3c671fde7f41bdd93b07da10ba96bb5a476d99544ad21d6f0dfe9f7
RUN apk add --no-cache bubblewrap=0.12.0-r0 patchelf=0.18.0-r3
