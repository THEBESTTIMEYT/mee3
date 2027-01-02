FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    DISPLAY=:99 \
    HOME=/home/appuser \
    PULSE_RUNTIME_PATH=/tmp/pulse \
    XDG_RUNTIME_DIR=/tmp/pulse \
    PORT=10000

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    chromium \
    xvfb \
    xdotool \
    pulseaudio \
    pulseaudio-utils \
    fonts-liberation \
    fonts-dejavu-core \
    procps \
    && rm -rf /var/lib/apt/lists/*

# Install Node.js 20 LTS
RUN curl -fsSL https://deb.nodesource.com/setup_20.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && rm -rf /var/lib/apt/lists/*

RUN useradd -m -u 1000 appuser \
    && mkdir -p /app /tmp/pulse /data /home/appuser/chrome-profile \
    && chown -R 1000:1000 /app /tmp/pulse /data /home/appuser

USER 1000
WORKDIR /app

COPY --chown=1000:1000 server.mjs /app/server.mjs

EXPOSE 10000

CMD ["node", "/app/server.mjs"]
