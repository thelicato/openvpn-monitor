FROM alpine:3.20

RUN apk add --no-cache \
    bash \
    openvpn \
    curl \
    iputils \
    ca-certificates \
    tzdata

WORKDIR /app

COPY entrypoint.sh /app/entrypoint.sh
COPY monitor.sh /app/monitor.sh

RUN chmod +x /app/entrypoint.sh /app/monitor.sh

ENTRYPOINT ["/app/entrypoint.sh"]
