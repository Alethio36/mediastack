# drafts — services not ready to ship

A holding zone for services that are half built and untested. Each waits
here in the shape it will have once shipped — `drafts/<name>/compose.yml`,
`env.tsv`, its `README.md`, its code — so moving it in changes nothing but
its place.

**Nothing in the stack reads this folder.** `install`, `configure`, `up`,
`wire`, `doctor`, the tests and the lint all look in `services/` (and your
own `custom/services/`); none of them looks here, and
`scripts/test-drafts.sh` fails if any starts to. A draft is never offered,
installed or run, so it may be unfinished, and nothing it does is promised.

What a draft still keeps: it is in a public repository — no addresses, no
names, no secrets, as everywhere else.

**Shipping one:** `git mv drafts/<name> services/<name>`, then
[docs/contributing-a-service.md](../docs/contributing-a-service.md) from
its first step — every check applies from that moment.

**A draft's README** says what it is, what is done and what is not, so the
next person (or you, months later) can pick it up.
