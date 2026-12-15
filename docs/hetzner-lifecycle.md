# Ephemeral Hetzner Lifecycle & Findings Collection Plan

Running ARTEX on a **fresh, disposable Hetzner Cloud server** per session (and destroying it afterward) is our standard practice: it keeps offensive security tooling, Docker socket access, captured traffic, and scan IPs 100% isolated from JIBSER's live/build servers.

---

## 1. Hetzner Billing Rules (Critical)

- **Powered-off Hetzner servers STILL bill 100% of the hourly rate** because CPU, RAM, disk, and IP remain reserved.
- To drop billing to ~€0 between sessions:
  1. Run `bash scripts/shutdown-hetzner.sh` on Hetzner (stops `vast-tunnel` and flushes PostgreSQL via `docker compose down`).
  2. **(Optional, to resume later):** Take a **Snapshot** in Hetzner Console (~€0.0143/GB/month compressed, roughly €0.20 to €0.40/month).
  3. **Delete** the Hetzner server.
  4. Check **Primary IPs** and **Volumes** in Hetzner Console to ensure no unattached IPv4 (~€0.50/mo) or Volume was left behind.

---

## 2. Plan A: Spin Up & Tear Down Hetzner From the Terminal (`hcloud` CLI)

Goal: replace clicking around Hetzner Cloud Console with two one-line commands (`hetzner-up.sh` and `hetzner-down.sh`).

### Prerequisites (one-time on your laptop or control host)
1. Install Hetzner's official CLI (`hcloud`):
   - Linux/Ubuntu: download `hcloud` release binary to `/usr/local/bin/hcloud` (or `brew install hcloud`).
2. Create a **Read & Write API Token** in a dedicated Hetzner project (e.g. `jibser-schimmy`): **Security -> API Tokens -> Generate API Token**.
3. Configure a local context (stored outside git in `~/.config/hcloud/cli.toml`):
   ```bash
   hcloud context create schimmy
   ```
4. Ensure your laptop SSH key is uploaded once to that Hetzner project (`hcloud ssh-key create --name bob --public-key-from-file ~/.ssh/id_ed25519.pub`) and a reusable SSH-only firewall exists (`schimmy-ssh-only`: inbound TCP 22 only).

### Planned Terminal Workflow
1. **`scripts/hetzner-up.sh [name] [type=cpx42]`** (or `--from-snapshot <id>`):
   - Runs `hcloud server create --name schimmy-<date> --type cpx42 --image ubuntu-24.04 --location hel1 --ssh-key bob --firewall schimmy-ssh-only`.
   - Waits until port 22 accepts SSH (avoids the 30s first-boot `Connection refused`).
   - Copies/clones `jibser-schimmy` onto the new server and runs `scripts/setup-hetzner.sh`.
   - Prints the new server IP, Vast.ai `.pub` key, and ARTEX Setup Token.
2. **`scripts/hetzner-down.sh <name> [--snapshot]`**:
   - Runs `scripts/collect-results.sh` first so no findings are lost.
   - Runs `scripts/shutdown-hetzner.sh` (`docker compose down`).
   - If `--snapshot` is passed: `hcloud server create-image --type snapshot --description "schimmy-<date>" <name>` and waits for completion.
   - Runs `hcloud server delete <name>` and verifies `hcloud primary-ip list` has no unassigned IPs.

---

## 3. Plan B: Extracting & Collecting Findings Before Destroying Hetzner

Because Hetzner servers are ephemeral, findings and evidence must leave the server cleanly before `hcloud server delete`.

### What ARTEX Produces (and What We Need to Collect)
1. **Human-readable & structured findings reports** (`report/` package):
   - Markdown report, JSON findings list, CSV summary (includes severity, class, status, proof strength, and evidence quotes).
2. **Verified HTTP traffic evidence** (`evidence/` + `traffic/`):
   - Bound request/response pairs (`role: proof`) and HAR/traffic exports for each verified finding.
3. **Cold task archives (optional full replay/retest)** (`docs/task-archive-storage.md`):
   - ARTEX supports native S3-compatible cold task archive storage (`ARTEX_ARCHIVE_STORAGE=s3` with mandatory SSE `AES256` or KMS). That lets disposable Hetzner instances push encrypted task archives straight to a private bucket (e.g. Hetzner Object Storage / Cloudflare R2 / AWS S3) while active workspaces stay disposable.
4. **Full DB + keys backup (only if you want to restore an identical instance without a Hetzner Snapshot):**
   - `docker compose exec -T postgres pg_dump -U artex artex > artex.sql`
   - `/opt/artex/keys/secret.key` (required to decrypt AES-256-GCM sealed columns in Postgres; **never commit to git**, store encrypted only).

### Planned Collector Design (`scripts/collect-results.sh <HETZNER_IP> <ENGAGEMENT_NAME>`)
Runs from your laptop or secure archive machine before tearing down Hetzner:
1. Creates a local timestamped directory outside git: `~/schimmy-exports/<ENGAGEMENT_NAME>-<YYYYMMDD-HHMM>/`.
2. Pulls exported reports and task archives from ARTEX:
   - Calls ARTEX's export endpoints over the local SSH tunnel (or extracts generated report files + `/opt/artex/data/archives/` via `rsync`/`scp`).
   - Exports a clean Markdown summary (`findings.md`), machine-readable `findings.json`, and proof traffic bundles (`evidence/`).
   - Optionally runs `pg_dump` into an encrypted archive (`gpg` or `age`) if full state preservation is requested.
3. Generates a `MANIFEST.txt` with SHA-256 checksums, target scope, Vast.ai model/quant used, and timestamp.
4. **Central Collection (next phase):**
   - Keep raw client/target findings **out of public/shared git repos** (store in a dedicated encrypted private archive or private S3/Hetzner Object Storage bucket with `AES256` SSE).
   - Optionally feed sanitized/approved findings into JIBSER's issue tracker or ledger (`ledger/`) after human review.
