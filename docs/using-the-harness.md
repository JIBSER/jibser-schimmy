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

## 2. Mandatory ARTEX UI Settings & Verified Hybrid Setup

Per ARTEX's `docs/local-models.md`, without these settings, local models report findings without verified proof and tasks silently time out:

1. **System -> Settings -> Traffic capture:** **ON** (records HTTP exchanges through the MITM proxy so findings can be proved).
2. **System -> Settings -> Agent Auto Traffic Binding:** **ON** (exposes traffic-binding fields to the worker agent).
3. **System -> Settings -> Concurrent workers:** **`2`** (important: `workers` is **per task**, not global, and applies to tasks started after the change or after `docker compose restart artex`). Keep **1 active task** at a time (or set **Task concurrency limit = `1`**) so `1 task x 2 workers` matches your `2` Vast.ai slots.
4. **System -> LLM -> Qwen 4 profile -> Context window:** **`56`** for the default `2 x 64K` slots on a 24 GB GPU (or **`26`** if running `4 x 32K`). Setting `30` on a 32K slot causes HTTP 400 (`exceeds the available context size`) before compaction triggers; leaving it at `0` makes ARTEX assume 200K and overflow immediately.

### Profile 1: Vast.ai Qwen 4 (`worker` + `retester`)
- **Name:** `Qwen 4 Abliberated`
- **Format:** `Custom OpenAI-compatible`
- **Base URL:** `http://host.docker.internal:8000/v1`
- **API Key:** value of `OPENAI_API_KEY` from `/opt/artex/.env` on Hetzner
- **Model:** `qwen4-abliterated`
- **Streaming:** **ON**
- **Proxy / Session routing / Expired session / Prompt cache key:** empty / **Off**
- **Context window:** `56` (for `2 x 64K` slots) or `26` (for `4 x 32K` slots)
- Click **Test connection** -> **+ Create** -> **Set as active**.

### Profile 2: OpenRouter DeepSeek V4.1 (`goals`, `planner`, `mainagent`, `reporter`, `auto`)
- **Name:** `Openrouter Deepseek`
- **Format:** `Custom OpenAI-compatible`
- **Base URL:** `https://openrouter.ai/api/v1`
- **API Key:** your capped OpenRouter key
- **Model:** `deepseek/deepseek-v4.1-flash`
- **Context window:** `200`
- **Streaming:** **ON** (avoid turning streaming off: non-streaming waits for the full reply before returning a byte and risks timeouts)
- **Reasoning effort:** **`low`** (leave **Thinking** blank; without `low`, DeepSeek V4.1 writes ~12,000+ uncapped thinking tokens per planner turn, taking ~57s instead of ~5 to 10s)

### Agent Role Split (`System -> Agents` or `bash scripts/set-hybrid-agents.sh`)
- **`goals`, `planner`, `mainagent`, `reporter`, `auto`** -> `Openrouter Deepseek`
- **`worker`, `retester`** -> `Qwen 4 Abliberated`

---

## 3. Starting, Steering & Benchmarks

1. **Define authorized scope (top left -> `All companies`):** Create a company and enter only the exact authorized domain/URLs. ARTEX refuses to explore outside scope.
2. **Create a task (`Task Execution` -> New Task):**
   - Link the company and select `Qwen 4 Abliberated` (or leave default).
   - Keep **Target gate ON** and **Turbo mode OFF** initially so sensitive calls wait for your approval.
   - Keep `ARTEX_NOISE_PROFILE=balanced` (or `quiet`) in `.env` so Hetzner does not flag aggressive scanning.
3. **Verified Speedups on `1x RTX 3090` (24 GB, `UD-IQ4_XS`):**
   - **Before (all roles on GPU, `4 x 32K`, uncapped thinking):** 40 to 54 tok/s, 4,000 to 6,500 thinking tokens/turn (~90 to 120s per turn), 32K HTTP 400 crashes when `context_window_k = 30`.
   - **After (hybrid DeepSeek V4.1 + Qwen 4 at `2 x 64K`, `--no-reasoning-preserve`, `--reasoning-budget 1536`, `context_window_k = 56`):** **107.25 tok/s** generation, **2,817 to 2,978 tok/s** prompt eval, **6 to 8 seconds per worker turn** (67 worker calls in ~9 min), ~80% KV cache reuse, 21.3 / 24 GB VRAM, 100% GPU util, zero 400 errors.
4. **Important ARTEX operational gotchas (verified in `BaaRai/ARTEX` Go code):**
   - **`agents.llm_profile_id` is read live from Postgres** (`server/server.go` `effectiveProfileForAgent`), so changing an agent's profile takes effect on the next turn with no restart.
   - **`llm_profiles` settings (`context_window_k`, `reasoning_effort`, `streaming`) are cached in RAM** (`server/server.go` `providerForProfile`). Clicking **Save** in the UI invalidates the cache immediately; direct SQL updates require `docker compose restart artex`.
   - **Recovering from `needs_attention`:** Once `planner` enters `needs_attention` (e.g. after repeated HTTP 400s), it stops retrying on its own. Clicking **Pause -> Resume** (or **Resume planning**) calls `Engine.ResumePlanning(t)`, clears `needs_attention`, and immediately kicks off a fresh planning round.

---

## 4. Daily Commands Cheat Sheet

- **Reconnect your laptop to the UI:**
  ```bash
  bash scripts/connect-ui.sh <HETZNER_IP>
  # then open http://localhost:8787
  ```
- **Check agents, LLM profiles, tasks, recent activity, and Vast.ai GPU timings (on Hetzner):**
  ```bash
  bash scripts/check-agents.sh
  ```
- **Apply the verified hybrid DeepSeek + Qwen 4 split (on Hetzner, when no workers are active):**
  ```bash
  bash scripts/set-hybrid-agents.sh
  ```
- **Check ARTEX & tunnel health (on Hetzner):**
  ```bash
  tmux ls && cd /opt/artex && docker compose ps
  curl -sS http://127.0.0.1:8787/api/health
  ```
- **Check Vast.ai GPU utilization, VRAM, and real errors only (on Hetzner):**
  ```bash
  bash scripts/check-gpu.sh <VAST_HOST> <VAST_PORT>
  ```
- **Scroll back inside `tmux`:** `Ctrl + b`, then `[` (Arrow/PgUp/PgDn to scroll, `q` to exit).
- **Clean shutdown before destroying servers (on Hetzner):**
  ```bash
  bash scripts/shutdown-hetzner.sh
  ```
