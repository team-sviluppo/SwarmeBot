# Bot remoto (motore SwarmeBot su server) — piano di implementazione

Stato: fasi 0–5 fatte e provate su un server Ubuntu di prova e su un Mac come server (branch `feat/remote-engine`); manca la prova su un VPS vero con dominio pubblico; vedi §14. Data: 2026-10-16.
Motore: solo Swift (`HarnessCore` / `HarnessDrivers` / `swarme-harness`); il motore Node non riceve la funzione.

## 0. Obiettivo e decisioni prese

Un bot può vivere su un **server remoto** (Ubuntu o Mac). Sul server gira l'intero motore SwarmeBot
(`swarme-harness`), con store delle chat, turni, harness CLI e connettori. L'app Mac e, in futuro, l'app
iOS sono **client** dello stesso motore: si inizia una conversazione dal PC, lo si chiude o spegne, e la si
continua dal telefono. Il turno va avanti sul server e il PC non deve restare acceso.

| # | Decisione | Motivo |
|---|---|---|
| R1 | Sul server gira **l'intero motore**, non solo la CLI | la fonte di verità delle chat deve stare dove tutti i client arrivano e che è sempre acceso |
| R2 | Server: **Ubuntu 24.04 / 26.04** (x86_64, aarch64) **e macOS** | scelta dell'utente |
| R3 | Harness sul server: **Claude Code e pi** | scelta dell'utente; i driver ci sono già (`Claude.swift`, `Pi.swift`) |
| R4 | **Un motore per utente unix**; più utenti, quindi più motori, sullo stesso server, con installazioni e login delle CLI separati | scelta dell'utente |
| R5 | v1 solo **`bypassPermissions`** per i bot remoti | scelta dell'utente. Tecnicamente il broker ora vive sul server e potrebbe aspettare un client: si toglie in una fase successiva (§11) |
| R6 | **Chat e uso quotidiano in HTTPS** (443) con **token di dispositivo**, per Mac e iPhone | passa da qualunque firewall; un solo protocollo e un solo client per tutte le app |
| R7 | **ssh solo per l'amministrazione, solo dal Mac**: installazione, aggiornamenti, login delle CLI, primo token | in mobilità basta la 443; sshd si può limitare alla rete aziendale |
| R8 | Login ssh con **user e password solo per installare una chiave dedicata**, mai salvata | scelta dell'utente |
| R9 | **Una chiave per (host, porta, utente)**: due motori o configurazioni con lo stesso login non generano due chiavi | scelta dell'utente |
| R10 | Fingerprint ssh **approvato in SwarmeBot**, `known_hosts` dedicato, mai `StrictHostKeyChecking=no` | scelta dell'utente |
| R11 | Il motore remoto ascolta **solo su un socket unix** e chiede **sempre** un token, anche al Mac | niente "fidato perché locale"; isola gli utenti dello stesso server |
| R12 | Per ogni server **due indirizzi distinti**: amministrazione (ssh, anche IP privato) e chat (URL HTTPS pubblico, anche dietro proxy in DMZ) | i server possono avere IP privato (§6) |
| R13 | Abbinamento del telefono con **QR mostrato dal Mac** (codice monouso, non il token) | il telefono non vede mai password né chiavi ssh |
| R14 | **Connettori configurati sul motore remoto** via API; dal Mac "copia su server" per quelli con API key | sono già API del motore; a PC spento funzionano |
| R15 | Futura **app iOS**: client del motore remoto, nessun motore sul telefono, nessun sidecar Mac→iPhone | il vecchio companion resta abbandonato |
| R16 | **Automazioni (routine e webhook) di un bot remoto eseguite dal suo motore sul server**, anche con tutti i client scollegati; i risultati si vedono alla riconnessione da qualsiasi client | scelta dell'utente; `RoutineManager` e `WebhookManager` vivono già nel motore |

## 1. Architettura

```
                       chat (HTTPS 443, bearer di dispositivo)
 Mac (app) ───────┐
                  ├──► [proxy DMZ, facoltativo] ──► Caddy sul server ──► socket unix ──► swarme-harness (utente "deploy")
 iPhone (futuro) ─┘                                                                       store · SSE · turni · broker · connettori
                                                                                          └─ claude / pi come figli locali
 Mac ──ssh (indirizzo admin, anche privato)──► server   (solo amministrazione, R7)
```

- Il motore remoto è lo stesso binario e lo stesso codice del motore locale, avviato in **modalità remota** (§3).
- Il contratto HTTP+SSE è quello di `docs/contract/http-sse.md`. Cambiano solo trasporto e autenticazione.
- Le CLI girano come figli del motore, come oggi in locale. La persistenza viene dal fatto che il motore è
  un servizio sempre acceso (§3.5): non servono runner staccati né riagganci per offset.
- Il resume dell'SSE c'è già (`since` / `Last-Event-ID`, replay buffer di 500 frame, `hello.resumed`). Un
  client che si ricollega, anche da un altro dispositivo, si riallinea senza logica nuova; dopo un riavvio
  del motore idrata da REST come oggi.

## 2. Come si aggancia al codice esistente

| Punto | Oggi | Con il bot remoto |
|---|---|---|
| `HTTPServer.swift` | `NWListener` TCP su `127.0.0.1:8799` | + listener su **socket unix** in modalità remota; su Linux senza `Network` (§3.6) |
| Gate di sicurezza (`http-sse.md` §1.3) | `Host` loopback obbligatorio, `Origin` loopback | in modalità remota: niente controllo `Host`, `Origin` rifiutato se presente, **bearer di dispositivo obbligatorio** su ogni rotta pubblica |
| Rotte interne `/api/internal/*` | bearer `COMMS_TOKEN`, loopback | solo su un listener interno separato (§3.3), mai sul socket che Caddy inoltra |
| `ConnectorProxy` / `AgentsProxy` | `OMB_HARNESS_URL=http://127.0.0.1:8799` | URL del listener interno |
| `SSEHub.swift` | keepalive ogni 25 s | + header `X-Accel-Buffering: no`; keepalive configurabile (default 15 s in modalità remota) |
| `AppConfig` / data dir | `~/.swarmebot` | uguale, per utente unix |
| Nuovo: dispositivi | — | `devices.json` + rotte `/api/devices*` (§4) |
| Routine (`Routines.swift`, `nextOccurrence`) | orari calcolati con `Calendar.current` (fuso del Mac) | + fuso orario esplicito per routine (§8.1) |
| Webhook in ingresso (`Webhooks.swift`, `main.swift:47`) | secondo listener `127.0.0.1:8800`, `webhookIngressBaseUrl` loopback | socket unix dedicato, URL pubblico via Caddy (§8.1) |
| App: `AutomationsView` | automazioni di un solo motore | automazioni per motore (§7) |
| App: `CompanionCore.Client` | un solo motore, loopback, senza bearer | **un client per motore**, base URL con prefisso di percorso, bearer |
| App: modello (`AppModel`, barra laterale) | un motore | **multi-motore**: locale + N remoti (§7) |
| Nuovo: amministrazione ssh | — | `SSHCommand`, identità, provisioning (§5) |
| Rilascio | app macOS | + `swarme-harness` Linux statico x86_64/aarch64 nel bundle |

**Regola anti-regressione**: il motore locale avviato dall'app resta identico (TCP loopback, gate attuali,
nessun bearer). `parity/all.sh` e `swift test` invariati.

## 3. Motore in modalità remota

### 3.1 Avvio

`swarme-harness serve --remote --socket ~/.swarmebot/run/engine.sock --webhook-socket ~/.swarmebot/run/hooks.sock --public-url https://…/<prefisso>/ [--keepalive 15]`

- Niente porta TCP: più utenti sullo stesso server non vanno in conflitto (R4, R11).
- I socket stanno in `/run/swarmebot/<utente>/`, creata da root (tmpfiles.d) come `2750 <utente>:caddy`:
  il bit setgid dà ai socket (0660) il gruppo `caddy`. **Deviazione dal piano iniziale:** non in
  `~/.swarmebot/run`, perché Caddy avrebbe dovuto entrare nel gruppo dell'utente e quindi poter leggere i
  suoi file nella home (su Ubuntu le home sono 0750).
- Il listener interno (§3.3) è TCP su `127.0.0.1` con una porta libera scelta all'avvio.
- `--public-url` è l'URL di chat (§6.1): serve al motore solo per mostrare gli URL dei webhook (§8.1).

### 3.2 Autenticazione

- Ogni richiesta sul socket pubblico deve avere `Authorization: Bearer <token di dispositivo>`, verificato
  sull'hash in `devices.json` con confronto a tempo costante. Altrimenti 401.
- Fanno eccezione solo `GET /api/health` (senza dati) e `POST /api/devices/claim` (§4.3).
- Dopo 10 tentativi falliti in 1 minuto dallo stesso IP: 429 per 5 minuti. L'IP viene da `X-Forwarded-For`
  solo se la richiesta arriva da un proxy dichiarato attendibile (§6.4).
- Il token identifica il dispositivo: `lastSeenAt` si aggiorna, e nei log compare il nome del dispositivo.

### 3.3 Rotte interne

`/api/internal/*` (proxy MCP di connettori, agenti, permessi) risponde **solo** su un listener interno,
con il `COMMS_TOKEN` di oggi; quel listener non serve nient'altro (404). Sul socket pubblico
`/api/internal/*` risponde 404 a prescindere dal token: un proxy configurato male non le espone.

**Deviazione dal piano iniziale (fase 1):** il listener interno è TCP su `127.0.0.1` con porta libera
(porta 0), non un socket unix. I proxy (`ConnectorProxy`, `AgentsProxy`) parlano HTTP con `URLSession`,
che non sa collegarsi a un socket unix; riscriverli non vale il guadagno. La porta libera evita i
conflitti tra utenti dello stesso server. Un altro utente locale può raggiungere la porta, ma senza il
`COMMS_TOKEN` (24 byte casuali per avvio, passato solo ai figli) riceve 401: la stessa protezione del
motore locale di oggi. `harnessURL` punta a questo listener.

### 3.4 Prefisso di percorso

Il motore non genera URL assoluti e non presume di stare alla radice: le risposte contengono percorsi
relativi all'API (per esempio `attachments/<name>`). Il prefisso (`/srv1/deploy/`) lo toglie Caddy o il
proxy, e lo aggiunge il client alla base URL. Da verificare rotta per rotta nel contratto (§12).

### 3.5 Servizio sempre acceso

- **Ubuntu**: unità `systemd --user` (`swarmebot.service`, `Restart=on-failure`) +
  `loginctl enable-linger <utente>` (root, una volta sola). Il servizio parte al boot senza login.
- **macOS**: `LaunchDaemon` in `/Library/LaunchDaemons` con `UserName=<utente>` (root, una volta sola), che
  parte senza login grafico. **Da verificare (fase 0)**: Claude salva il login nel Portachiavi, che in un
  demone senza sessione può essere bloccato. Ripiego: token OAuth della CLI (`CLAUDE_CODE_OAUTH_TOKEN`)
  nei segreti del motore. Lo stesso controllo vale per le credenziali di pi (`~/.pi/agent/auth.json`).
- Un riavvio del motore (crash, aggiornamento) interrompe i turni in corso, come oggi in locale. Gli
  aggiornamenti dall'app aspettano che non ci siano turni attivi o chiedono conferma (§5.5).

### 3.6 Port Linux

**Fatto (fase 0/2):** build in Docker sull'immagine `swift:6.4-noble` con `--static-swift-stdlib`
(`scripts/build-linux-engine.sh`), non con lo Static Linux SDK: glibc 2.39, quindi gira su 24.04 e 26.04, e
SQLite resta quello di sistema. Sul server servono solo `libsqlite3-0` e `libcurl4t64`, installati dalla
preparazione. Binario aarch64 strippato: 60 MB.

Moduli che oggi non compilano su Linux: `HTTPServer.swift` (Network), `PermissionBroker.swift`,
`MessageDB.swift` (SQLite), `MCPOAuth.swift`, `Library.swift`, `Box.swift`, `Webhooks.swift`,
`AttachmentInliner.swift` (CoreGraphics, PDFKit, Vision, NaturalLanguage, UniformTypeIdentifiers, CryptoKit).

- `HTTPServer`: listener POSIX (o SwiftNIO) dietro la stessa interfaccia, sia per TCP sia per socket unix.
- CryptoKit → `swift-crypto` (stessa API).
- SQLite: verificare la libreria con lo Static Linux SDK (musl).
- Allegati, PDF, OCR, computer use: dietro `#if canImport(...)`. Su Linux le capability corrispondenti
  sono spente, così l'interfaccia non le offre.
- `MCPClient` HTTP: lo streaming SSE con `FoundationNetworking` è il punto debole; se non regge,
  AsyncHTTPClient solo per Linux.

## 4. Dispositivi e token

### 4.1 Modello — `~/.swarmebot/devices.json` (motore remoto)

```json
{ "id": "dev_…", "name": "Mac di Anna", "kind": "mac", "tokenHash": "sha256:…",
  "createdAt": "…", "lastSeenAt": "…", "revokedAt": null }
```

Il token (32 byte casuali, base64url) si mostra una volta sola e non viene mai salvato in chiaro sul server.
Sul client sta nel Portachiavi.

### 4.2 Primo dispositivo (il Mac), via ssh

Durante la configurazione (§5.4) il Mac esegue sul server `swarme-harness device add --name … --kind mac`,
che scrive il record e stampa il token una volta. Da lì in poi il Mac usa solo HTTPS (R7).

### 4.3 Abbinamento del telefono (QR)

1. Dal Mac: `POST /api/devices/pairing` → codice monouso valido 10 minuti.
2. Il Mac mostra un QR con `{chatURL, code, serverName}`. Niente token nel QR: una foto dello schermo
   dopo 10 minuti non serve a niente.
3. Il telefono: `POST /api/devices/claim {code, name, kind:"ios"}` → token, salvato nel Portachiavi.

### 4.4 Gestione

`GET /api/devices` e `DELETE /api/devices/:id` (revoca immediata, anche delle connessioni SSE aperte con
quel token). In v1 tutti i dispositivi di un motore sono equivalenti: un motore ha un solo proprietario.
Senza dispositivi validi si recupera via ssh (`device add`).

## 5. Amministrazione via ssh (solo Mac)

### 5.1 Identità — `~/.swarmebot/ssh/identities.json` (Mac)

```json
{ "id": "srv1_deploy", "host": "10.0.4.12", "port": 22, "user": "deploy",
  "hostKey": { "type": "ssh-ed25519", "fingerprint": "SHA256:…", "approvedAt": "…" },
  "key": { "path": "~/.swarmebot/ssh/srv1_deploy/id_ed25519", "installedAt": "…" } }
```

Chiave logica `(host minuscolo, port, user)` (R9): prima di crearne una si cerca quella esistente.

### 5.2 Comando ssh

`/usr/bin/ssh` di sistema, opzioni costruite in un solo punto (`SSHCommand`, testabile):
`-i <key> -o IdentitiesOnly=yes -o BatchMode=yes -o UserKnownHostsFile=~/.swarmebot/ssh/known_hosts
-o StrictHostKeyChecking=yes -o ControlMaster=auto -o ControlPath=~/.swarmebot/ssh/cm/%C -o ControlPersist=10m`.
Nessun segreto in argv: i dati passano su stdin.

### 5.3 Fingerprint e chiave (R8–R10)

- **Fingerprint**: `ssh-keyscan` → SHA256 (`ssh-keygen -lf -`), mostrato per il confronto con la console del
  server, salvato in `known_hosts` se approvato. Se la chiave host cambia: blocco con vecchio e nuovo
  fingerprint e nuova approvazione esplicita.
- **Chiave**: se l'identità esiste si prova la sua chiave; se entra, niente password. Altrimenti password
  (via `SSH_ASKPASS` + `SSH_ASKPASS_REQUIRE=force`; l'helper `swarme-harness askpass` la chiede all'app con
  un token monouso; resta solo in memoria). Si genera la chiave ed25519 se l'identità non ne ha una, si
  aggiunge a `authorized_keys` in modo idempotente (commento `swarmebot:<id>`) e si verifica in BatchMode.

### 5.4 Configurazione di un server (procedura guidata)

| Passo | Utente | Cosa |
|---|---|---|
| 1 | — | fingerprint, password, chiave |
| 2 | root (sudo) | Caddy installato e attivo; gruppo condiviso per il socket; linger (Ubuntu) o LaunchDaemon (Mac) |
| 3 | utente | `swarme-harness` della versione dell'app in `~/.swarmebot/bin` (scp + `mv` atomico, controllo hash) |
| 4 | utente | Claude e pi installati per l'utente (installer nativo / npm), su conferma con comando mostrato |
| 5 | utente | login di Claude e pi guidato su `ssh -tt`: l'app mostra l'URL e un campo per il codice. Comando esatto da verificare in fase 0 |
| 6 | utente | servizio avviato, `device add` per il Mac, token nel Portachiavi |
| 7 | — | URL di chat (§6.1) e prova: `GET /api/health` e `GET /api/bots` col token, via HTTPS |

Il sudo usa la password dell'utente se serve (stesso `askpass`, mai salvata). Ogni comando root viene
mostrato prima di eseguirlo.

### 5.5 Aggiornamenti

Quando la versione dell'app cambia, la scheda del server propone "Aggiorna motore": controlla via HTTPS che
non ci siano turni attivi (altrimenti chiede conferma), sostituisce il binario via ssh e riavvia il
servizio. Fuori sede (ssh non raggiungibile) l'aggiornamento resta in sospeso e la chat continua a
funzionare con la versione precedente, se il contratto è compatibile. Il motore espone la versione del
contratto in `/api/health`; l'app rifiuta un motore incompatibile con un messaggio chiaro.

## 6. Rete

### 6.1 Due indirizzi (R12)

Ogni server nell'app ha:
- **indirizzo di amministrazione**: host e porta ssh, anche privati, usati solo dal Mac;
- **URL di chat**: `https://…/<prefisso>/`, quello che finisce nel QR e che usano tutti i client.

I due non si ricavano l'uno dall'altro.

### 6.2 Caddy sul server

Un solo Caddy per server. Ogni utente ha un percorso (`/srv1/deploy/`) o un sottodominio, inoltrato a
`unix//home/deploy/.swarmebot/run/engine.sock` (su Mac `/Users/…`). Caddy toglie il prefisso.
`<prefisso>/hooks/*` va invece a `hooks.sock`, il listener dei soli webhook (§8.1). Su un server
pubblico Caddy ottiene il certificato Let's Encrypt; su un server privato dietro DMZ usa un certificato
interno o la rete ristretta (§6.3).

### 6.3 Server con IP privato

```
client ──https──► proxy pubblico in DMZ ──https──► Caddy sul server privato ──► socket del motore
```

- Il proxy in DMZ fa solo inoltro HTTP. Non conosce i token e non autentica: lo fa il motore (§3.2).
- Il tratto DMZ → server privato va in TLS, o almeno su una rete interna ristretta.
- Se il server privato non è raggiungibile dalla DMZ: connessione rovesciata dal server (Cloudflare
  Tunnel, frp, `ssh -R` verso la DMZ). Lo schema per i client non cambia.
- Mac server a casa dietro NAT: stesso schema, oppure Tailscale.
- La configurazione del proxy in DMZ non è parte di questo lavoro: il piano garantisce solo che funzioni
  (requisiti in §6.4); si documenta un esempio per Caddy e uno per nginx.

### 6.4 Requisiti per qualsiasi proxy davanti al motore

- **SSE senza buffer**: il motore manda `X-Accel-Buffering: no`; sul proxy buffering spento e
  `read timeout` ≥ 5 minuti. Il keepalive ogni 15 s in modalità remota tiene viva la connessione.
- **Resume lato client**: riconnessione automatica con `Last-Event-ID` (c'è già in `CompanionCore.SSE`).
- **Prefisso**: rimosso dal proxy, mai interpretato dal motore (§3.4).
- **`X-Forwarded-For`**: il motore lo usa solo se la richiesta viene da un proxy nell'elenco
  `trustedProxies` della sua configurazione (per Caddy sullo stesso server: il socket stesso).
- **Allegati**: limite del corpo sul proxy ≥ `IMAGE_MAX_BYTES` del motore.
- `/api/internal/*` non esiste sul socket pubblico (§3.3), quindi non serve escluderlo nei proxy.

## 7. App Mac multi-motore

- `~/.swarmebot/remote-engines.json`: `{id, name, chatURL, identity?, deviceId}`; il token nel Portachiavi.
  `identity` è facoltativo: un motore si può usare anche senza averlo amministrato da questo Mac (per esempio
  abbinato con un QR da un altro Mac).
- Un `CompanionCore.Client` per motore (locale + remoti), ognuno con il proprio SSE e il proprio stato.
- Barra laterale: i bot raggruppati per motore ("Questo Mac", "srv1 · deploy", …), con lo stato della
  connessione (connesso, riconnessione, non raggiungibile, token revocato).
- Creazione bot: si sceglie il motore; su un motore remoto si vedono solo le istanze di quel motore
  (Claude e pi del server). La cartella di lavoro è un percorso sul server.
- Automazioni: `AutomationsView` raggruppa routine, webhook ed esecuzioni per motore. Una routine si crea
  sempre sul motore del bot a cui è destinata: non esistono routine del Mac che pilotano un bot remoto.
- Scheda server: stato, versione, dispositivi abbinati (con revoca), "Abbina telefono" (QR), "Aggiorna
  motore", connettori, istanze, "Rimuovi chiave dal server".
- **Fuori dalla v1**: gruppi con bot di motori diversi, `ask_bot`/`delegate_bot` tra motori diversi,
  spostamento di un bot da un motore all'altro. Tra bot dello **stesso** motore remoto, gruppi e `ask_bot`
  funzionano come in locale.

## 8. Harness e MCP sul server

- **Claude e pi**: driver attuali, invariati, configurati come istanze del motore remoto. Login per utente (R4).
- **MCP configurati sul server** (`~/.claude.json`, `.mcp.json`, configurazione di pi): li caricano le CLI.
- **Connettori SwarmeBot** (R14): vivono nel motore remoto, con pool, segreti e proxy di oggi. Si gestiscono
  dall'app con le stesse viste, puntate al motore scelto. "Copia su server" prende un connettore locale con
  `auth: none`/`headers` e lo crea sul motore remoto con i suoi segreti, in HTTPS (`POST /api/mcp-connectors`).
  I connettori stdio richiedono il comando sul server: il "Prova connessione" gira lì e lo segnala.
- **Connettori OAuth sul motore remoto**: il redirect va al motore e non al loopback del Mac. Fase successiva (§11).
- **Allegati e immagini**: vanno al motore remoto con `POST /api/attachments` e il percorso nel prompt è un
  percorso del server, quindi funzionano senza lavoro extra (dove il port Linux lo permette, §3.6).
- **Computer use**: escluso per i motori remoti in v1.

### 8.1 Automazioni (R16)

Routine e webhook appartengono al motore che ospita il bot: su un motore remoto lo scheduler, la coda delle
esecuzioni e i turni non automatici girano sul server, come le chat. Alla riconnessione un client vede i task
creati dalle esecuzioni e lo storico (`routine.run`) via REST o col resume dell'SSE. Se è stato
scollegato più a lungo di quanto copre il replay buffer, idrata da REST (`hello.resumed:false`), come oggi.

Cosa cambia:
- **Fuso orario.** `RoutineManager.nextOccurrence` usa `Calendar.current`, cioè il fuso della macchina; molte
  VPS sono in UTC, quindi "ogni giorno alle 9" scatterebbe alle 9 UTC. Ogni routine salva il fuso IANA del
  client che la crea o modifica (`timeZone: "Europe/Rome"`) e il motore calcola gli orari con quello, ora
  legale compresa. Le routine senza `timeZone` (già esistenti, motore locale) continuano a usare
  `Calendar.current`.
- **Webhook in ingresso.** Oggi c'è un secondo listener su `127.0.0.1:8800`. In modalità remota diventa
  `hooks.sock` (niente conflitti di porta tra utenti), esposto da Caddy su `<prefisso>/hooks/*`.
  `webhookIngressBaseUrl` diventa `--public-url` + `hooks`, così l'app mostra l'URL pubblico vero. Con un
  server pubblico i webhook funzionano senza tunnel né relay. L'autenticazione resta quella di oggi: segreto
  nel percorso o come bearer, solo l'hash salvato. Il listener dei webhook non accetta i token di dispositivo
  e non serve altre rotte.
- **`runOn`.** Su un motore remoto vale solo `maus`, cioè il motore stesso; `cloud` (boxAgent) non è
  offerto.
- **Recupero delle esecuzioni perse.** La regola delle 12 ore (`catchUpMillis`) resta; il testo "This computer
  was offline…" diventa neutro ("il motore era spento…"), perché sul server significa un fermo del servizio.
- I turni non automatici girano in `bypassPermissions` (R5), quindi nessuna esecuzione resta bloccata ad
  aspettare un client.
- Notifiche di fine esecuzione sul telefono con l'app chiusa: APNs, insieme all'app iOS (§9).

## 9. App iOS (futura)

Piano dedicato: `docs/plans/2026-10-22-app-ios.md` (decisioni D1–D16; push con relay, fine di R5).
Nota (2026-10-22): R5 non è imposto dal codice. Il broker gira anche sul motore remoto, e le approvazioni da un
client remoto funzionano già (provato con `fake_claude.py`, §13 fase 5 del piano iOS).

Non è parte di questo lavoro, ma il piano la rende possibile senza modifiche al motore:
- client `CompanionCore` su HTTPS con bearer, lo stesso dell'app Mac;
- abbinamento con QR (§4.3);
- nessuna funzione di amministrazione e nessun ssh;
- **notifiche** ("il bot ha finito", "il bot ti chiede qualcosa") con l'app chiusa: richiedono APNs, cioè
  una chiave Apple sul motore o un piccolo relay. Si progettano con l'app iOS.

## 10. Sicurezza

- Il motore è esposto su internet: bearer su ogni rotta pubblica, rotte interne su un socket separato,
  limite sui tentativi, limiti sul corpo, nessun header CORS, `Origin` rifiutato.
- I token si salvano solo come hash sul server e solo nel Portachiavi sui client; si revocano uno per uno.
- Password ssh e sudo mai salvate; chiave dedicata; `known_hosts` dedicato; comandi root mostrati prima.
- `bypassPermissions` (R5): il bot può fare tutto quello che può fare il suo utente unix. Si consiglia un
  utente dedicato senza sudo; la procedura guidata lo dice.
- Più utenti sullo stesso server sono isolati dai permessi unix: socket del motore 0660 con gruppo condiviso
  solo con Caddy, socket interno 0600, data dir 0700.
- I segreti dei connettori sul server stanno in un file 0600 dell'utente: root sul server li può leggere.
  Avviso esplicito alla prima copia.
- sshd si può limitare alla rete aziendale: la chat non ne ha bisogno (R7).

## 11. Fasi

### Fase 0 — Prove tecniche
- Build Linux statica del motore: elenco reale degli errori, stima del lavoro per §3.6.
- Listener su socket unix su macOS e Linux.
- Mac come server: LaunchDaemon con `UserName`, login di Claude e pi senza sessione grafica.
- Comandi di login non interattivi di Claude e pi su un server senza browser.
- SSE attraverso Caddy e nginx con prefisso: nessun buffer, nessun taglio su turni > 10 minuti.

### Fase 1 — Modalità remota del motore (su macOS)
Socket pubblico, interno e dei webhook, bearer, `devices.json` e rotte `/api/devices*`, nuovi gate,
prefisso, SSE per proxy, fuso orario delle routine, `--public-url`. Si prova tutto in locale con Caddy
davanti, senza ssh.

### Fase 2 — Port Linux e pacchetto
`#if canImport`, listener POSIX/NIO, `swift-crypto`, SQLite, capability spente; binari x86_64/aarch64 nel bundle.

### Fase 3 — Amministrazione ssh dal Mac
Identità, fingerprint, chiave, procedura guidata §5.4 (Caddy, servizio, CLI, login, primo token),
aggiornamenti §5.5.

### Fase 4 — App Mac multi-motore
`remote-engines.json`, un client per motore, barra laterale per motore, creazione bot su motore remoto,
automazioni per motore, scheda server, QR di abbinamento.

### Fase 5 — Connettori sul motore remoto
Viste dei connettori puntate al motore scelto, "Copia su server", prova connessione remota.

### Fase 6 — Facoltativa
Approvazioni sui bot remoti (broker con timeout lungo, risposta da qualsiasi client: fine di R5); OAuth sul
motore remoto; funzioni tra motori diversi; esempi di proxy DMZ e tunnel rovesciato documentati.

### Fase 7 — App iOS (progetto a parte)
§9.

## 12. Verifica

- **Unit**: gate della modalità remota (senza token 401, token revocato 401, `/api/internal` 404 sul socket
  pubblico), hash e confronto dei token, codice di abbinamento monouso e scaduto, `X-Forwarded-For` solo da
  proxy attendibili, `SSHCommand`, parsing dei fingerprint, ricerca dell'identità esistente (R9).
- **Contratto**: ogni rotta di `http-sse.md` chiamata con un prefisso di percorso tramite Caddy; nessun URL
  assoluto nelle risposte.
- **Integrazione** (container Ubuntu 24.04 con sshd e password, finto `claude` stream-json):
  1. configurazione completa da zero dal Mac;
  2. turno lungo avviato dal Mac, app chiusa, riaperta: avanzamento visibile e turno chiuso correttamente;
  3. secondo client (secondo `CompanionCore.Client` con un altro token) che segue lo stesso turno in diretta;
  4. due utenti sullo stesso server: due motori, due socket, nessun accesso incrociato;
  5. due configurazioni con lo stesso login: una sola chiave, una sola riga in `authorized_keys`;
  6. chiave host cambiata → blocco;
  7. revoca di un dispositivo con SSE aperto → connessione chiusa;
  8. ssh irraggiungibile, HTTPS sì: chat funzionante, aggiornamento in sospeso;
  9. dietro un secondo proxy (DMZ simulata) con prefisso: SSE e resume funzionanti;
  10. routine programmata con tutti i client scollegati: eseguita sul server; alla riconnessione task ed
      esecuzione visibili, anche da un secondo client;
  11. routine "ogni giorno alle 9" creata con fuso `Europe/Rome` su un server in UTC: scatta alle 9 di Roma,
      anche attraverso il cambio dell'ora legale;
  12. webhook inviato all'URL pubblico via Caddy con il Mac spento: consegna accettata ed eseguita; lo stesso
      URL senza segreto, o con un token di dispositivo, rifiutato.
- **Reale**: una VPS Ubuntu 24.04, una 26.04 e un Mac server; Claude e pi veri; Mac spento a metà turno.
- `parity/all.sh` e `swift test` invariati per il motore locale.

## 13. Punti aperti (non bloccanti)

- Percorso (`/srv1/deploy/`) o sottodominio per utente come default di Caddy.
- Keepalive SSE: 15 s fisso in modalità remota o configurabile per server.
- Durata del codice di abbinamento e numero massimo di dispositivi per motore.
- Compatibilità del contratto tra versioni di app e motore remoto diverse (quanto a lungo si accetta un motore vecchio).
- Dove conservare il token OAuth delle CLI sul Mac server se il Portachiavi non è utilizzabile dal demone.

## 14. Avanzamento

### Aggiornamenti automatici degli harness remoti (2026-11-06)

- All'avvio dell'app il modello principale controlla ogni server amministrato da
  questo Mac, una sola volta per sessione. Anche i server aggiunti dopo l'avvio
  entrano nel controllo. Le finestre di impostazioni usano lo stesso monitor,
  senza avviare lavori duplicati. Il controllo non aspetta l'avvio del motore locale.
- Aggiorna soltanto gli harness già installati dalla configurazione del server:
  Codex, Claude Code e omp. La CLI pi generica e gli harness installati con altri
  package manager non sono aggiornati da questo flusso. Nessuna copia di login o
  configurazioni, nessun riavvio del motore SwarmeBot e nessuna chiamata a modelli.
- Codex e omp risolvono la release stabile ufficiale via GitHub Releases e
  verificano il digest SHA-256 dell'asset per OS e architettura. Un controllo
  condivide le risposte fra server; il comando manuale può ricaricarle. Rifiutati
  draft, prerelease, versioni malformate, asset mancanti e digest assenti o errati.
  Non si torna a una versione precedente. Il pacchetto Codex completo viene
  riparato anche quando la versione coincide con quella disponibile.
- Claude usa `claude update`, rispettando canale e policy del suo updater nativo:
  [documentazione ufficiale](https://code.claude.com/docs/en/setup#update-claude-code).
- Prima del controllo, prima di ogni harness e dopo la lettura della release si
  legge la flotta via HTTPS. Bot occupati, in attesa di risposta o senza segnale
  rinviano il lavoro; nuovo tentativo ogni 30 secondi finché l'app resta aperta.
  Un errore di rete o autorizzazione non viene interpretato come server libero.
  Se un harness fallisce, gli esiti degli altri restano visibili.
- Impostazioni › Server remoti mostra controllo, rinvio con i nomi dei bot,
  versioni e singoli errori. Azioni › «Controlla e aggiorna gli harness» ripete il
  controllo. I comandi concorrenti di configurazione/installazione sono disabilitati
  mentre il monitor sta lavorando o attende la flotta.
- Dimenticare un server o chiudere l'app annulla i tentativi successivi. Gli
  aggiornamenti di file già iniziati restano atomici e non eliminano i vecchi
  pacchetti che potrebbero essere ancora usati da processi avviati in precedenza.
- Verifica finale: build riuscita, 806 test con 14 integrazioni opzionali saltate,
  zero errori; 22 test mirati di installer, monitor, release e localizzazione.
  Il primo giro completo ha avuto un timeout in un test preesistente del plugin
  Code; quel test è poi passato isolato e nel giro completo ripetuto. Schermata
  nativa delle impostazioni controllata con un server HTTP fittizio e un bot
  occupato, app e motore isolati su porte dedicate; clic nel menu non provati.
- Non è stato aggiornato il software di altri server reali durante lo sviluppo
  della funzione. La riparazione della CLI sul server configurato resta descritta
  nella sezione seguente; dopo l’installazione di bubblewrap da parte
  dell’amministratore è stata verificata anche l’esecuzione dentro la sandbox.

### Comandi negli harness remoti (2026-11-06)

- Il caso Mailup Website usava Codex 0.165.0 su Ubuntu: mancava
  `codex-code-mode-host`, quindi il modello terminava senza strumenti. `--version`
  non dimostra che il runtime sia completo.
- L'installer condiviso dei server usa ora `codex-package-*` ufficiali, SHA-256
  fissati per Linux musl e macOS, ARM e Intel. Conserva il layout completo con CLI,
  host, `codex-path/rg` e `codex-resources/bwrap` su Linux. Verifica e avvia i
  componenti prima di pubblicare i link; ripara installazioni incomplete, mantiene
  quelle complete e conserva le directory precedenti per i processi ancora attivi.
- La preparazione Ubuntu installa `bubblewrap` dal sistema. Quando la restrizione
  AppArmor dei namespace è attiva e manca il profilo bwrap, installa i profili extra
  e carica soltanto quello richiesto, come previsto per Ubuntu 24.04. Nessuna
  disattivazione globale di AppArmor o modifica dei permessi dei bot.
- Il driver mostra `warning` e `configWarning` attraverso `runtime.error` esistente,
  senza terminare il turno e senza mescolare avvisi di conversazioni diverse.
  [Prerequisiti ufficiali della sandbox](https://learn.chatgpt.com/docs/sandboxing#prerequisites).
- Sul server configurato è stato installato il pacchetto completo senza modificare
  login o repository dei bot. Un turno effimero con gpt-6.1-terra ha eseguito
  `printf` e creato il file atteso in una directory temporanea, rimossa al termine.
  Le prime prove hanno richiesto l'approvazione fuori dalla sandbox perché
  mancava il pacchetto di sistema bubblewrap. Dopo l'installazione da parte
  dell'amministratore, `/usr/bin/bwrap` 0.11.1 avvia correttamente i namespace con
  il profilo AppArmor già presente. Un nuovo turno effimero Codex in
  `workspace-write` ha eseguito lo stesso `printf`: exit code 0, file corretto,
  nessuna richiesta di approvazione e nessun avviso di sandbox. La prova rifiutava
  qualsiasi richiesta di uscita dalla protezione. Ultimo turno: 30.996 token input
  (27.392 da cache), 44 output. Totale delle quattro prove: 166.335 input
  (135.424 da cache), 579 output; nessun costo monetario riportato dal protocollo.
  Non eseguiti clone o accessi a GitHub per conto di Mailup.
- Verifica: prima suite completa riuscita (796 test, 14 integrazioni opzionali
  saltate, zero errori); test mirati ripetuti dopo il passaggio al pacchetto completo
  e ai prerequisiti Linux. La seconda suite completa è stata interrotta con il
  cambio di richiesta, senza errori osservati. Scenari HTTP/SSE isolati Codex
  `interactions`, Claude, pi/omp e ACP Gemini riusciti. Nessun checkout Node
  disponibile per il confronto di parità. Nessuna build Linux/iOS, UI o prova
  reale degli altri abbonamenti. I motori esclusivamente API mantengono le loro
  capacità: questa correzione riguarda l'installazione degli harness di coding.

### Codex nella gestione dei server (2026-10-28)

- La procedura guidata e «Configura Claude Code, Codex e omp» installano anche Codex; il controllo
  del server ne mostra la versione. I server esistenti hanno «Codex sul server…» per installazione
  e login separati, senza dover ripetere la configurazione di Claude e omp.
- Build native ufficiali `rust-v0.165.0`, Linux musl e macOS, arm64 e x86_64; SHA-256 fissati dai
  digest degli asset GitHub. Download ed estrazione temporanei, verifica prima della sostituzione,
  nessuna dipendenza da npm. Una CLI Codex già funzionante viene mantenuta.
- Copia solo `auth.json` da `CODEX_HOME` o `~/.codex`, validato sul Mac, via stdin SSH, file 0600 e
  cartella 0700, backup privato del login precedente. Non copia `config.toml`, MCP, progetti o sessioni.
  Se manca il file (per esempio login nel Portachiavi), il foglio permette `codex login --device-auth`
  direttamente nel terminale del server. Non serve riavviare il motore per il login di Codex.
- Verifica: `swift build` riuscita (warning solo in file preesistenti non modificati); `swift test`,
  392 test, zero errori, 12 saltati perché richiedono ambienti esterni. Cinque nuovi test coprono le
  quattro build, validazione dei login, permessi e backup, checksum errato prima della sostituzione,
  ripetibilità e sintassi shell. Archivio ufficiale macOS arm64 scaricato: nome del binario e SHA-256
  corrispondono ai valori fissati. Pannello Server remoti visto tramite snapshot su dati e motore
  isolati; interazione con il nuovo foglio non verificata (controllo UI non disponibile).
- Non verificati: installazione e login via SSH su server Linux/macOS reali, login con codice
  dispositivo e un turno Codex remoto. Nessuna credenziale reale trasferita o chiamata a pagamento.
  Nessun cambiamento al motore o al contratto HTTP/SSE; parity non eseguita.

### Fase 1 — fatta (2026-10-18)

- `HTTPTransport.swift` (nuovo): `HTTPConnection` con due implementazioni, Network.framework (motore locale,
  invariato) e socket POSIX (socket unix; TCP su loopback; su Linux tutto). Un socket esistente al percorso
  viene sostituito, un file normale no.
- `HTTPServer`: gate configurabile (`init(gate:handler:)`); il costruttore di prima tiene i gate di loopback.
  `start(unixSocket:mode:)`, `startLoopback(port:)` (porta 0 → libera), `HTTPRequest.deviceId`, stato 429.
- `RemoteAccess.swift` (nuovo): `DeviceRegistry` (`devices.json` 0600, solo hash SHA-256, riletto quando il
  file cambia, così `device add` via ssh vale subito), `PairingCodes` (10 caratteri, 10 minuti, monouso, al
  massimo 5 aperti), `FailureLimiter` (10 errori in un minuto → 429 per 5 minuti, per `X-Forwarded-For`),
  gate remoto (§3.2–3.3; rotte computer → 501) e rotte `/api/health`, `/api/devices*`.
- `SSEHub`: `keepaliveSeconds`, `proxyFriendly` (`X-Accel-Buffering: no`), `close(deviceId:)` alla revoca.
- `Routines`: `schedule.timeZone` facoltativo e validato, usato da `nextOccurrence`; `missedReason`.
- `swarme-harness serve --remote …` e `swarme-harness device add|list|revoke` (`Sources/swarme-harness/Remote.swift`).
- Test: `RemoteAccessTests.swift`, 19 test (registro, abbinamento, limiti, gate, socket unix reali, porta
  libera, fuso orario con il cambio dell'ora legale). Suite completa verde.
- Prova manuale con Caddy davanti (`handle_path /srv1/me/*`, `flush_interval -1`, `/srv1/me/hooks/*` →
  `hooks.sock`): salute, 401 senza token, 404 su `/api/internal`, 403 con `Origin`, abbinamento e revoca
  (lo stream SSE del dispositivo revocato si chiude subito), keepalive SSE ogni 15 s senza buffer, webhook
  consegnato all'URL pubblico con il prefisso, segreto sbagliato rifiutato.
- **Non verificato:** `parity/all.sh` richiede il repo Node di riferimento in `../SwarmeBot`, che su questa
  macchina non c'è. Il motore locale non cambia percorso (stesso listener Network, stessi gate), ma la
  parity va rilanciata dove c'è il repo Node.

### Fase 0 — fatta per Linux (2026-10-18)

- Build Linux riuscita dopo questi cambi (macOS invariato, suite verde):
  - `POSIXCompat.swift` (nuovo): `Sys.write/close/listen/connect`, `streamSocket`, `noSigPipe` (su Linux
    nessun flag per descrittore: `signal(SIGPIPE, SIG_IGN)` all'avvio di ogni sottocomando, `main.swift`);
  - `CLIProcess`: `posix_spawn` con i tipi Glibc, `addclosefrom_np(3)` al posto di
    `POSIX_SPAWN_CLOEXEC_DEFAULT`, un thread in `waitpid` al posto di `DispatchSourceProcess`;
  - `StreamingBytes.swift` (nuovo): `URLSession.streamingBytes(for:)`, cioè `bytes(for:)` su Apple e una
    sessione con delegate su Linux; usato da `MCPClient`, Grok e Local Endpoint;
  - `#if canImport` per CryptoKit (→ `swift-crypto`, solo Linux), SQLite3 (→ modulo di sistema `CSQLite3`),
    FoundationNetworking, PDFKit/Vision/NaturalLanguage in `Library` (su Linux niente PDF, OCR ed
    embedding: ricerca per parole chiave) e in `AttachmentInliner` (tipi per estensione);
  - `JSON(any:)`: booleani riconosciuti da `objCType` su Linux; `SecRandomCopyBytes` →
    `SystemRandomNumberGenerator` nei webhook.
- Su Ubuntu 24.04 pulito: motore remoto avviato, token, SSE, e **un turno Claude vero** con il finto CLI
  della parity (spawn, stream-json, messaggi), **compresa una card di permesso** (broker su socket unix e
  proxy `mcp-permission`).
- Build x86_64 (2026-10-18): in Docker su Apple Silicon con QEMU registrato nella VM di Docker
  (`docker run --privileged --rm tonistiigi/binfmt --install amd64`; sparisce al riavvio di Docker Desktop,
  e con Rosetta attivo nelle impostazioni è più veloce). Circa 11 minuti, binario da 62 MB. Su Ubuntu 24.04
  amd64 (emulato): turno Claude e card di permesso come su aarch64.
- **Da fare:** prova su un server x86_64 vero.

### Fase 2 — fatta per Linux (2026-10-18)

`scripts/build-linux-engine.sh [aarch64|x86_64]` → `build/linux/swarme-harness-<arch>` + `.sha256`.

**Distribuzione (decisione dell'utente, 2026-10-18): download con hash fissato, non nel pacchetto.**
- `scripts/linux-engines-manifest.sh <versione>` compila i due binari, li prepara come asset di release e
  scrive `Resources/linux-engines.json` (URL dell'asset sulla release `v<versione>`, dimensione, SHA-256).
  Il file è ignorato da git; `bundle-app.sh` lo mette in `Contents/Resources`.
- `release-mac.sh` lancia lo script (con `SKIP_LINUX_ENGINES=1` riusa `build/linux`) e carica i binari con
  DMG, zip e appcast.
- `LinuxEngines` (SwarmeKit) scarica il binario quando un server ne ha bisogno e lo usa solo se dimensione
  e SHA-256 coincidono. Lo tiene in `~/Library/Caches/SwarmeBot/linux` e lo ricontrolla a ogni uso: una
  cache manomessa viene scartata e il binario riscaricato. In sviluppo `SWARMEBOT_LINUX_ENGINES=build/linux`.
- Verificato: `LinuxEnginesTests` (hash giusto, sbagliato, file troncato, cache, cache manomessa);
  procedura completa su un server nuovo con il motore scaricato via HTTP da un manifest.
- **Non fatto:** pubblicazione reale su GitHub (avviene al prossimo `release-mac.sh`).

### Fase 3 — fatta per Linux (2026-10-18)

In `Sources/SwarmeKit/Remote/`:
- `SSHIdentity.swift`: `SSHIdentityStore` (`~/.swarmebot/ssh/`: `identities.json`, `known_hosts` con le sole
  chiavi approvate, una cartella 0700 per chiave, `cm/` per i master). `findOrCreate` trova l'identità per
  (host minuscolo, porta, utente): **una chiave per login** (R9). `ensureKey` genera la chiave solo se manca.
- `SSHCommand.swift`: opzioni ssh in un solo punto; `ProcessRunner`; `SSHFailure` (chiave host cambiata o
  sconosciuta, accesso negato, irraggiungibile); password tramite `SSH_ASKPASS` + script 0700 che stampa una
  variabile d'ambiente del solo processo ssh. **Deviazione:** non un token monouso verso il motore. Basta la
  variabile d'ambiente: niente disco, niente argv, e un altro utente non legge l'ambiente dei processi
  altrui. `closeMaster()` chiude il master dopo la rimozione della chiave o una nuova approvazione: il
  master riusato altrimenti risponderebbe ancora per lo stato vecchio, fino a `ControlPersist`.
- `HostKeys.swift`: `ssh-keyscan`, fingerprint SHA256 come `ssh-keygen -l`, preferenza ed25519, approvazione.
- `RemoteScripts.swift`: gli script, sempre come `sh -c '<script>' sh 'arg'…` con lo stdin solo per i dati.
  **Correzione in corso d'opera:** script e dati sullo stesso stdin di `sh -s` non vanno bene, perché dash
  legge a blocchi ed eseguirebbe i dati.
- `RemoteAdmin.swift`: chiave con password, probe, `runAsRoot` (root diretto, `sudo -n`, oppure
  `sudo -k -S` con la password verificata prima con `-v`, così una password sbagliata non consuma mai lo
  script), upload del motore con controllo hash, servizio utente systemd + linger + tmpfiles, rotte Caddy
  con `caddy validate` e ripristino se non valide, primo token di dispositivo.
- `RemoteEngines.swift`: `remote-engines.json` + token nel Portachiavi.
- Test: `RemoteAdminIntegrationTests` contro un container Ubuntu 24.04 con systemd, sshd e sudo con password.
  Sono verificati:
  - password sbagliata rifiutata;
  - chiave installata una sola volta e riusata;
  - probe e sudo (con una password sbagliata lo script non parte);
  - upload, servizio, Caddy, primo token;
  - chat via HTTP con prefisso, 401 senza token;
  - preparazione ripetibile;
  - secondo utente con chiave propria, che non entra nel socket del primo;
  - rimozione della chiave;
  - chiave host cambiata → blocco.
- Verificato a mano:
  - riavvio del server: motore e Caddy ripartono da soli;
  - **turno di 20 s avviato via HTTP con il client subito scollegato**: completato sul server e visibile al
    ritorno del client.
- **Da fare:** aggiornamento del motore con controllo dei turni attivi (§5.5), Mac come server, login delle CLI.

### Fase 4 — scritta, non provata nell'app (2026-10-18)

- **Deviazione:** un motore alla volta. In cima alla barra laterale c'è un selettore (`EngineSwitcher`):
  "Questo Mac" o un server remoto. Cambiare motore ripunta il client (URL di chat, token) e ricarica lo
  stato; chat, bot, automazioni e connettori del server usano le viste di sempre, perché sono le stesse API.
  La barra laterale con i bot di più motori insieme e le notifiche dei motori non mostrati restano per dopo.
- `CompanionCore`: `Connection.scheme`/`basePath` (compatibili con le connessioni salvate),
  `Connection.remote(chatURL:)`, prefisso su ogni richiesta; `Client+Remote.swift` (dispositivi, codice di
  abbinamento, `claim`, `RemotePairingLink` = `swarmebot://pair?url=…&code=…&name=…`, senza token).
- `SwarmeKit`: `AppModel+Remote.swift` (scelta del motore ricordata, motivi leggibili quando lo stream cade,
  per esempio dispositivo revocato), `ServerSetupFlow` (la procedura come macchina a stati), `ServerTerminal`
  (Terminale già collegato con la chiave, per i login di `claude` e `pi`).
- App: `RemoteViews.swift` con selettore, Impostazioni › Server remoti, procedura guidata, "Collega con un
  codice", QR di abbinamento e dispositivi con revoca.
- Verificato: `ServerSetupFlowIntegrationTests` percorre la procedura su un server nuovo, dal modulo alla
  chat (fingerprint, password chiesta e poi dimenticata, sudo, servizio, token nel Portachiavi, salute e
  flotta via HTTP). `RemoteConnectionTests` e `RemotePairingLinkTests` verdi.
- **Provata nell'app (2026-10-18)**, con `SWARMEBOT_HOME=/tmp/sbapp` (dati, log, identità ssh e preferenze in
  quella cartella; token in un file 0600 invece del Portachiavi, perché una build di sviluppo rifirmata non
  legge senza password le voci scritte da un'altra build). L'app parte sul server di prova e mostra i suoi
  bot. Un messaggio mandato da un secondo dispositivo (via API, come farà il telefono) compare in diretta,
  con la risposta trasmessa dal server.
- Bug trovati avviando l'app, e corretti:
  - il backup di `~/.swarmebot`, fatto prima del primo avvio del motore Swift, falliva sui socket di
    controllo ssh e il motore locale non partiva: ora salta socket, FIFO e la cartella `ssh`;
  - il chip della cartella di lavoro controllava sul Mac un percorso del server: ora mostra il percorso del
    server e lo modifica come testo;
  - in remoto si allegano solo immagini.
- Non provati a schermo, perché non ho il permesso di Accessibilità per guidare l'interfaccia:
  - la scheda Server remoti e la procedura guidata (la stessa logica è coperta da
    `ServerSetupFlowIntegrationTests`);
  - il QR.

### Mac come server — scritto, provato senza root (2026-10-18)

- `RemoteScripts.rootMac` fa tutto in un passo root:
  - il motore come LaunchDaemon `it.swarmebot.engine.<utente>` con `UserName` (parte all'avvio, senza login);
  - Caddy come LaunchDaemon `it.swarmebot.caddy`, in esecuzione come root, con
    `/usr/local/etc/swarmebot/Caddyfile` e le rotte per utente; la configurazione viene validata, e se non
    è valida tutto torna come prima.
  - **Deviazione:** su macOS i socket stanno in `~/.swarmebot/run` (0700). Caddy è root e li raggiunge senza
    gruppi condivisi.
- `ServerSetupFlow`: macOS ≥ 14 accettato; il motore caricato è quello dell'app stessa, se la sua
  architettura (letta dall'header Mach-O) è quella del Mac server.
- Provato su questo Mac, senza root:
  - probe;
  - motore sotto `launchd` (dominio utente) con lo stesso plist: socket, chat via Caddy con prefisso e
    token, riavvio automatico dopo `kill -9`;
  - `claude auth status` sotto `launchd`: login visibile.
- **Provato con root (2026-10-18)** su questo Mac, con un utente amministratore usa e getta (`sbtest`) e
  sshd limitato a lui (`com.apple.access_ssh`). `MacServerIntegrationTests` percorre la procedura completa
  verso `sbtest@127.0.0.1`:
  - chiave dedicata;
  - probe macOS;
  - sudo con password;
  - motore e Caddy come LaunchDaemon, Caddy su `:18445`;
  - token;
  - chat via HTTP.

  Verificato inoltre:
  - il motore gira come `sbtest`, Caddy come root lo raggiunge, e l'utente principale non vede nemmeno la
    cartella dei socket di `sbtest`;
  - `kill -9` del motore → launchd lo riavvia.
- **Il Portachiavi non c'è:** un utente che non ha mai fatto login grafico non ha un Portachiavi di login,
  né in ssh né nel LaunchDaemon (le scritture falliscono con "default keychain could not be found" e
  "Write permissions error"). Quindi `claude` non può salvare lì il suo login. **Soluzione, che vale
  anche per Linux:**
  - `claude setup-token` sul Mac dell'utente produce un token di lunga durata;
  - "Login di Claude sul server…" lo invia via ssh a `swarme-harness secret set CLAUDE_CODE_OAUTH_TOKEN`,
    che lo salva in `secrets.json` (0600);
  - il motore remoto lo passa alle CLI (`RemoteSecrets.passthrough`) e si riavvia: systemd sul server Linux,
    KeepAlive di launchd sul Mac.

  Verificato: con la variabile `claude auth status` dà `loggedIn: true` anche senza home né Portachiavi.
  Sui due server di prova l'istanza Claude del motore risulta autenticata dopo il token.
- **Non provato:** Caddy sulle porte 80/443 con certificato pubblico (serve un dominio che punti al Mac).

### Aggiornamento del motore (§5.5) — fatto (2026-10-18)

- La scheda del server mostra "Motore aggiornato" oppure "Aggiornamento del motore disponibile". Confronta
  l'hash installato (letto via probe ssh) con quello atteso: per Linux dal manifest, senza scaricare nulla;
  per un Mac server dal motore dell'app.
- `EngineUpdater.update`: rifiuta se ci sono bot al lavoro (`EngineUpdateError.busy` con i nomi); l'app
  chiede conferma ("Aggiorna e interrompi"). Poi carica il binario, riavvia il servizio
  (`RemoteScripts.restartEngine`: systemd, oppure launchd KeepAlive) e aspetta la salute via URL di chat.
- Contratto: `RemoteHealth.supportedContract`. Collegandosi, l'app confronta e, se il motore parla un altro
  contratto, lo dice con il rimedio (aggiornare dal Mac che lo amministra).
- Verificato: `EngineUpdateIntegrationTests` sul server Ubuntu di prova, con un turno lento in corso:
  aggiornamento rifiutato e motore invariato; con `force` motore B installato, servizio attivo, contratto
  compatibile.

### Login di pi sul server — fatto (2026-10-18)

pi legge chiavi e provider da `~/.pi/agent` (`auth.json`, `models.json` con i provider personalizzati e le
loro chiavi, `settings.json`). "Copia la configurazione di pi…" li copia sul server: un file per chiamata
ssh, nome preso da un elenco chiuso e controllato anche dallo script, 0600, con il file precedente salvato
come `.swarmebot-backup`; poi riavvia il motore. L'installazione di pi (npm) resta nel Terminale aperto
sul server. Verificato con `PiConfigIntegrationTests`: permessi, backup, nomi fuori elenco rifiutati.

### Fase 5 — Connettori sul motore remoto — fatta (2026-10-18)

- Nell'editor di un connettore del motore di questo Mac c'è "Copia su server ▸ <server>", non per OAuth.
  `ConnectorCopy`:
  - legge i segreti da `mcp-connector-secrets.json` del motore locale (l'API non li restituisce mai, per
    scelta) e li rimette nel modulo del connettore;
  - lo crea sul motore remoto via HTTPS, oppure sostituisce quello con lo stesso id;
  - lancia "Prova connessione" là, perché un comando che c'è sul Mac può mancare sul server, e ne mostra
    l'esito.
- Errori espliciti: connettore OAuth; segreto non salvato su questo Mac.
- I connettori creati direttamente sul motore remoto (viste di sempre, con il server selezionato) restano
  possibili come prima.
- Verificato:
  - `ConnectorCopyTests`;
  - `ConnectorCopyIntegrationTests`: connettore stdio con segreto copiato sul server Ubuntu, prova riuscita,
    segreto in un file 0600 e mai nelle risposte dell'API, seconda copia senza duplicati;
  - a mano, la catena intera: turno del bot sul server → `mcp-connector` → listener interno → pool →
    server MCP stdio; lo strumento risponde e vede il segreto.

### Prova su un VPS vero e agenti configurati da soli (2026-10-20)

Server: `swarmebot.hextra.it`, Ubuntu 26.04.1 x86_64, Caddy 2.6.2 dal repository di Ubuntu, utente sudo con password.
`RealServerIntegrationTests` percorre il foglio "Aggiungi un server" con dominio e certificato pubblico
(`SWARMEBOT_REAL_SERVER`, `_USER`, `_PASSWORD`; facoltativi `_CLAUDE_TOKEN` e `_OMP=1`).

Verificato dal vivo, da zero (utente ripulito, 55 s):
- fingerprint, chiave con la password, probe, sudo, motore, servizio systemd, Caddy, dispositivo;
- certificato Let's Encrypt (sfida TLS-ALPN, circa 4 s dopo il reload) e chat in HTTPS con la fiducia di sistema;
  senza token 401;
- passo nuovo **"Claude Code e omp"** (`ServerAgents`):
  - Claude Code installato dal suo installer;
  - token di `claude setup-token` nei segreti del motore (0600), istanza Claude autenticata;
  - omp alla versione del Mac (18.12.3), dalla release GitHub verificata con `SHA256SUMS.txt`;
  - `~/.omp/agent` copiata (`agent.db` come copia SQLite coerente, `config.yml`, `models.yml`, tutti 0600);
  - istanza pi con `cli: omp`, 12 modelli visti dal server;
- turni reali con Claude Haiku 5.5: $0,0016 ciascuno (circa 38.600 token in ingresso, 93–145 in uscita);
  il bot ha eseguito `uname -m` e `omp --version` sul server; la seconda volta con approvazione di Bash via API.

Difetti trovati così, e corretti:
- **Con certificato pubblico il primo controllo dell'URL di chat falliva** (errore TLS): Caddy chiede il certificato
  solo dopo il reload. Il passo "dispositivo" ora riprova per 2 minuti ("Attendo il certificato di Let's Encrypt…").
- **Dopo un reload di Caddy 2.6.2 i client HTTP/3 restano appesi per circa 3 minuti**, anche su connessioni QUIC
  nuove (riprodotto con `URLSession`: 11 timeout di fila, poi di nuovo 200). Ogni reload, per esempio la
  configurazione di un secondo utente, avrebbe staccato tutti i client collegati. Ora Caddy serve solo h1/h2
  (`servers { protocols h1 h2 }` nelle opzioni globali, su Linux aggiunte al Caddyfile con un marcatore, sul Mac
  nel Caddyfile nostro). Con h2 due reload di fila costano una riconnessione da circa 20 ms.
- **Un errore del provider in pi/omp chiudeva il turno come riuscito e vuoto** (`stopReason: "error"` con
  `errorMessage`, per esempio un 403 di LiteLLM). Ora c'è un `runtime.error` con il motivo e il turno è fallito;
  verificato dal vivo con il motore Linux ricompilato.

Non verificato:
- un turno di omp con risposta: la chiave LiteLLM copiata riceve 403 `team_model_access_denied` per tutti i
  modelli, anche dal Mac; serve una chiave con accesso a qualche modello;
- le nuove voci dell'interfaccia ("Configura Claude Code e omp", il resoconto nel foglio, il token ricordato nel
  Portachiavi) non sono state cliccate; la stessa logica è passata dal test;
- credenziali OAuth di omp: si copiano come le chiavi, ma se omp ruota il refresh token su un lato l'altro
  può perdere il login (sul Mac di prova c'erano solo chiavi API);
- parità con Node per il driver pi: il riferimento Node non è disponibile su questa macchina.

### Resta da fare

- Turno di omp con una chiave valida; clic sulle voci nuove dell'interfaccia.
- Prima pubblicazione dei motori Linux con `release-mac.sh`; prova dell'app firmata (Portachiavi reale).
- Login di pi copiato da interfaccia: non cliccato, perché copierebbe le chiavi reali dell'utente
  (la logica è coperta da `PiConfigIntegrationTests`).
- Più avanti: notifiche dei motori non mostrati, approvazioni sui
  bot remoti (fine di R5), OAuth sul motore remoto, app iOS con notifiche (APNs).

### Barra laterale con tutti i motori (2026-10-20)

- Via il selettore del motore (decisione dell'utente). La barra laterale mostra le sezioni di questo Mac e,
  sotto, una sezione per ogni server remoto (nome, icona, pallino di stato) con tutti i suoi bot: i server
  non hanno sezioni loro.
- La finestra resta su un motore alla volta (chat, inspector, automazioni, impostazioni). Ogni altro motore
  ha un `EnginePeer` (`SwarmeKit/EnginePeer.swift`): il suo stream `/api/events`, senza i frame runtime,
  piegato in uno stato leggero (flotta con 20 messaggi per riga di anteprima). Clic su un bot di un altro
  motore = `select(engine:)` + selezione del bot; il motore lasciato diventa un peer con lo stato e il
  cursore che aveva, quindi la sua sezione non si svuota.
- I bot dei motori non mostrati non hanno menu contestuale (le azioni andrebbero al motore mostrato); i canali
  dei server non sono in barra (aggiunti il 2026-12-09, vedi sotto).

### Canali dei server nella barra laterale (2026-12-09)

- La sezione di ogni server mostra, sotto i suoi bot, i suoi canali (etichetta "Canali"), letti dallo stato
  della finestra se il server è quello mostrato, altrimenti dal suo `EnginePeer` (il fleet dell'hello include
  già i `groups`). Clic su un canale di un server non mostrato = `open(room:on:)`, che passa a quel motore.
- Esclusi i DM e gli specchi dei canali misti ospitati da questo Mac (`guest.deviceId` uguale al
  `deviceId` del Mac su quel server): quelli sono già in "Canali" del Mac.
- La ricerca della barra filtra anche i canali; un server resta visibile se ha almeno un bot o un canale che
  corrisponde. Menu contestuale del server: "Nuovo canale su …", che prima passa al server (il foglio crea il
  canale sul motore mostrato).
- Verificato: `swift build` senza warning nuovi, `swift test` verde. Non verificato a schermo: l'avvio dei
  motori di prova (locale + `serve --remote` dietro Caddy) non è stato autorizzato in questa sessione.
- Verificato su `SWARMEBOT_HOME` di prova, con un secondo motore `serve --remote` locale come "VPS di prova":
  screenshot con il Mac attivo (sezioni del Mac + sezione del server) e con il server attivo (bot del Mac
  sopra, letti dal peer). Il clic vero su una riga non è stato provato (niente Accessibilità in questa sessione).

### Impostazioni del server in una finestra a parte (2026-10-23)

- ⌘, mostra sempre le impostazioni di questo Mac, qualunque motore abbia la finestra principale (prima
  seguivano il motore della chat aperta, e non era intuitivo). Un server ha la sua finestra, "[SERVER REMOTO] -
  <nome>", dal pulsante "Impostazioni server remoto" in Impostazioni › Server remoti: Generale (profilo e
  canali), Motori, Connettori, Skill, Chiavi e servizi, DeepSeek. Niente lingua, aspetto, telefono, controllo
  del Mac, VPS e aggiornamenti, che sono di questo Mac.
- Una finestra di impostazioni su un motore che la finestra principale non mostra ha un `AppModel` suo, solo
  impostazioni (`SwarmeKit/AppModel+Settings.swift`): client, config, motori, connettori e skill, aggiornati
  dallo stream, senza flotta, trascrizioni e peer. Se la finestra principale passa a quel motore, la finestra
  di impostazioni usa il modello principale.
- Su un server le chiavi vanno al suo `secrets.json` (`PUT /api/config?secretStorage=external`) e non passano
  dal Portachiavi del Mac; i comandi di installazione dei motori si mostrano ma non si lanciano nel Terminale del
  Mac.
- Tolta l'importazione delle chiavi dall'app Electron (sezione, `importFromElectron`, OSCrypt e i suoi test).
- Verificato: con un'app su `SWARMEBOT_HOME` di prova, un motore locale su 38899 e un `serve --remote` dietro
  Caddy, la finestra si apre col titolo giusto (schermate di Generale, Motori e Chiavi). Con un test
  temporaneo sul modello della finestra remota, URL e chiave del server compatibile OpenAI arrivano al server
  (`localEndpoint` passa a disponibile, chiave nel suo `secrets.json`, non in `config.json`). Il motore
  locale e il Portachiavi restano intatti. Non provati: i clic veri nella finestra e il ⌘, con la finestra
  principale su un server.

### Prova dell'interfaccia (2026-10-18)

Con il permesso di Accessibilità, l'app di sviluppo è stata guidata a clic su `SWARMEBOT_HOME=/tmp/sbui`,
contro un server Ubuntu nuovo:
- **Server remoti › Aggiungi un server:** modulo; "Collegati"; fingerprint mostrato e uguale a quello vero
  del server (`ssh-keygen -lf`); approvazione; password ssh; tutti i passi verdi (sudo con la stessa
  password, senza richiesta); "Mostra i bot del server".
- **Abbina un dispositivo:** il QR, decodificato dallo screenshot, contiene
  `swarmebot://pair?url=…&code=…&name=…` e niente token. Il codice ha abbinato un "iPhone di prova" via API.
- **Dispositivi abbinati:** elenco con "(questo Mac)" non revocabile; "Revoca" sull'iPhone lo toglie.
- **Aggiornamento del motore:** con il binario del server alterato compare "Aggiornamento del motore
  disponibile"; "Aggiorna motore" lo sostituisce e la scheda torna a "Motore aggiornato".
- **Login di Claude sul server:** il token incollato arriva in `secrets.json` (0600) del server.
- **Connettori › Copia su server:** "Copiato su VPS di prova: 7 strumenti, provato sul server"; connettore
  e segreto presenti sul server.
- **Selettore del motore:** da "VPS di prova" a "Questo Mac" e ritorno, ciascuno con i suoi bot.

Difetti trovati così, e corretti:
- **Foglio "Aggiungi un server" più alto della finestra delle impostazioni:** "Collegati" e "Chiudi"
  finivano fuori schermo. Ora il modulo scorre in 380 pt.
- **Fingerprint, password ed errori in fondo, sotto l'elenco dei passi e fuori vista,** con "Collegati"
  grigio. Ora, appena il collegamento parte, il modulo diventa un riepilogo di una riga e la parte su cui
  agire sta sopra i passi.
- **Etichetta dei campi password così lunga da schiacciare il campo.** Ora etichetta corta, con la
  spiegazione sotto.
- **Selettore del motore che sembrava un'etichetta:** un `Menu` borderless su macOS ignora l'etichetta
  personalizzata. Ora è un popup nativo, con il pallino di stato e l'ingranaggio per Server remoti.

