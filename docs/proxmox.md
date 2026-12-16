# Proxmox: pve.example.com

| | |
|---|---|
| Host | 10.10.3.4, web UI/API on https://pve.example.com:8006 |
| DNS | Cloudflare A record `pve` → 10.10.3.4, DNS only (private). Added by hand; external-dns (upsert-only) leaves it alone. |
| Certificate | Let's Encrypt, ordered and renewed by Proxmox itself (ACME, Cloudflare DNS-01) |
| Cluster API | CAPMOX connects as `capmox@pve!capi` and verifies this certificate (`platform/cluster-api/providers/proxmox.yaml`) |

## Certificate (how it is set up)

- **Datacenter → ACME → Accounts:** `default`, Let's Encrypt V2.
- **Datacenter → ACME → Challenge Plugins:** `cloudflare`, API `cf`, with `CF_Token`
  and `CF_Zone_ID` (the zone `example.com`). The token is dedicated to Proxmox and needs
  **Zone → DNS → Edit** and **Zone → Zone → Read** on `example.com` only.
- **Node → System → Certificates → ACME:** domain `pve.example.com`, plugin `cloudflare`.

Proxmox's daily job renews it when fewer than 30 days remain. Validation only adds and
removes a TXT record `_acme-challenge.pve.example.com`; no other record is touched.

Order by hand: `pvenode acme cert order`. Update the token or zone:
`pvenode acme plugin set cloudflare --data <file with CF_Token=… and CF_Zone_ID=…>`.

## If renewal breaks

"invalid domain" from the plugin means the token can't read the zone (add Zone Read)
or `CF_Zone_ID` is wrong (use the Zone ID, not the Account ID; it is also the suffix of
the token's `com.cloudflare.api.account.zone.<id>` resource). If the certificate does
expire, CAPMOX stops working, because it verifies TLS.

## Check

```sh
openssl s_client -connect 10.10.3.4:8006 -servername pve.example.com </dev/null 2>/dev/null \
  | openssl x509 -noout -issuer -enddate
```
