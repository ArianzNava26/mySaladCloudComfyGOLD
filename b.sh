#!/usr/bin/env bash
set -Eeuo pipefail

# LTX-2.5 model downloader for ComfyUI (Vast.ai / Linux)
# Downloads the 6 files listed by the official ComfyUI LTX-2.5 I2V template.
# Set COMFYUI_DIR if auto-detection cannot locate your ComfyUI directory.
# Set DOWNLOAD_PROMPT_ENHANCER=0 to skip the optional Gemma E2B prompt enhancer.

DOWNLOAD_PROMPT_ENHANCER="${DOWNLOAD_PROMPT_ENHANCER:-1}"
COMFYUI_DIR="${COMFYUI_DIR:-}"

log() { printf '\n\033[1;36m[ LTX-2.5 ]\033[0m %s\n' "$*"; }
warn() { printf '\n\033[1;33m[ WARNING ]\033[0m %s\n' "$*" >&2; }
fail() {
  printf '\n\033[1;31m[ ERROR ]\033[0m %s\n' "$*" >&2
  exit 1
}

command -v curl >/dev/null 2>&1 || fail "curl belum terpasang. Install curl dahulu, lalu jalankan ulang skrip."
command -v df >/dev/null 2>&1 || fail "Perintah df tidak ditemukan."

# Find ComfyUI in common Vast.ai/container locations.
if [[ -z "$COMFYUI_DIR" ]]; then
  candidates=(
    "$PWD"
    "/default-comfyui-bundle/ComfyUI"
    "/root/ComfyUI"
    "/app/ComfyUI"
    "/opt/ComfyUI"
    "$HOME/ComfyUI"
  )

  for candidate in "${candidates[@]}"; do
    if [[ -d "$candidate/models" && (-d "$candidate/custom_nodes" || -d "$candidate/output" || "$candidate" == "$PWD") ]]; then
      COMFYUI_DIR="$candidate"
      break
    fi
  done

  if [[ -z "$COMFYUI_DIR" ]]; then
    for parent in /default-comfyui-bundle /root /app /opt; do
      [[ -d "$parent" ]] || continue
      found="$(find "$parent" -maxdepth 3 -type d -name ComfyUI -print -quit 2>/dev/null || true)"
      if [[ -n "$found" && -d "$found/models" ]]; then
        COMFYUI_DIR="$found"
        break
      fi
    done
  fi
fi

[[ -n "$COMFYUI_DIR" ]] || fail "Folder ComfyUI tidak terdeteksi. Jalankan dengan: COMFYUI_DIR=/path/ke/ComfyUI bash install_ltx25_models.sh"
[[ -d "$COMFYUI_DIR" ]] || fail "Folder ComfyUI tidak ada: $COMFYUI_DIR"

COMFYUI_DIR="$(cd "$COMFYUI_DIR" && pwd)"
MODELS_DIR="$COMFYUI_DIR/models"
mkdir -p "$MODELS_DIR/diffusion_models" \
  "$MODELS_DIR/text_encoders" \
  "$MODELS_DIR/vae" \
  "$MODELS_DIR/latent_upscale_models"

log "ComfyUI ditemukan: $COMFYUI_DIR"

free_kb="$(df -Pk "$COMFYUI_DIR" | awk 'NR==2 {print $4}')"
free_gb="$((free_kb / 1024 / 1024))"
log "Ruang kosong di disk tujuan: ${free_gb} GiB"
if ((free_gb < 60)); then
  warn "Ruang kosong kurang dari 60 GiB. Semua file mungkin tidak muat. Dokumentasi LTX menyarankan menyiapkan 100 GB+ ruang kosong untuk model dan cache."
fi

cat <<'INFO'
Sebelum mengunduh:
1. Pastikan Anda sudah membuka halaman LTX-2.5 di Hugging Face dan menyetujui/meminta akses lisensinya.
2. Siapkan Hugging Face User Access Token dengan izin Read.
3. Token akan diminta secara tersembunyi dan tidak ditulis ke file skrip.
INFO

read -r -s -p "Paste Hugging Face Read token, lalu tekan Enter: " HF_TOKEN
printf '\n'
[[ -n "$HF_TOKEN" ]] || fail "Token kosong. Buat token Hugging Face dengan izin Read, lalu jalankan ulang."

# Keep the authorization header in a private temporary curl config, not in the process arguments.
AUTH_CONFIG="$(mktemp)"
chmod 600 "$AUTH_CONFIG"
trap 'rm -f "$AUTH_CONFIG"' EXIT
printf 'header = "Authorization: Bearer %s"\n' "$HF_TOKEN" >"$AUTH_CONFIG"
unset HF_TOKEN

# Download to .part first so interrupted downloads can be resumed safely.
download_model() {
  local repo="$1"
  local remote_path="$2"
  local target_dir="$3"
  local filename="${remote_path##*/}"
  local destination="$MODELS_DIR/$target_dir/$filename"
  local partial="${destination}.part"
  local url="https://huggingface.co/${repo}/resolve/main/${remote_path}"

  if [[ -s "$destination" ]]; then
    log "Sudah ada, dilewati: $target_dir/$filename"
    return 0
  fi

  log "Mengunduh: $target_dir/$filename"
  log "Sumber: $repo"

  if ! curl --config "$AUTH_CONFIG" \
    --fail --location --show-error --progress-bar \
    --retry 5 --retry-delay 3 --retry-connrefused \
    --continue-at - \
    --output "$partial" \
    "$url"; then
    warn "Unduhan gagal: $filename"
    warn "File parsial disimpan di: $partial"
    warn "Jalankan skrip ini lagi untuk mencoba melanjutkan unduhan."
    return 1
  fi

  [[ -s "$partial" ]] || fail "File hasil unduhan kosong: $filename"
  mv -f "$partial" "$destination"
  log "Selesai: $target_dir/$filename"
}

# Core image-to-video + synchronized audio model files.
download_model "Lightricks/LTX-2.5" \
  "diffusion_models/ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors" \
  "diffusion_models"

download_model "Lightricks/LTX-2.5" \
  "text_encoders/gemma4-12b-with-proj-ltx-2.5-comfy-int8-convrot.safetensors" \
  "text_encoders"

download_model "Lightricks/LTX-2.5" \
  "vae/ltx-2.5-video-vae-bf16.safetensors" \
  "vae"

download_model "Lightricks/LTX-2.5" \
  "vae/ltx-2.5-audio-vae-bf16.safetensors" \
  "vae"

download_model "Lightricks/LTX-2.5" \
  "latent_upscale_models/ltx-2.5-latent-spatial-upscaler-x2-bf16-1.0.safetensors" \
  "latent_upscale_models"

# Optional: only needed when Prompt Enhance is enabled in the workflow.
if [[ "$DOWNLOAD_PROMPT_ENHANCER" == "1" ]]; then
  download_model "Comfy-Org/gemma-4" \
    "text_encoders/gemma4_e2b_it_int8_convrot.safetensors" \
    "text_encoders"
else
  log "Gemma E2B prompt enhancer dilewati (DOWNLOAD_PROMPT_ENHANCER=0)."
fi

log "Pemeriksaan akhir file model:"
find "$MODELS_DIR/diffusion_models" "$MODELS_DIR/text_encoders" "$MODELS_DIR/vae" "$MODELS_DIR/latent_upscale_models" \
  -maxdepth 1 -type f -name '*.safetensors' -printf '%p  (%s bytes)\n' | sort

log "Semua unduhan yang diminta selesai. Restart ComfyUI atau refresh daftar model."

bash mySaladCloudComfyGOLD/c.sh
