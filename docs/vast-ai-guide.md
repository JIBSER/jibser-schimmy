# Vast.ai GPU Guide (Qwen4-35B-A3B Abliterated GGUF)

How to rent, wire up, monitor, and destroy a cheap EU GPU container on Vast.ai for `huihui-ai/Huihui-Qwen4-35B-A3B-abliterated-GGUF`.

---

## 1. Why No KVM VM Is Needed
Standard Vast.ai instances are **containers** (cannot run Docker inside Docker). Because **ARTEX runs on Hetzner** and Vast.ai runs **only `llama-server`**, you do **not** need a KVM VM. Normal containers are cheaper, boot faster, and support datacenter GPUs (A100/H100).

## 2. Why `llama-server` (Not vLLM) and How Qwen4 Fits on 24 GB VRAM
- `Huihui-Qwen4-35B-A3B-abliterated-GGUF` is a **GGUF** repo, so it runs on `llama.cpp` (`llama-server`), which ships prebuilt Ubuntu CUDA 12.8 x64 binaries (zero compiling, installs in 5 seconds).
- Qwen4-35B-A3B splits into two files:
  - `00001-of-00002.gguf`: main MoE neural network weights (`20.5 GB` for `UD-IQ4_XS`, `24.7 GB` for `UD-Q4_K_XL`). Loaded onto GPU (`-ngl 99`).
  - `00002-of-00002.gguf`: **11.5 GB N-gram (per-layer token embedding) lookup table**. Because dictionary lookups need almost no GPU compute, `-ot "per_layer_token_embd=CPU"` + `--load-mode mmap --lazy-mode on` keeps this 11.5 GB table in **host CPU RAM**, letting the 35B model run at 40 to 54 tok/s on a single 24 GB RTX 3090.

---

## 3. Exact Vast.ai Search Filters

1. **Before renting (once per Hetzner server):** Paste Hetzner's `/root/.ssh/id_ed25519.pub` into **Vast.ai -> Account -> SSH Keys**. Vast.ai injects your saved SSH keys when the container launches.
2. **Select Template:** `PyTorch (Vast)` (`vastai/pytorch`, **SSH** launch mode).
3. **Left-sidebar filters:**
   - **Container Size (Disk Space):** `60 GB` (for `UD-IQ4_XS`) or `100 GB` (for `UD-Q4_K_XL`)
   - **Host Reliability:** `>= 98%`
   - **Min CUDA Version:** `12.4`
   - **GPU Count:** `1`
   - **GPU Total RAM:** `>= 24 GB` (budget) or `>= 40 GB` (bigger context/quant)
   - **CPU RAM:** `>= 32 GB` (`64 GB` preferred for N-gram table + OS headroom)
   - **Internet Download Speed:** `>= 500 Mbps` (downloads 32 GB in ~1 to 2 minutes)
   - **Region:** `Europe` (low latency to Hetzner EU)
   - **Sort:** `Price (inc. storage)` lowest first

### Recommended GPU Tiers
| Tier | GPU | Typical EU Price | Quant & Slots | Notes |
| --- | --- | --- | --- | --- |
| **Budget (verified)** | `1x RTX 3090` (24 GB) or `1x RTX 4090` (24 GB) | ~\$0.25 to \$0.35/hr | `UD-IQ4_XS`, **2 slots x 64K** (`--no-reasoning-preserve`, `--reasoning-budget 1536`) | Verified at 21.3/24 GB VRAM, 100% util, **107 tok/s**, **6 to 8s/turn** when non-workers are on OpenRouter. Set ARTEX context window to `56` (use `26` if running `4 x 32K`). |
| **Balanced upgrade** | `1x A100 PCIe` (40 GB) or `1x L40S / A6000` (48 GB) | ~\$0.50 to \$0.75/hr | `UD-Q4_K_XL`, 4 slots x 64K | Higher quant + 4 concurrent 64K slots. Set ARTEX context window to `56` to `60`. |
| **Heavy / no compromises** | `1x A100` (80 GB) or `1x RTX PRO 6000` (96 GB) | ~\$1.00 to \$1.80/hr | `UD-Q4_K_XL` or `Q8_0`, 5 slots x 128K | Full 128K context with zero squeezing. |

### GPUs to Skip
- **`CMP 170HX`:** Old mining card with slow PCIe 2.0 and CUDA quirks for modern inference.
- **`GB10` (Grace Blackwell / DGX Spark):** ARM64 (`Cortex-A725`) with lower memory bandwidth (~222 GB/s vs RTX 3090's 803 GB/s) and requires ARM64 binaries instead of x64.

---

## 4. Connecting & Launching Qwen4

1. After clicking **Rent**, wait for **Instances** to show **Running** (green).
2. **Do not click Open/Jupyter** (if your browser downloads `jvastai_root.cer`, ignore and delete it; that is just a Jupyter HTTPS cert we do not use).
3. Click the **`>_`** (SSH) icon and copy `<VAST_HOST>` and `<VAST_PORT>` from the **Direct ssh connect** line (`ssh -p PORT root@HOST`).
4. On the **Hetzner server**, run:
   ```bash
   # Default (24 GB GPU, UD-IQ4_XS, 2 slots x 64K + capped 1536 thinking tokens):
   bash scripts/start-vast-qwen4.sh <VAST_HOST> <VAST_PORT>

   # Legacy 4 x 32K (only if all ARTEX roles share the GPU without OpenRouter):
   bash scripts/start-vast-qwen4.sh <VAST_HOST> <VAST_PORT> UD-IQ4_XS 4 131072

   # Upgrade (40-48 GB GPU, UD-Q4_K_XL, 4 slots x 64K):
   bash scripts/start-vast-qwen4.sh <VAST_HOST> <VAST_PORT> UD-Q4_K_XL 4 262144
   ```

### Known Gotchas Already Handled in `start-vast-qwen4.sh`
- Uses **`pkill -x llama-server`** (exact process name), never `pkill -f llama-server` (which would match and kill the remote `ssh` bash command line itself!).
- Redirects stdin with `< /dev/null` on `nohup ... &` so `ssh` returns cleanly instead of hanging.
- Binds the SSH tunnel only to Docker's bridge gateway (`DOCKER_GW:8000`), never `0.0.0.0:8000`.

---

## 5. Optional: Managing Vast.ai via CLI (API Key)
If you prefer terminal control over clicking in the web UI (never commit your API key!):
```bash
apt-get install -y python3-venv
python3 -m venv /opt/vast
/opt/vast/bin/pip install -q vastai
ln -sf /opt/vast/bin/vastai /usr/local/bin/vastai

vastai set api-key "<YOUR_VAST_API_KEY>"
vastai create ssh-key "$(cat ~/.ssh/id_ed25519.pub)"
vastai show instances
vastai destroy instance <INSTANCE_ID>
```

---

## 6. Stopping Billing
Always click **Destroy** (trash icon) or run `vastai destroy instance <ID>`. **Never just click Stop**: stopped Vast.ai instances keep charging daily disk storage.
