# Putting the production site behind Cloudflare

Why: in December 2026, bot traffic from Singapore and China rose from a few hundred
requests to more than 160,000. Cloudflare filters that traffic before it reaches the droplet.

The app side is already done: the `cloudflare-rails` gem makes `request.remote_ip`
return the visitor's real IP (from `CF-Connecting-IP`) instead of a Cloudflare edge
address. It only trusts that header when the request really arrived from a Cloudflare
IP, so it is safe to deploy before the DNS switch.

## 0. Before you start

- **Who controls DNS for the domain?** If it is a `umich.edu` name, UM ITS manages the
  zone. Ask them whether they can delegate the record to Cloudflare or offer their own
  WAF/CDN. You cannot change nameservers yourself.
- Deploy this branch to production first. Sentry, logs and rate limits will then show
  real IPs the moment traffic starts flowing through Cloudflare.

## 1. Add the site to Cloudflare (free plan is enough)

1. Add the domain in the Cloudflare dashboard and let it import the existing DNS records.
2. Check that the imported A/AAAA records still point at the droplet's IP.
3. Set the app's record to **Proxied** (orange cloud). Leave mail-related records
   (MX, SPF, DKIM) DNS-only.
4. Switch the domain's nameservers to Cloudflare's, or ask ITS to do it.

## 2. SSL/TLS

- **SSL/TLS → Overview → Full (strict).** Caddy on Hatchbox already serves a valid
  Let's Encrypt certificate, so strict mode works. Never use "Flexible": `force_ssl`
  would cause a redirect loop.
- **Certificate renewal:** keep Caddy's Let's Encrypt renewals working through the proxy.
  Do not challenge or block `/.well-known/acme-challenge/*`. If you add a country or
  ASN challenge in step 3, exclude that path from it.

## 3. Bot and traffic rules

Use **Security → Bots**:
- Turn on **Bot Fight Mode**.
- Turn on **Block AI Scrapers and Crawlers**.

Under **Security → WAF → Custom rules**, add:

| Rule | Expression | Action |
|---|---|---|
| Challenge the bot-heavy countries | `(ip.src.country in {"SG" "CN"}) and not cf.client.bot and not starts_with(http.request.uri.path, "/.well-known/")` | Managed Challenge |

Use a Managed Challenge, not Block. Real researchers in those countries can still get
through, and verified search engines (`cf.client.bot`) are left alone. If the analytics
show the traffic comes from a few cloud networks, add an ASN rule as well
(`ip.src.asnum in {45102 132203 136907}` for Alibaba, Tencent and Huawei Cloud;
confirm the numbers against the Cloudflare analytics first).

Under **Security → WAF → Rate limiting rules** (the free plan allows one), add:

| Match | Limit | Action |
|---|---|---|
| `http.request.uri.path contains "search" or http.request.uri.path eq "/export_to_csv" or (starts_with(http.request.uri.path, "/collection/") and ends_with(http.request.uri.path, "/items"))` | 10 requests / 10 seconds per IP | Block for 10 seconds |

The free plan only allows a 10-second window and a 10-second block. Longer windows
require a paid plan or the app-level `rack-attack` throttles.

## 4. Lock the origin so bots cannot bypass Cloudflare

Once the site resolves through Cloudflare, bots that already know the droplet's IP can
still hit it directly. In **DigitalOcean → Networking → Firewalls**:

- Inbound HTTP (80) and HTTPS (443): allow only Cloudflare's ranges
  (https://www.cloudflare.com/ips-v4 and https://www.cloudflare.com/ips-v6).
- Keep SSH (22) open to the sources Hatchbox needs for deploys. Check Hatchbox's
  documentation for its IP list before you restrict SSH.
- Apply the firewall to the production droplet only.

## 5. Verify

- The site loads and logins work, including the Devise/SAML flows and redirects.
- `curl -sI https://<domain> | grep -i cf-ray` returns a `cf-ray` header.
- Production logs and Sentry show real visitor IPs, not 172.64.x.x or 104.x addresses.
- Cloudflare **Security → Events** shows the SG/CN challenges firing.
- After a day, droplet CPU and bandwidth in DigitalOcean have dropped.

## Rollback

Set the DNS record back to **DNS only** (grey cloud). Traffic then goes straight to the
droplet again. If you applied the firewall from step 4, remove it first, or the site
will be unreachable.
