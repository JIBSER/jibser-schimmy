# jibser-schimmy

Reusable split-cloud harness (Hetzner + Vast.ai) for running [BaaRai/ARTEX](https://github.com/BaaRai/ARTEX) against a self-hosted **Qwen4-35B-A3B abliterated** GGUF model (`huihui-ai/Huihui-Qwen4-35B-A3B-abliterated-GGUF`).

> Only run ARTEX against systems you own or have explicit written authorization to test.

## Architecture

- **Hetzner Cloud VPS (EU, Ubuntu 24.04, CPX42 or CX43):** Runs ARTEX, PostgreSQL, `artex-runner`, and isolated worker sandboxes via Docker Compose. Firewall allows **only TCP 22 (SSH)** inbound.
- **Vast.ai GPU container (on-demand, EU):** Runs `llama-server` (`llama.cpp` CUDA) privately on `127.0.0.1:8000` with `Qwen4-35B-A3B` abliterated (`-ot per_layer_token_embd=CPU` keeps the 11.5 GB N-gram table in CPU RAM so the 20.5 GB `UD-IQ4_XS` model fits on a 24 GB RTX 3090).
- **Encrypted SSH tunnels:**
  - Hetzner -> Vast.ai (`tmux` session `vast-tunnel`, bound only to Docker's internal bridge gateway so ARTEX reaches `http://host.docker.internal:8000/v1` while the public internet cannot).
  - Your laptop -> Hetzner (`ssh -L 8787:127.0.0.1:8787`) to view `http://localhost:8787`.

## Cost Cheat Sheet

- **Hetzner CPX42** (8 vCPU, 16 GB RAM, 320 GB NVMe): ~EUR 0.095/hr (CX43 under Cost-Optimized is ~half that).
- **Vast.ai 1x RTX 3090 (24 GB)** with `UD-IQ4_XS` (hybrid `2 x 64K` + `--reasoning-budget 1536`): ~\$0.25 to \$0.30/hr (**105 to 112 tok/s** generation, **5 to 8s/turn**, 67 worker calls in ~9 min).
- **OpenRouter DeepSeek V4.1 (`deepseek/deepseek-v4.1-flash`, `reasoning_effort=low`):** ~\$0.04/1M input (~\$0.01/1M cached), ~\$0.45/1M output (**~3s planner turns** vs 57s uncapped).
- **Verified full-run cost (Dec 15-16, 17.5 hrs, 55.3M input / 2.0M output tokens, 16 reports):** **~EUR 6.50 to 8.50 all-in** (~EUR 0.35 to 0.45/hr steady state).
- **Vast.ai 1x A100 (40 GB)** with `UD-Q4_K_XL`: ~\$0.55/hr (more VRAM headroom for 64K slots).
- **Paused between sessions (Snapshot + Destroy):** Vast.ai \$0 + Hetzner snapshot ~EUR 0.0143/GB/mo (~EUR 0.20 to 0.40/mo).

## Quick Start

### 1. Create Hetzner server
- Ubuntu 24.04, **CPX42** (or **CX43**), EU (Helsinki / Falkenstein / Nuremberg), your laptop SSH key, Firewall allowing **TCP 22 only**.

### 2. Provision ARTEX on Hetzner
Copy `scripts/` to the Hetzner server (or clone this repo onto Hetzner) and run:
```bash
bash scripts/setup-hetzner.sh
```
Paste the printed `ssh-ed25519 ...` public key into **Vast.ai -> Account -> SSH Keys**.

### 3. Rent a Vast.ai GPU container
- **Template:** `PyTorch (Vast)` (`vastai/pytorch`, SSH mode)
- **Filters:** Disk `>= 60 GB`, GPU Count `1`, GPU RAM `>= 24 GB`, CPU RAM `>= 32 GB` (64 GB preferred), CUDA `>= 12.4`, Reliability `>= 98%`, Download `>= 500 Mbps`, Region `Europe`, Sort `Price lowest first`.
- Pick a verified **1x RTX 3090 / 4090** (or **1x A100 40GB**). Avoid `CMP 170HX` and `GB10`.
- Click the **`>_`** (SSH) icon on the running instance to get `<VAST_HOST>` and `<VAST_PORT>`.

### 4. Start Qwen4 + tunnel from Hetzner
On the Hetzner server:
```bash
bash scripts/start-vast-qwen4.sh <VAST_HOST> <VAST_PORT>
```
Check GPU speed, agent bindings, and live task activity anytime:
```bash
bash scripts/check-agents.sh
# or GPU only:
bash scripts/check-gpu.sh <VAST_HOST> <VAST_PORT>
```

### 5. Open the ARTEX UI from your laptop
```bash
bash scripts/connect-ui.sh <HETZNER_IP>
```
Open `http://localhost:8787`, log in with the setup token printed in Step 2, then configure the verified hybrid setup:
1. **System -> LLM -> New model profile (Vast.ai Qwen 4):**
   - Format: `Custom OpenAI-compatible`
   - Base URL: `http://host.docker.internal:8000/v1`
   - API Key: value of `OPENAI_API_KEY` from `/opt/artex/.env` on Hetzner
   - Model: `qwen4-abliterated`
   - Context window: **`56`** (for the default `2 x 64K` slots on 24 GB GPU; use `26` if running `4 x 32K`)
   - Streaming: **ON**
   - Click **Test connection** -> **+ Create** -> **Set as active**.
2. **System -> LLM -> New model profile (OpenRouter DeepSeek V4.1, recommended for 12x+ speedup):**
   - Name: `Openrouter Deepseek`
   - Format: `Custom OpenAI-compatible`
   - Base URL: `https://openrouter.ai/api/v1`
   - API Key: your capped OpenRouter key
   - Model: `deepseek/deepseek-v4.1-flash`
   - Context window: **`200`**
   - Streaming: **ON**
   - Reasoning effort: **`low`** (caps 12K+ uncapped thinking bursts on planner turns)
3. **System -> Agents** (or run `bash scripts/set-hybrid-agents.sh` on Hetzner):
   - Pin **`goals`**, **`planner`**, **`mainagent`**, **`reporter`**, and **`auto`** to `Openrouter Deepseek`.
   - Pin **`worker`** and **`retester`** to `Qwen 4 Abliberated`.
4. **System -> Settings:**
   - **Traffic capture:** ON
   - **Agent Auto Traffic Binding:** ON
   - **Concurrent workers:** `2` (per task; keep **1 active task** at a time or set **Task concurrency limit = `1`** so 1 task x 2 workers matches the 2 Vast.ai GPU slots).

### 6. Export Findings & Clean Shutdown (stop all billing!)
On Hetzner, export all findings before stopping:
```bash
bash scripts/export-findings.sh "" <TARGET_HOST>
```
Copy the export from your **laptop** (outside any git repo) and import into `jibser-ops` (`JB-722`):
```bash
scp -r root@<HETZNER_IP>:/root/findings-* ~/schimmy-exports/
python3 /home/jibser/jibser-ops/scripts/bevinding_import.py ~/schimmy-exports/<DIR>/findings.json --bron artex --run artex-<YYYY-MM-DD>-<target>
```
Then shut down cleanly on Hetzner:
```bash
bash scripts/shutdown-hetzner.sh
```
Then in your browser:
1. **Vast.ai -> Instances -> Destroy** (trash icon, NOT Stop).
2. **Hetzner -> Snapshots -> Take Snapshot** (if you want to resume later in ~3 min), wait until **Available**, then **Delete** the server (powered-off Hetzner servers still bill!).
3. Verify no orphaned **Primary IPv4** or **Volumes** remain in Hetzner.

## Documentation & Plans

- [docs/using-the-harness.md](docs/using-the-harness.md): daily workflow, security boundaries, the 4 mandatory local-model settings, GPU tuning, and steering ARTEX
- [docs/vast-ai-guide.md](docs/vast-ai-guide.md): exact Vast.ai filters, GPU tiers, `llama-server` + N-gram offloading, CLI option, and destroy rules
- [docs/hetzner-lifecycle.md](docs/hetzner-lifecycle.md): ephemeral Hetzner standard practice, billing gotchas, `hcloud` terminal automation plan, and findings collection plan
- [docs/artex-fork-plan.md](docs/artex-fork-plan.md): plan for our `JIBSER/ARTEX` fork with multi-model alignment routing (Gemini Neon / Claude for summarizing & planning + Qwen4 abliterated for offensive probing)
- [docs/tweaking-artex.md](docs/tweaking-artex.md): quick custom skills (no rebuild) and deploying your own ARTEX fork
