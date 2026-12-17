# Ephemeral Hetzner Lifecycle & Findings Collection Plan

Running ARTEX on a **fresh, disposable Hetzner Cloud server** per session (and destroying it afterward) is our standard practice: it keeps offensive security tooling, Docker socket access, captured traffic, and scan IPs 100% isolated from JIBSER's live/build servers.

---

## 1. Hetzner Billing Rules (Critical)

- **Powered-off Hetzner servers STILL bill 100% of the hourly rate** because CPU, RAM, disk, and IP remain reserved.
- To drop billing to ~€0 between sessions while keeping full resumability:
  1. **(Optional) Export findings first:** run `bash scripts/export-findings.sh "" <TARGET_HOST>` on Hetzner, then `scp -r root@<HETZNER_IP>:/root/findings-* ~/schimmy-exports/` from your **laptop** (never run `scp` inside `root@schimmy-one`!).
  2. Run `bash scripts/shutdown-hetzner.sh` on Hetzner (stops `vast-tunnel`, flushes PostgreSQL via `docker compose down`, stops any leftover worker container on `capture-net`, and runs `sync`).
  3. **Vast.ai -> Instances -> Destroy** (trash icon, NOT Stop) -> \$0/hr. Vast.ai is stateless; nothing is lost.
  4. **(To resume later in ~3 min):** Take a **Snapshot** in Hetzner Console (~€0.0143/GB/month compressed, roughly €0.20 to €0.40/month) and wait until it shows **Available**. The snapshot preserves `/opt/artex` (Postgres DB, all tasks, findings, LLM profiles, agent bindings, `/opt/artex/keys/secret.key`, Docker images) and `/root/.ssh/id_ed25519` (already registered in Vast.ai).
  5. **Delete** the Hetzner server.
  6. Check **Primary IPs** and **Volumes** in Hetzner Console to ensure no unattached IPv4 (~€0.50/mo) or Volume was left behind.

### Resuming From a Snapshot (~3 minutes)
1. **Hetzner Console:** Create Server -> **Images -> Snapshots** -> pick your snapshot (same SSH-only firewall).
2. SSH in (`bash scripts/connect-ui.sh <NEW_HETZNER_IP>`) and bring ARTEX back up:
   ```bash
   cd /opt/artex && docker compose up -d
   ```
3. Rent a fresh EU Vast.ai RTX 3090 (your SSH key is already in both Vast.ai and the snapshot) and run:
   ```bash
   bash scripts/start-vast-qwen4.sh <NEW_VAST_HOST> <NEW_VAST_PORT>
   ```
4. Open `http://localhost:8787` and resume your tasks right where you left off.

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

### Live Workflow: Exporting From Hetzner Into `jibser-ops` (`JB-722`)
`jibser-ops` now has a live, test-driven vulnerability ledger under `security/bevindingen/` (`JB-722`, documented in `jibser-ops/scripts/KAART-bevindingen.md`):
1. **Export on Hetzner** (read-only on Postgres):
   ```bash
   bash scripts/export-findings.sh "" <TARGET_HOST>
   ```
   Produces `/root/findings-<YYYYMMDD-HHMM>/` containing `findings.json` (formatted for `bevinding_import.py`), `findings.md`, and `MANIFEST.txt` (with SHA-256 checksums).
2. **Copy off Hetzner to a folder OUTSIDE any git repo** (run from your laptop or the JIBSER build box):
   ```bash
   mkdir -p ~/schimmy-exports
   scp -r root@<HETZNER_IP>:/root/findings-<YYYYMMDD-HHMM> ~/schimmy-exports/
   ```
3. **Import and deduplicate into `jibser-ops`** (run from a `jibser-ops` worktree, never primary `main`):
   ```bash
   python3 scripts/bevinding_import.py ~/schimmy-exports/findings-<YYYYMMDD-HHMM>/findings.json \
     --bron artex --run artex-<YYYY-MM-DD>-<target>
   ```
   - Deduplicates by stable fingerprint (`sha256(host|path|parameter|class)`): repeat runs only append to `gezien_in` and preserve human triage + `jb:` links.
   - Refuses exports inside any git repo and strips raw PoC traffic/headers/tokens/emails so secrets never enter git (raw evidence stays in `~/schimmy-exports/` referenced via `bewijs_buiten_git`).
4. **Triage, board items, and regression tests:**
   - Review `triage` (`bevestigd` / `vals_positief` / `geaccepteerd_risico`) in `security/bevindingen/SEC-*.md`.
   - Propose/create Bouwbord items with `python3 scripts/bevinding_bord.py <SEC-id>` (links `jb: [JB-xxx]`).
   - Pin each fix with a `KNOWN_DEFECT` -> passing regression test naming the `SEC-...` ID in its docstring and `Fixes: SEC-...` in the commit trailer.
   - Check live status anytime: `python3 scripts/bevinding_rapport.py`.
