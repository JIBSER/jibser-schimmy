# Custom ARTEX Fork Plan: Multi-Model Alignment Routing

Plan for maintaining our own fork of [BaaRai/ARTEX](https://github.com/BaaRai/ARTEX) (e.g. `JIBSER/ARTEX`) so different tasks use the best-fit model: **aligned frontier models (Gemini Neon / Claude)** for summarizing, compaction, chat, planning, and reporting, and **abliterated models (Qwen4 on Vast.ai)** only for tasks that hit safety refusals (offensive probing, payload crafting, exploit verification).

---

## 1. What Already Works Today (Stock ARTEX, Zero Code Changes)

From inspecting `BaaRai/ARTEX`'s `server/task_llm.go` and `docs/ARCHITECTURE.md`, ARTEX already splits execution into **5 distinct agent roles**:
- `goals` (goal decomposition)
- `planner` (strategy, asset graph review, intent dispatch)
- `worker` (tool execution and probing)
- `mainagent` (operator chat and steering)
- `retester` (vulnerability retest loop)

And **System -> Agents** already lets you pin specific roles to different LLM profiles from **System -> LLM**:
- Add **two profiles** in **System -> LLM**:
  1. `Claude / Gemini` (aligned frontier model, fast, huge context, no GPU rental needed)
  2. `Qwen4 Abliterated` (`http://host.docker.internal:8000/v1` on Vast.ai)
- In **System -> Agents**:
  - Pin **`Main Agent` (Chat)** and **`Goals`** (and optionally **`Planner`**) to the **aligned frontier model**.
  - Pin **`Worker`** (and **`Retester`**) to **`Qwen4 Abliterated`** (or follow the task default set to Qwen4).

**Immediate win today:** Operator chat, summaries, and goal decomposition stop consuming your Vast.ai RTX 3090's 4 slots, freeing the GPU strictly for workers.

---

## 2. What Is Missing in Stock ARTEX (Why We Want Our Own Fork)

Four specific gaps exist in stock `BaaRai/ARTEX`:

1. **Compaction & summarization still hit the active worker's model (`agent/compaction.go`).**
   - When a worker approaches its 32K slot limit, ARTEX asks the **same RTX 3090** to summarize the transcript, burning GPU time and thinking tokens on a pure summarization task that Gemini Neon / Claude can do in 2 seconds with a 200K+ context window.
2. **No alignment tier metadata on LLM profiles (`db/`, `server/task_llm.go`).**
   - Profiles only track format/URL/model, not whether a model is `aligned` (frontier) or `unrestricted` (abliterated). You cannot express a policy like "use aligned by default, escalate to unrestricted only when needed."
3. **Failover only triggers on billing/quota exhaustion (`server/task_llm.go`).**
   - `isQuotaExhaustedError` intentionally refuses to rotate providers on HTTP 400 content-filter blocks or model safety refusals. If an aligned Planner or Worker gets a refusal on a legitimate authorized test, it stalls instead of handing that turn to Qwen4 Abliterated.
4. **No one-shot engagement export bundle for ephemeral servers.**
   - Downloading Markdown report + JSON findings + bound HTTP proof evidence before destroying a Hetzner server currently takes multiple UI clicks.

---

## 3. Fork Roadmap (`JIBSER/ARTEX`)

### Milestone 1: Dedicated Compaction & Summary Model (Highest ROI, Smallest Diff)
- **Files to touch:** `agent/compaction.go`, `server/task_llm.go`, `db/` (system settings or agent profile key `compactor` / `summarizer`), `web/` (System -> Agents dropdown).
- **Behavior:** Allow configuring a separate LLM profile (`compaction_profile_id`) used exclusively for transcript compaction and executive/finding summaries (`report/`).
- **Result:** Qwen4 RTX 3090 slots only run offensive tool loops; Gemini Neon / Claude handles all summarization and compaction cleanly and cheaply.

### Milestone 2: Alignment Tiers on LLM Profiles (`aligned` vs `unrestricted`)
- **Files to touch:** `db/` migration (add `alignment_tier TEXT DEFAULT 'aligned'` to LLM profile table), `server/` LLM profile CRUD, `web/` LLM profile drawer badge & selector.
- **Behavior:** Every profile is tagged `aligned` (Claude, Gemini Neon, OpenAI) or `unrestricted` (Qwen4 abliterated). Tasks and roles can select an explicit profile OR a policy (`aligned_first_with_unrestricted_fallback`, `unrestricted_only`, `aligned_only`).

### Milestone 3: Refusal-Aware Automatic Escalation
- **Files to touch:** `agent/provider.go`, `agent/providerstop.go`, `server/task_llm.go`.
- **Behavior:**
  - Detect provider policy refusals (e.g. Anthropic/OpenAI/Gemini `content_filter` / `refusal` stop reasons, HTTP 400 safety-filter errors, or empty tool-call refusal responses).
  - When a task/role uses `aligned_first_with_unrestricted_fallback`, automatically retry **only that refused turn** (or pin that intent) on the configured `unrestricted` profile (Qwen4 on Vast.ai).
  - Record every escalation in `llmActivityMetadata` (`reason: "alignment_refusal"`) so the audit trail shows exactly which turns needed the abliterated model vs the aligned model.
- **Bonus:** Lets you run recon, passive analysis, planning, and reporting **without even renting a Vast.ai GPU**, and only spin up Vast.ai when active offensive probing / refusal escalation is needed!

### Milestone 4: Scriptable Engagement Export Endpoint
- **Files to touch:** `server/task_archive_package.go`, `report/report.go`, `server/finding_traffic_export.go`.
- **Behavior:** Single authenticated endpoint `GET /api/tasks/{id}/bundle` (or `POST /api/export/all`) returning a zip/tarball containing `report.md`, `findings.json`, `findings.csv`, and verified `proof` traffic exchanges so `scripts/collect-results.sh` can archive everything in one command before `hcloud server delete`.

---

## 4. Maintaining the Fork Cleanly

1. Fork `https://github.com/BaaRai/ARTEX` -> `https://github.com/JIBSER/ARTEX`.
2. Keep `main` tracking upstream `BaaRai/ARTEX` (`git remote add upstream https://github.com/BaaRai/ARTEX.git`) and keep our customizations on a clean branch (e.g. `jibser-custom`) so upstream security and sandbox fixes rebase cleanly.
3. Deploy via our harness with:
   ```bash
   ARTEX_REPO="https://github.com/JIBSER/ARTEX.git" ARTEX_BRANCH="jibser-custom" bash scripts/setup-hetzner.sh
   ```
4. Respect AGPL-3.0: if modified ARTEX is ever exposed to external users over a network, AGPL-3.0 requires making the modified source available to those users (internal private use by JIBSER has no external distribution requirement).
