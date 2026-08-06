#!/bin/bash
# MiniMax H3 provisioning script for the ai-dock/comfyui RunPod template.
#
# What this does on container boot:
#   1. Downloads the MiniMax H3 model files (diffusion models, text encoder, VAEs)
#      from the gated Comfy-Org/MiniMax-H3 HuggingFace repo into persistent
#      network-volume storage, and symlinks them into ComfyUI/models/.
#   2. Downloads the three official MiniMax H3 workflow templates (T2V/I2V/R2V)
#      from Comfy-Org/workflow_templates into ComfyUI's user workflows folder.
#   3. Installs the optional KJNodes custom node (Sage Attention speed-up).
#
# Requirements (set as RunPod pod env vars):
#   HF_TOKEN  - a HuggingFace access token for an account that has accepted the
#               "minimax-h3-community-license-agreement" on
#               https://huggingface.co/Comfy-Org/MiniMax-H3
#
# This file is meant to be pointed to by the pod's PROVISIONING_SCRIPT env var
# (raw URL). It is sourced by ai-dock's init.sh, so it only defines functions
# and then calls provisioning_start at the very end - do not "exec" or run it
# standalone in a plain shell without ai-dock's environment sourced.

# --- Files to fetch -----------------------------------------------------

HF_REPO_URL="https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/main"

DIFFUSION_MODELS=(
    "${HF_REPO_URL}/diffusion_models/minimax_h3_fl2va_pruned_int8_convrot.safetensors"   # used by T2V + I2V
    "${HF_REPO_URL}/diffusion_models/minimax_h3_ref2va_pruned_int8_convrot.safetensors"  # used by R2V
)

TEXT_ENCODER_MODELS=(
    "${HF_REPO_URL}/text_encoders/qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors"
)

VAE_MODELS=(
    "${HF_REPO_URL}/vae/minimax_h3_video_vae_fp16.safetensors"
    "${HF_REPO_URL}/vae/minimax_h3_audio_vae_fp32.safetensors"
)

WORKFLOW_JSON_URLS=(
    "https://raw.githubusercontent.com/Comfy-Org/workflow_templates/main/templates/video_minimax_h3_t2v.json"
    "https://raw.githubusercontent.com/Comfy-Org/workflow_templates/main/templates/video_minimax_h3_i2v.json"
    "https://raw.githubusercontent.com/Comfy-Org/workflow_templates/main/templates/video_minimax_h3_r2v.json"
)

NODES=(
    "https://github.com/kijai/ComfyUI-KJNodes"
)

### --- everything below follows ai-dock's own provisioning conventions --- ###

function provisioning_start() {
    source /opt/ai-dock/etc/environment.sh
    source /opt/ai-dock/bin/venv-set.sh comfyui

    provisioning_print_header

    if ! provisioning_has_valid_hf_token; then
        printf "\nWARNING: HF_TOKEN is missing or invalid. MiniMax-H3 is a gated repo -\n"
        printf "set HF_TOKEN in the pod's environment variables and make sure that\n"
        printf "account has accepted the license on huggingface.co/Comfy-Org/MiniMax-H3\n"
        printf "Model downloads will fail without it.\n\n"
    fi

    provisioning_get_nodes

    provisioning_get_models \
        "${WORKSPACE}/storage/stable_diffusion/models/diffusion_models" \
        "${DIFFUSION_MODELS[@]}"
    provisioning_get_models \
        "${WORKSPACE}/storage/stable_diffusion/models/text_encoders" \
        "${TEXT_ENCODER_MODELS[@]}"
    provisioning_get_models \
        "${WORKSPACE}/storage/stable_diffusion/models/vae" \
        "${VAE_MODELS[@]}"

    provisioning_link_model_dir "diffusion_models"
    provisioning_link_model_dir "text_encoders"
    provisioning_link_model_dir "vae"

    provisioning_get_workflows

    provisioning_print_end
}

# Older ai-dock images may not already symlink models/<type> -> the shared
# workspace storage dir for newer folder names like diffusion_models /
# text_encoders, so make sure the link exists ourselves (no-op if it does).
function provisioning_link_model_dir() {
    local type="$1"
    local src="${WORKSPACE}/storage/stable_diffusion/models/${type}"
    local dest="/opt/ComfyUI/models/${type}"
    mkdir -p "$src"
    if [[ ! -e "$dest" ]]; then
        ln -s "$src" "$dest"
    fi
}

function provisioning_get_workflows() {
    local dir="/opt/ComfyUI/user/default/workflows/minimax_h3"
    mkdir -p "$dir"
    for url in "${WORKFLOW_JSON_URLS[@]}"; do
        printf "Downloading workflow: %s\n" "${url}"
        curl -fsSL "$url" -o "${dir}/$(basename "$url")"
    done
}

function pip_install() {
    if [[ -z $MAMBA_BASE ]]; then
            "$COMFYUI_VENV_PIP" install --no-cache-dir "$@"
        else
            micromamba run -n comfyui pip install --no-cache-dir "$@"
        fi
}

function provisioning_get_nodes() {
    for repo in "${NODES[@]}"; do
        dir="${repo##*/}"
        path="/opt/ComfyUI/custom_nodes/${dir}"
        requirements="${path}/requirements.txt"
        if [[ -d $path ]]; then
            if [[ ${AUTO_UPDATE,,} != "false" ]]; then
                printf "Updating node: %s...\n" "${repo}"
                ( cd "$path" && git pull )
                if [[ -e $requirements ]]; then
                   pip_install -r "$requirements"
                fi
            fi
        else
            printf "Downloading node: %s...\n" "${repo}"
            git clone "${repo}" "${path}" --recursive
            if [[ -e $requirements ]]; then
                pip_install -r "${requirements}"
            fi
        fi
    done
}

function provisioning_get_models() {
    if [[ -z $2 ]]; then return 1; fi

    dir="$1"
    mkdir -p "$dir"
    shift
    arr=("$@")
    printf "Downloading %s model(s) to %s...\n" "${#arr[@]}" "$dir"
    for url in "${arr[@]}"; do
        printf "Downloading: %s\n" "${url}"
        provisioning_download "${url}" "${dir}"
        printf "\n"
    done
}

function provisioning_print_header() {
    printf "\n##############################################\n#                                            #\n#     Provisioning MiniMax H3 for ComfyUI    #\n#                                            #\n#   Large model files - this will take a     #\n#           while on first boot               #\n#                                            #\n##############################################\n\n"
}

function provisioning_print_end() {
    printf "\nProvisioning complete: Web UI will start now\n\n"
}

function provisioning_has_valid_hf_token() {
    [[ -n "$HF_TOKEN" ]] || return 1
    url="https://huggingface.co/api/whoami-v2"

    response=$(curl -o /dev/null -s -w "%{http_code}" -X GET "$url" \
        -H "Authorization: Bearer $HF_TOKEN" \
        -H "Content-Type: application/json")

    if [ "$response" -eq 200 ]; then
        return 0
    else
        return 1
    fi
}

# Download from $1 URL to $2 dir
function provisioning_download() {
    if [[ -n $HF_TOKEN && $1 =~ ^https://([a-zA-Z0-9_-]+\.)?huggingface\.co(/|$|\?) ]]; then
        auth_token="$HF_TOKEN"
    fi
    if [[ -n $auth_token ]]; then
        wget --header="Authorization: Bearer $auth_token" -qnc --content-disposition --show-progress -e dotbytes="${3:-4M}" -P "$2" "$1"
    else
        wget -qnc --content-disposition --show-progress -e dotbytes="${3:-4M}" -P "$2" "$1"
    fi
}

provisioning_start
