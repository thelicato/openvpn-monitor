# OpenVPN Monitor Container

This container connects to an OpenVPN server using an `.ovpn` file, periodically checks whether internal IPs are reachable and custom domains resolve through the VPN, and sends Telegram alerts when checks fail.

## Files

```text
.
├── Dockerfile
├── compose.yaml
├── entrypoint.sh
├── monitor.sh
├── .env.example
├── .gitignore
└── data/
    └── client.ovpn
```

## Setup

1. Put your OpenVPN client file here:

```bash
mkdir -p data
cp /path/to/your/client.ovpn data/client.ovpn
```

2. Create your environment file:

```bash
cp .env.example .env
nano .env
```

3. Start it:

```bash
docker compose up -d --build
```

4. Check logs:

```bash
docker logs -f openvpn-monitor
```

## Environment variables

| Variable | Required | Default | Description |
|---|---:|---|---|
| `OVPN_FILE` | yes | `/vpn/client.ovpn` in Compose | Path to the `.ovpn` file inside the container. |
| `CHECK_IPS` | one of `CHECK_IPS`/`CHECK_DOMAINS` | none | Comma-separated list of internal IPs to ping. |
| `CHECK_DOMAINS` | one of `CHECK_IPS`/`CHECK_DOMAINS` | none | Comma-separated list of domains to resolve with `dig`. |
| `DNS_SERVER` | no | container resolver | DNS server to query for domain checks. Leave empty to use the container resolver. |
| `TELEGRAM_BOT_TOKEN` | no | none | Telegram bot token. If omitted, alerts are logged only. |
| `TELEGRAM_CHAT_ID` | no | none | Telegram chat ID. If omitted, alerts are logged only. |
| `VPN_NAME` | no | `openvpn-monitor` | Name shown in logs and Telegram messages. |
| `CHECK_INTERVAL_MINUTES` | no | `1` | Minutes between checks. Must be a positive integer. |
| `STARTUP_GRACE_SECONDS` | no | `30` | Seconds to wait for OpenVPN before beginning checks. |
| `PING_COUNT` | no | `2` | ICMP packets per IP check. |
| `PING_TIMEOUT` | no | `3` | Seconds to wait for each ping response. |
| `FAILURE_THRESHOLD` | no | `1` | Consecutive failed checks before alerting. |
| `ALERT_COOLDOWN_SECONDS` | no | `900` | Minimum seconds between failure alerts. |
| `RECOVERY_NOTIFICATIONS` | no | `true` | Send a Telegram message when connectivity recovers. |
| `OPENVPN_EXTRA_ARGS` | no | empty | Extra arguments passed to `openvpn`. |

## Notes

- The container needs `NET_ADMIN` and `/dev/net/tun`.
- This monitors connectivity from inside the container. It does not route traffic for other containers unless you intentionally configure that separately.
- If ping is blocked by your home network devices, use IPs that respond to ICMP, such as your router, NAS, or a server you control.
- If `DNS_SERVER` is set, domain checks use `dig @DNS_SERVER`; otherwise they use the container resolver.
