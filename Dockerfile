FROM debian:stable-slim

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        iproute2 \
        iputils-ping \
        openvpn \
        tzdata \
        bind9-dnsutils \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY entrypoint.sh /app/entrypoint.sh
COPY monitor.sh /app/monitor.sh

RUN chmod +x /app/entrypoint.sh /app/monitor.sh

ENTRYPOINT ["/app/entrypoint.sh"]
