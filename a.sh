#!/usr/bin/env bash
# Wan 2.2 I2V model installer for ComfyUI
# Downloads the 6 official Comfy-Org files directly to their final ComfyUI model folders.
# Uses resumable curl downloads, retries, SHA-256 verification, and Safetensors header checks.
# A file is only moved into its final name after every check succeeds.
#
# Usage:
#   bash download_wan22_i2v_models.sh
#   bash download_wan22_i2v_models.sh /default-comfyui-bundle/ComfyUI
#
# Optional environment variables:
#   COMFYUI_PYTHON=/venv/main/bin/python
#   DOWNLOAD_ATTEMPTS=3

set -Eeuo pipefail
IFS=$'\n\t'

COMFYUI_DIR="${1:-/default-comfyui-bundle/ComfyUI}"
MODELS_DIR="${COMFYUI_DIR%/}/models"
DOWNLOAD_ATTEMPTS="${DOWNLOAD_ATTEMPTS:-3}"
COMFYUI_PYTHON="${COMFYUI_PYTHON:-/venv/main/bin/python}"
LOG_FILE="${COMFYUI_DIR%/}/download_wan22_i2v_models.log"

# Pin the expected SHA-256 values so truncated files, HTML error pages, and
# unexpected upstream changes are never accepted as valid model files.
# Format: destination-relative-path|URL|SHA-256|approx-size
MODELS=(
  "loras/wan2.2_i2v_lightx2v_4steps_lora_v1_high_noise.safetensors|https://huggingface.co/Comfy-Org/Wan-2.2/resolve/main/split_files/loras/wan2.2_i2v_lightx2v_4steps_lora_v1_high_noise.safetensors|d176c808d6fc461999b68e321efcb7501b20b8c3797523ed0df14f7d1deff11e|1.23 GB"
  "loras/wan2.2_i2v_lightx2v_4steps_lora_v1_low_noise.safetensors|https://huggingface.co/Comfy-Org/Wan-2.2/resolve/main/split_files/loras/wan2.2_i2v_lightx2v_4steps_lora_v1_low_noise.safetensors|024f21de095bc8fad9809ded3e9e49a2e170dcf27075da8145ba7d60d8aab7f9|1.23 GB"
  "vae/wan_2.1_vae.safetensors|https://huggingface.co/Comfy-Org/Wan-2.1/resolve/main/split_files/vae/wan_2.1_vae.safetensors|2fc39d31359a4b0a64f55876d8ff7fa8d780956ae2cb13463b0223e15148976b|254 MB"
  "text_encoders/umt5_xxl_fp8_e4m3fn_scaled.safetensors|https://huggingface.co/Comfy-Org/Wan-2.2/resolve/main/split_files/text_encoders/umt5_xxl_fp8_e4m3fn_scaled.safetensors|c3355d30191f1f066b26d93fba017ae9809dce6c627dda5f6a66eaa651204f68|6.74 GB"
  "diffusion_models/wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors|https://huggingface.co/Comfy-Org/Wan-2.2/resolve/main/split_files/diffusion_models/wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors|6122e79d55e0f235698d11d657f3b196c5273c830da00b2b013c5a048d5e6a42|14.3 GB"
  "diffusion_models/wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors|https://huggingface.co/Comfy-Org/Wan-2.2/resolve/main/split_files/diffusion_models/wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors|5471a457b6ac404202a5fbe6c11595a3d5641fc766b00f38763f72303fffc21e|14.3 GB"
)

log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
die() {
  log "ERROR: $*" >&2
  exit 1
}

if [[ ! -d "$COMFYUI_DIR" ]]; then
  die "ComfyUI folder not found: $COMFYUI_DIR. Usage: bash $0 [/path/to/ComfyUI]"
fi

for cmd in curl sha256sum awk df stat mv rm mkdir date; do
  command -v "$cmd" >/dev/null 2>&1 || die "Required command not installed: $cmd"
done

mkdir -p \
  "$MODELS_DIR/loras" \
  "$MODELS_DIR/vae" \
  "$MODELS_DIR/text_encoders" \
  "$MODELS_DIR/diffusion_models"

# Keep a record of downloads and checks in the ComfyUI folder.
exec > >(tee -a "$LOG_FILE") 2>&1

# Avoid two copies of this installer downloading to the same paths simultaneously.
if command -v flock >/dev/null 2>&1; then
  exec 9>/tmp/wan22_i2v_model_downloader.lock
  flock -n 9 || die "Another Wan 2.2 model download script is already running."
fi

sha256_of() { sha256sum -- "$1" | awk '{print $1}'; }

verify_sha256() {
  local file="$1" expected="$2" actual
  [[ -s "$file" ]] || return 1
  actual="$(sha256_of "$file")"
  [[ "$actual" == "$expected" ]]
}

# The ComfyUI environment has safetensors installed. Validate the actual file
# header as an additional check after SHA-256 (without loading all tensors into RAM).
validate_safetensors() {
  local file="$1"
  local py="$COMFYUI_PYTHON"

  if [[ ! -x "$py" ]]; then
    py="$(command -v python3 || true)"
  fi
  [[ -n "$py" && -x "$py" ]] || die "Python interpreter not found; cannot validate Safetensors header. Set COMFYUI_PYTHON."

  "$py" - "$file" <<'PY'
import sys
from safetensors import safe_open

path = sys.argv[1]
with safe_open(path, framework="pt", device="cpu") as sf:
    keys = sf.keys()
    if not keys:
        raise SystemExit("Safetensors file has no tensors")
    print(f"Safetensors header OK: {len(keys)} tensors")
PY
}

# Run curl with resume support. If a resumed file fails the hash, retry the
# entire download from zero; never move an unverified .part file to its final name.
download_one() {
  local relpath="$1" url="$2" expected="$3" approx_size="$4"
  local dest="$MODELS_DIR/$relpath"
  local part="$dest.part"
  local attempt

  log "----------------------------------------------------------------"
  log "Model: $relpath ($approx_size)"

  if [[ -f "$dest" ]]; then
    if verify_sha256 "$dest" "$expected"; then
      log "SHA-256 already matches. Checking Safetensors header..."
      validate_safetensors "$dest"
      log "Already valid; skipping download."
      return 0
    fi
    log "Existing file is incomplete/invalid (SHA-256 mismatch); removing it before re-download."
    rm -f -- "$dest"
  fi

  for ((attempt = 1; attempt <= DOWNLOAD_ATTEMPTS; attempt++)); do
    log "Download attempt $attempt/$DOWNLOAD_ATTEMPTS"
    log "Free space at destination:"
    df -h "$MODELS_DIR"

    # Resume an existing partial transfer. curl follows Hugging Face redirects,
    # rejects HTTP 4xx/5xx, retries transient failures, and keeps progress visible.
    if curl --fail --location --show-error \
      --retry 10 --retry-all-errors --retry-delay 5 \
      --connect-timeout 30 --speed-time 180 --speed-limit 1024 \
      --continue-at - --output "$part" "$url"; then
      log "Download transfer completed. Verifying SHA-256..."
    else
      log "Transfer did not complete; keeping partial file so the next attempt can resume."
      if ((attempt < DOWNLOAD_ATTEMPTS)); then
        sleep 3
        continue
      fi
      die "Download failed after $DOWNLOAD_ATTEMPTS attempts: $relpath"
    fi

    if verify_sha256 "$part" "$expected"; then
      log "SHA-256 OK. Validating Safetensors header..."
      if validate_safetensors "$part"; then
        # Same filesystem (.part beside destination): final rename is atomic.
        mv -f -- "$part" "$dest"
        log "INSTALLED AND VERIFIED: $dest"
        return 0
      fi
      log "Safetensors header validation failed; discarding partial file."
    else
      log "SHA-256 mismatch; downloaded bytes are not the expected official file."
    fi

    # Never keep a checksum-failing file and resume from it; restart from zero.
    rm -f -- "$part"
    if ((attempt < DOWNLOAD_ATTEMPTS)); then
      log "Will retry from the beginning after a short pause."
      sleep 3
    fi
  done

  die "Could not download and validate $relpath. No bad file was installed."
}

log "Wan 2.2 I2V model installer started."
log "ComfyUI: $COMFYUI_DIR"
log "Model folders: $MODELS_DIR"
log "Log file: $LOG_FILE"
log "The full set is approximately 38 GB (35.4 GiB) if every file is missing."
log "Files are downloaded directly to the server; not to your local browser/PC."
log "Existing files are kept only if both SHA-256 and Safetensors header checks pass."

for entry in "${MODELS[@]}"; do
  IFS='|' read -r relpath url expected approx_size <<<"$entry"
  download_one "$relpath" "$url" "$expected" "$approx_size"
done

log "----------------------------------------------------------------"
log "SUCCESS: all six Wan 2.2 I2V model files are present and verified."
log "ComfyUI can now rescan the model folders. Refresh the model list or restart ComfyUI."
log "Download log saved at: $LOG_FILE"
bash mySaladCloudComfyGOLD/b.sh
