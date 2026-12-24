# companion

The sidecar a phone talks to.

OpenMausBot's harness listens on `127.0.0.1` and nothing else, which is the
right default and one it has recently gone out of its way to enforce: it now
rejects any request whose `Host` is not loopback, defeating DNS rebinding.

This is a separate process that sits in front of it. A paired device reaches
*this*, over the LAN or a tailnet; this reaches the harness over loopback, as
a request from the machine the harness already trusts. The harness keeps its
loopback-only bind and gains only the paged/read/approval verbs the native
client needs; pairing, device tokens, network exposure, and response scrubbing
remain entirely in the sidecar.

That is the entire point of the design. The alternative — teaching the harness
to bind a second socket — means a patch to somebody else's request handler,
carried across every release, and it is the patch that broke the first time
upstream hardened its loopback gate.

```text
  phone ──HTTPS/LAN/tailnet──▶ companion :8810 ──loopback──▶ harness :8799
                          ▲                             ▲
                          │ token, allowlist,           │ unmodified,
                          │ Origin refused              │ loopback-only
```

## What it is responsible for

| | |
|---|---|
| **Pairing** | A high-entropy QR credential plus a six-digit manual fallback, valid two minutes and single-use. Redeeming either returns a device token stored only as a SHA-256 digest. A phone re-pairing may send the token it already holds (`replacesToken`): that device is replaced, not added to, and the new one starts with a fresh pairing's grants. At 20 devices a new pairing is refused with `pairing_device_limit`. |
| **Authorisation** | Every request needs that token. Computer access — the cloud desktop, and seeing or taking control of the Local VM — is a separate per-device capability, off by default. The embedded Mac desktop (`/api/companion/desktop/*`) is split into independent per-device grants, all off by default: **view screen** (info, health, frame, stream, h264, windows, permission prompts), **control input** (input, window focus), and **file transfer** (upload). Assistant operations are separate grants too: cloud desktop, browser control, and command execution (`/exec`, off by default and requiring a desktop or assistant grant on top of its own). Revoking one grant leaves the others and the pairing intact; revoking control closes only control streams and immediately tells the desktop server to release held mouse/keys. Phones confirm the fine-grained protocol at pairing and with the `x-moze-client-capabilities: 2` header; legacy phones that cannot confirm stay restricted on the fine-grained desktop surface with a `403 client_upgrade_required` upgrade hint, while their explicit cloud desktop and browser control grants keep working. Every sensitive request is re-checked per device and capability at the host; a refusal never reaches the desktop, harness or network. |
| **The allowlist** | Default deny, per method and path (`src/routes.ts`). Bot PATCH accepts only reading state, pins, colour, mascot and avatar image or framing fields; the harness rejects other fields before applying any change. A new bot may carry only its name, profile, look and model; asking for anything else (approval level, computer, folder, Chief of Staff, peers, tools, department, preset) is refused and no bot is made. General room PATCH stays closed, and approval grants use narrow verbs. A new harness route stays closed to devices until it is explicitly listed. |
| **Scrubbing** | `resumeCursors` — the harness's own provider session ids — never reach a device, whether or not the harness still sends them. |
| **Discovery** | Bonjour, so a phone finds the computer by name instead of by typed address. |
| **Secure credential relay** | Carries an HPKE envelope for one pending, allowlisted credential card. The sidecar never receives the desktop private key or plaintext. |

## Transport security

The optional hosted route uses certificate-validated HTTPS. The desktop app
also enables the pinned direct TLS listener by setting `OMB_COMPANION_TLS=1`:
the companion creates a persistent ECDSA P-256 self-signed certificate in its
data directory (`tls-key.pem`, `tls-cert.pem`, 0600) and serves the direct
device port over HTTPS with that identity. Phones pin the SHA-256 certificate
fingerprint shown in pairing/QR and the control state.

- **Direct TLS (`OMB_COMPANION_TLS=1`)** — the direct listener speaks HTTPS;
  the QR, copied address, endpoint list and control page all derive the same
  `https` protocol and certificate identity. If TLS initialization fails, the
  companion **fails closed**: it keeps the local control page and local
  harness work available, shows the error, and does not bind the device
  listener or fall back to plaintext HTTP.
- **Certificate change** — a regenerated or replaced certificate records the
  previous fingerprint and surfaces an identity-change notice. Existing
  phones keep failing their old pin until the owner verifies the new
  fingerprint and re-pairs them (`POST /tls/reverify` clears the notice after
  re-pairing).
- **Standalone without TLS** — direct routes are plain HTTP and intended for
  trusted LAN/tailnet use only. Plaintext loopback connections are refused on
  the direct listener by default so an SSH/VPS reverse tunnel does not inherit
  local trust; loopback is accepted only on the encrypted listener (or the
  documented local test rig). The phone never submits credential envelopes
  over plaintext LAN/Bonjour HTTP.
- **Hosted HTTPS** — TLS encrypts and authenticates the connection through
  the outbound desktop connector.

Model settings, VPS site configuration/publishing and other release
configuration are host-only: a paired device can read status but cannot
change endpoints, enable external sending or publish/delete sites.

## What it deliberately does not do

- **Serve the desktop UI.** A phone asking for `/` gets a 404. Serving HTML
  here would make this a web server, which it is not.
- **Accept anything with an `Origin` header.** A native app sends none, so a
  request that carries one is a browser that has found this port. Refused
  before the token is even looked at — stricter than the harness's own rule,
  which allows loopback origins.
- **Hold credentials, settings, or the Local VM's lifecycle.** Credential plaintext
  remains transient on the phone and desktop only: the sidecar can carry one
  QR-keyed HPKE envelope for an exact pending card, but cannot open or retain
  it. General credential/configuration routes, settings, and the Local VM's
  lifecycle remain unavailable; driving the Local VM goes through the same
  per-device viewer relay as a VPS desktop. See `src/routes.ts` for the exact boundary.

## Running it

With the harness already up (`pnpm dev:server`), from the repo root:

```sh
pnpm companion
```

It prints where to point the phone, and where you pair:

```text
companion  http://0.0.0.0:8810  →  harness 127.0.0.1:8799
pair here  http://127.0.0.1:8811/#token=…
on the device, enter  macbook.tail1234.ts.net:8810
```

Open the pairing page from that exact link: the token after `#token=` is new
each time the sidecar starts, and every control request needs it, so a web
page that some other browser tab (or a bot's browser) opens on port 8811
cannot pair a device or change one. The token stays in the address fragment,
which never leaves the page. Click **Start pairing**, and type the six digits into
the phone. The normal desktop panel also turns that short-lived code and the
dialable address into a QR handoff, so the mobile app can fill both in without
putting the long-lived device token in the QR. Stopping the process is the off
switch — running it *is* the opt-in, so there is no toggle to forget.

That is the standalone way to run it, and it is what to reach for when the
harness is running on its own — a headless box, or `pnpm dev:server` in a
terminal. **The normal desktop workflow is Settings → Remote access**, which
starts and stops this same sidecar as a child process and offers pairing and
revocation inline; the loopback page above is the same API rendered for
people not running the desktop app. Either way the sidecar only listens while
it is switched on, so the opt-in is never implicit.

| Environment | Default | |
|---|---|---|
| `OMB_PORT` | `8799` | where the harness is |
| `OMB_WEBHOOK_PORT` | `OMB_PORT` + 1 | the harness's webhook receiver — refused, not used |
| `OMB_COMPANION_PORT` | `8810` | where devices connect |
| `OMB_CONTROL_PORT` | `8811` | the pairing page, loopback only, behind a per-launch token |
| `OMB_CONTROL_TOKEN` | random | that token (43 base64url characters), for a script that starts the sidecar; the desktop app ignores it |
| `OMB_COMPANION_DIR` | `~/.openmausbot-companion` | paired devices live here |
| `OMB_COMPANION_NAME` | your name, from the harness | what the phone calls this computer |
| `OMB_COMPANION_TLS` | off | `1` requires the pinned HTTPS direct listener; if the certificate cannot be initialized, remote device access is disabled rather than falling back to HTTP |
| `OMB_COMPANION_E2E` | off | `1` turns on the end-to-end encrypted connection when standing alone (the desktop app turns it on itself); the transport key is kept in `e2e-key.json` beside the devices |
| `OMB_COMPANION_ROUTES` | `wifi` | the direct ways in, a comma list of `wifi` (this computer's LAN addresses and Bonjour) and `tailscale` (its tailnet address); empty for neither, when only the relay or an HTTPS address reaches it. A connection is answered only when both ends are private (loopback, RFC 1918, link-local, fd00::/8, or a tailnet peer on Tailscale's own interface) and it arrived on a way in that is on. The desktop app sets it from Settings → Remote access |
| `OMB_COMPANION_TAILNET_NAME` | none | this computer's MagicDNS name, offered while `tailscale` is listed. The sidecar never runs Tailscale to learn it: the desktop app asks Tailscale once, when the person turns Tailscale on |
| `OMB_COMPANION_BONJOUR` | on | `0` keeps a test rig off the network's Bonjour |
| `OMB_COMPANION_RELAY_URL` | none | test rigs only: a `ws://127.0.0.1:<port>` relay in place of `wss://relayN.openmausbot.com` |

`OMB_COMPANION_NAME` overrides a name the sidecar otherwise asks the harness
for: the computer name set in Settings → Remote access, else the profile from
onboarding, as *"Ada's computer"*. It falls back to `OpenMausBot` when neither
is set. The sidecar asks again every 30 seconds; a changed name withdraws the
old Bonjour record (a goodbye) before advertising the new one, so the phone
does not see two computers.

The harness owns two ports, not one: itself, and a webhook receiver one above
it (`OMB_WEBHOOK_PORT`). The companion refuses to start on either and says
which — the alternative is a race for the socket, where starting second means
the companion will not come up and starting first means webhooks quietly stop
working with the explanation logged somewhere else entirely.

## Layout

```text
src/index.ts    the entrypoint — three sockets, and the split between them
src/proxy.ts    the forwarding handler; also owns /api/pair
src/routes.ts   the allowlist — what a device may ask for
src/wire.ts     scrubbing, including the SSE stream transform
src/control.ts  the loopback pairing page
src/devices.ts  pairing codes and device tokens
src/listener.ts LAN and tailnet addresses
src/mdns.ts     the zero-dependency Bonjour responder
src/state.ts    where paired devices are written, atomically
test/           run against a real harness, booted per file
```

## Tests

`pnpm test` from the repo root covers this alongside everything else.

`test/proxy.test.ts` boots the real harness and drives the real proxy, because
every bug this design can have lives in the seam between them: an SSE event
that never terminates, a resume cursor dropped in transit, a `content-length`
set beside a `transfer-encoding`. None of those are visible to a unit test —
the last one was found by this suite within a minute of it existing.
