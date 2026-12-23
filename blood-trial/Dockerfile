# Linux image with a pinned Blood toolchain. Used by `bin/dx linux` to run the same
# checks as CI (.github/workflows/blood.yml) on a clean copy of the workspace.
FROM ubuntu:24.04

ARG BLOOD_VERSION

RUN apt-get update \
  && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ca-certificates curl clang git \
  && rm -rf /var/lib/apt/lists/*

RUN test -n "$BLOOD_VERSION" \
  && curl -fsSL "https://raw.githubusercontent.com/anomalyco/blood/v${BLOOD_VERSION}/tools/install/install.sh" -o /tmp/install.sh \
  && sh /tmp/install.sh --version "$BLOOD_VERSION" \
  && rm /tmp/install.sh

ENV PATH="/root/.blood/bin:${PATH}"
WORKDIR /work
