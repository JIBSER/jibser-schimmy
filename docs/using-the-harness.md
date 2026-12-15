# Using the `jibser-schimmy` Harness

Operational reference for running autonomous security assessments with [BaaRai/ARTEX](https://github.com/BaaRai/ARTEX) on a disposable Hetzner server backed by a self-hosted **Qwen4-35B-A3B abliterated** model on Vast.ai.

> Only test systems you own or have explicit written authorization to test.

---

## 1. Architecture & Security Boundaries

| Component | Where it runs | Exposure | Purpose |
| --- | --- | --- | --- |
| **ARTEX + PostgreSQL + Worker Sandboxes** | Disposable Hetzner Cloud VPS (EU, Ubuntu 24.04) | **Inbound TCP 22 (SSH) only.** Ports `8787` and `8788` listen only on `127.0.0.1`. | Orchestration, dual-graph state, MITM traffic capture, isolated tool containers (`artex-worker`). |
| **Qwen4-35B-A3B Abliterated (`llama-server`)** | On-demand Vast.ai GPU container (EU) | Listens only on `127.0.0.1:8000` inside the Vast.ai container. No public port opened. | Uncensored LLM inference with native tool calling (`--jinja`). |
| **Hetzner -> Vast.ai Tunnel** | `tmux` session `vast-tunnel` on Hetzner | Bound strictly to Docker's internal bridge IP (`DOCKER_GW:8000`). | Lets the `artex` Docker container call `http://host.docker.internal:8000/v1` over encrypted SSH. |
| **Laptop -> Hetzner Tunnel** | `ssh -L 8787:127.0.0.1:8787` on your machine | Local loopback only (`http://localhost:8787`). | Private browser access to the ARTEX UI. |

### About `OPENAI_API_KEY`
It is **not** a real OpenAI account key. ARTEX uses its OpenAI-compatible client to talk to `llama-server`, so it stores the shared secret in `OPENAI_API_KEY`. `scripts/setup-hetzner.sh` generates a random 48-character hex password in `/opt/artex/.env` (`chmod 600`), and `scripts/start-vast-qwen4.sh` passes that exact password to `llama-server --api-key`.

---

## 2. Mandatory ARTEX UI Settings for Local Qwen4

Per ARTEX's `docs/local-models.md`, without these 4 settings, local models report findings without verified proof and tasks silently time out:

1. **System -> Settings -> Traffic capture:** **ON** (records HTTP exchanges through the MITM proxy so findings can be proved).
2. **System -> Settings -> Agent Auto Traffic Binding:** **ON** (exposes traffic-binding fields to the worker agent).
3. **System -> Settings -> Concurrent workers:** **`1` or `2`** (ARTEX opens roughly `workers + 3` parallel model calls for workers + planners + chat).
4. **System -> LLM -> Qwen4 profile -> Context window:** **`26`** (when running `4 x 32K` slots on a 24 GB GPU). Leaving it at `0` makes ARTEX assume a 200K window and overflow the GPU slot before compacting.

### Profile fields in **System -> LLM -> New model profile**
- **Name:** `Qwen4 Abliterated`
- **Format:** `Custom OpenAI-compatible`
- **Base URL:** `http://host.docker.internal:8000/v1`
- **API Key:** value of `OPENAI_API_KEY` from `/opt/artex/.env` on Hetzner
- **Model:** `qwen4-abliterated`
- **Proxy / Session routing / Expired session / Prompt cache key:** empty / **Off**
- **Context window:** `26` (for 32K slots) or `60` (for 64K slots on a 40 to 48 GB GPU)
- Click **Test connection** -> **+ Create** -> **Set as active** (new profiles are not activated automatically).

---

## 3. Starting & Steering an Assessment

1. **Define authorized scope (top left -> `All companies`):** Create a company and enter only the exact authorized domain/URLs. ARTEX refuses to explore outside scope.
2. **Create a task (`Task Execution` -> New Task):**
   - Link the company and select `Qwen4 Abliterated`.
   - Keep **Target gate ON** and **Turbo mode OFF** initially so sensitive calls wait for your approval.
   - Keep `ARTEX_NOISE_PROFILE=balanced` (or `quiet`) in `.env` so Hetzner does not flag aggressive scanning.
3. **Do not overload a single 24 GB GPU with 4+ parallel tasks:**
   - Verified benchmark on `1x RTX 3090` (`UD-IQ4_XS`, 4 slots x 32K): **93% GPU utilization**, **40 to 54 tokens/sec per slot**, **3,100 tokens/sec prompt eval**.
   - **Why token usage looks "low" in the UI:** Qwen4 is a reasoning model and writes **4,000 to 6,500 thinking tokens per turn** (~1.5 to 2 minutes per turn). ARTEX only ticks up step/token counters once a turn finishes, even while the GPU is pegged at 93%.
   - **Why `model_error` happens:** Not an external rate limit! Either 4+ tasks saturate the 4 GPU slots (causing timeouts), or a large recon output (huge `ffuf` / JS bundle) crosses the 32K slot limit.
   - **Fix:** Keep **2 to 3 active lanes max**, keep `Context window` at `26`, and tell ARTEX's chat agent to keep tool outputs concise (never dump raw unparsed JS bundles into context).

---

## 4. Daily Commands Cheat Sheet

- **Reconnect your laptop to the UI:**
  ```bash
  bash scripts/connect-ui.sh <HETZNER_IP>
  # then open http://localhost:8787
  ```
- **Check ARTEX & tunnel health (on Hetzner):**
  ```bash
  tmux ls && cd /opt/artex && docker compose ps
  curl -sS http://127.0.0.1:8787/api/health
  ```
- **Check Vast.ai GPU utilization, VRAM, and real errors (on Hetzner):**
  ```bash
  bash scripts/check-gpu.sh <VAST_HOST> <VAST_PORT>
  ```
- **Scroll back inside `tmux`:** `Ctrl + b`, then `[` (Arrow/PgUp/PgDn to scroll, `q` to exit).
- **Clean shutdown before destroying servers (on Hetzner):**
  ```bash
  bash scripts/shutdown-hetzner.sh
  ```
