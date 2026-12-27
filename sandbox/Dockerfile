FROM debian:bookworm-slim

ARG BUN_VERSION=1.4.4
ARG TARGETARCH

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        chromium \
        xvfb \
        openbox \
        dbus \
        dbus-x11 \
        at-spi2-core \
        python3 \
        python3-gi \
        python3-pyatspi \
        gir1.2-atspi-2.0 \
        xdotool \
        scrot \
        x11vnc \
        novnc \
        websockify \
        tini \
        ca-certificates \
        fonts-liberation \
        fonts-noto-color-emoji \
        curl \
        unzip \
    && rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    arch="${TARGETARCH:-$(dpkg --print-architecture)}"; \
    case "$arch" in \
        amd64) bun_arch="x64" ;; \
        arm64) bun_arch="aarch64" ;; \
        *) echo "Unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://github.com/oven-sh/bun/releases/download/bun-v${BUN_VERSION}/bun-linux-${bun_arch}.zip" -o /tmp/bun.zip; \
    unzip -q /tmp/bun.zip -d /tmp/bun; \
    install -m 0755 "/tmp/bun/bun-linux-${bun_arch}/bun" /usr/local/bin/bun; \
    rm -rf /tmp/bun.zip /tmp/bun; \
    bun --version

RUN groupadd --gid 10001 taps \
    && useradd --uid 10001 --gid 10001 --home-dir /home/taps --shell /usr/sbin/nologin --create-home taps

WORKDIR /opt/taps-sandbox

COPY controller ./controller
COPY bench ./bench
COPY package.json ./package.json
COPY tsconfig.json ./tsconfig.json
COPY entrypoint.sh ./entrypoint.sh

RUN chown -R root:root /opt/taps-sandbox \
    && chmod -R a+rX /opt/taps-sandbox \
    && chmod 0755 /opt/taps-sandbox/entrypoint.sh /opt/taps-sandbox/bench/atspi-dump.py \
    && mkdir -p /tmp/taps-runtime /tmp/taps-chrome-profile \
    && chown 10001:10001 /tmp/taps-runtime /tmp/taps-chrome-profile \
    && chmod 0700 /tmp/taps-runtime /tmp/taps-chrome-profile

ENV DISPLAY=:99 \
    GTK_MODULES=gail:atk-bridge \
    GNOME_ACCESSIBILITY=1 \
    ACCESSIBILITY_ENABLED=1 \
    QT_ACCESSIBILITY=1 \
    XDG_RUNTIME_DIR=/tmp/taps-runtime \
    HOME=/home/taps \
    PATH="/usr/local/bin:${PATH}"

WORKDIR /home/taps
ENTRYPOINT ["/usr/bin/tini", "--", "/opt/taps-sandbox/entrypoint.sh"]
USER taps
