# Element Web — the household chat in a browser — DRAFT

*A draft (drafts/README.md): nothing in the stack reads this folder, it is
not offered, installed or tested. Drafted 23 Dec 2026, with
[the matrix shard's draft](../matrix/README.md).*

**Written against:** Element Web `v1.12.33` (the newest release then); the
design, docs/design-matrix.md section 4. **The image is a tag**, pinned by
check-registries when it ships.

One of the design's web clients (Element Web, Cinny, FluffyChat web —
each optional, each its own service). A static site: the household's box
serves the code that handles their keys and passwords; the container sees
no message and keeps nothing.

## Done

- `compose.yml` — at `chat.<domain>` (permanent in practice: a browser
  keeps a person's keys per address), household tier, its config read-only.
- `config.json` — rendered by its wire (`{{host.…}}`, `{{env.…}}` as the
  matrix draft's): the household's homeserver and nothing else (no custom
  servers, no guests, no sign-up, no password reset — MAS and the portal
  own those), the household's name as its brand, Element's integration
  manager off, labs hidden. **Calls off** (`UIFeature.voip: false`) until
  the household's own call servers are up (phase C): with none advertised,
  Element might use one of Element's own — the design's open question,
  answered by keeping them off.

## To verify when building

- The image as an arbitrary UID on an unprivileged port (its nginx).
- That no analytics are on with no `posthog` block (Element's default).
- `UIFeature.voip` hides every call button, Element Call's included.
- Caching: `index.html` and `config.json` never cached, hashed assets long
  (the design's one template for every web client: Traefik headers).

## Shipping it — outside this folder

- A role it consumes from the shard (`homeserver`: base URL, server name —
  the design's "wiring by role"), so adding or removing a client changes
  nothing in the core
- The security headers (CSP, `frame-ancestors`, `Permissions-Policy` for
  camera and microphone once calls are on) as Traefik middleware
- doctor: `config.json` answers, its homeserver matches, its version is
  the pin
- `lib/env.schema.tsv`, `.env.example`: `ELEMENT_WEB_UID`, `_HOST`, `_UPDATE`
