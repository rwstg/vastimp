#!/bin/bash
# =============================================================================
# ComfyUI provisioning script for Vast.ai (vastai/comfy template)
#
# Template environment variables:
#   CIVITAI_TOKEN  - required for the Civitai LoRAs
#   HF_TOKEN       - optional (only needed for gated/private HF repos)
#   CIVITAI_HOST   - optional, defaults to civitai.red (use civitai.com if needed)
#
# Re-runs are cheap: existing files are skipped.
# Log: /workspace/provision.log
# =============================================================================
set -uo pipefail

mkdir -p /workspace
exec > >(tee -a /workspace/provision.log) 2>&1
echo "=== Provisioning started: $(date) ==="

COMFY="/workspace/ComfyUI"
CIVITAI_HOST="${CIVITAI_HOST:-civitai.red}"
STATE_DIR="/workspace/.provision"
mkdir -p "$STATE_DIR"

# Use the ComfyUI venv if the template provides one
if [ -f /venv/main/bin/activate ]; then
    # shellcheck disable=SC1091
    source /venv/main/bin/activate
fi

# ---------------------------------------------------------------------------
# Resources
# ---------------------------------------------------------------------------

# "target_dir|url"
HF_FILES=(
    #"diffusion_models|https://huggingface.co/lodestones/Kroma/resolve/main/kroma-v0.3.1-turbo-opd.safetensors"
    #"diffusion_models|https://huggingface.co/silveroxides/Kroma-Quant/resolve/main/kroma-v0.3.1-turbo-opd-int8-convrot.safetensors"
    #"diffusion_models|https://huggingface.co/jakethessmake/Krea-Kroma-v0.3.1-Turbo-OPD-ComfyUI-Quants/resolve/main/krea_kroma_v0.3.1_turbo_opd_int8_convrot.safetensors"
    "diffusion_models|https://huggingface.co/kleitpon/lustify-v10-krea-turbo-int8-convrot/resolve/main/lustify-v10-krea-turbo-int8_convrot.safetensors"
    #"text_encoders|https://huggingface.co/John2386/fullgreed/resolve/515e482855cd0b08eb5a4c5ecb620247ceb21bdd/qwen3vl_4b_bf16.safetensors"
    "text_encoders|https://huggingface.co/Comfy-Org/Qwen3-VL/resolve/main/text_encoders/qwen3vl_4b_fp8_scaled.safetensors"
    "vae|https://huggingface.co/Comfy-Org/Qwen-Image/resolve/main/split_files/vae/qwen_image_vae.safetensors"

    "loras|https://huggingface.co/rawasch/KreaCharLoras/resolve/main/Lilhar-000060.safetensors"
    "loras|https://huggingface.co/rawasch/KreaCharLoras/resolve/main/fxydi-000060.safetensors"
    "loras|https://huggingface.co/rawasch/KreaCharLoras/resolve/main/Tifroug-2ndAttempt-000060.safetensors"
    "loras|https://huggingface.co/rawasch/KreaCharLoras/resolve/main/Loyla-000060.safetensors"
)

# "name|civitai version ID"
CIVITAI_LORAS=(
	# NSFW
    "Realism Engine|3109006"
    "Anal Helper|3105253"
    #"Capitan01R Krea2 TextFusion Refusal-Reduction|3413867"
	
	# Positions
    "Suspended / Lifted Double Penetration|3323436"
    "Mounted Doggystyle DP|3156267"
	
	# Sliders
    "Breast Size Slider|3131773"	
    "Penis Size Slider|3154138"	
    "Realistic Slider|3066073"
    "Depth Charge|3379683"
    "Leg Length Slider|3442797"
    "NSFW Helper Slider|3130045"
    #"Detail Slider|3121642"		
    #"Skin Detail|3097834"		
	
	# Misc
    "Natural Emotions and Expressions|3462962"		
    "facial, bukkake and cum smeared|3258747"		
    "krea2 equine penis|3209760"		
)

# "repo url"
CUSTOM_NODES=(
    "https://github.com/rgthree/rgthree-comfy"
)

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

download_hf() {
    local subdir="$1" url="$2"
    local dir="$COMFY/models/$subdir"
    local file="${url##*/}"; file="${file%%\?*}"
    mkdir -p "$dir"

    if [ -s "$dir/$file" ]; then
        echo "[skip] $subdir/$file already exists"
        return 0
    fi

    echo "[hf] downloading $subdir/$file"
    local auth=()
    [ -n "${HF_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $HF_TOKEN")

    if curl -fL --retry 3 --retry-delay 5 "${auth[@]}" -o "$dir/$file.part" "$url"; then
        mv "$dir/$file.part" "$dir/$file"
        echo "[ok]   $subdir/$file"
    else
        rm -f "$dir/$file.part"
        echo "[FAIL] $subdir/$file"
        return 1
    fi
}

download_civitai_lora() {
    local name="$1" version_id="$2"
    local dir="$COMFY/models/loras"
    local marker="$STATE_DIR/civitai_${version_id}.done"
    mkdir -p "$dir"

    if [ -f "$marker" ]; then
        echo "[skip] LoRA '$name' ($version_id) already downloaded"
        return 0
    fi
    if [ -z "${CIVITAI_TOKEN:-}" ]; then
        echo "[FAIL] LoRA '$name': CIVITAI_TOKEN is not set"
        return 1
    fi

    echo "[civitai] downloading '$name' (version $version_id)"
    local tmp
    tmp="$(mktemp -d "$STATE_DIR/dl.XXXXXX")"

    # The real filename comes from the Content-Disposition header (-J)
    if (cd "$tmp" && curl -fL -J -O --retry 3 --retry-delay 5 \
            "https://${CIVITAI_HOST}/api/download/models/${version_id}?token=${CIVITAI_TOKEN}") \
        && [ -n "$(ls -A "$tmp")" ]; then
        mv "$tmp"/* "$dir"/
        touch "$marker"
        echo "[ok]   LoRA '$name'"
        rmdir "$tmp" 2>/dev/null || true
    else
        echo "[FAIL] LoRA '$name' (version $version_id)"
        rm -rf "$tmp"
        return 1
    fi
}

install_node() {
    local repo="$1"
    local name; name="$(basename "$repo" .git)"
    local dir="$COMFY/custom_nodes/$name"

    if [ -d "$dir/.git" ]; then
        echo "[skip] node $name already installed"
    else
        echo "[git] cloning $name"
        git clone --depth 1 "$repo" "$dir" || { echo "[FAIL] node $name"; return 1; }
    fi

    if [ -f "$dir/requirements.txt" ]; then
        pip install -q -r "$dir/requirements.txt" || echo "[warn] pip requirements for $name failed"
    fi
    echo "[ok]   node $name"
}

# ---------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------

if [ ! -d "$COMFY" ]; then
    echo "ERROR: $COMFY not found - check the ComfyUI path of this template"
    exit 1
fi

# Ensure JupyterLab is installed and running on port 8080
if ! command -v jupyter-lab &> /dev/null && [ ! -f /venv/main/bin/jupyter-lab ]; then
    /venv/main/bin/pip install --no-cache-dir jupyterlab
fi

if ! pgrep -f "jupyter-lab" > /dev/null; then
    nohup /venv/main/bin/jupyter-lab \
        --ip=0.0.0.0 \
        --port=8080 \
        --no-browser \
        --allow-root \
        --ServerApp.token='' \
        --ServerApp.password='' \
        > /var/log/jupyter.log 2>&1 &
fi

# Custom nodes first (quick), then downloads in parallel
for repo in "${CUSTOM_NODES[@]}"; do
    install_node "$repo"
done

pids=()
for entry in "${HF_FILES[@]}"; do
    download_hf "${entry%%|*}" "${entry#*|}" &
    pids+=($!)
done
for entry in "${CIVITAI_LORAS[@]}"; do
    download_civitai_lora "${entry%%|*}" "${entry#*|}" &
    pids+=($!)
done

failed=0
for pid in "${pids[@]}"; do
    wait "$pid" || failed=$((failed + 1))
done

echo "=== Provisioning finished: $(date) - failed downloads: $failed ==="
exit 0
