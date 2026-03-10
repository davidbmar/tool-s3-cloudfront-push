#!/usr/bin/env bash
# common.sh — Shared utilities for S3 + CloudFront deployment tool

set -euo pipefail

# ─── Colors ───────────────────────────────────────────────────────────────────
# Only use colors if stdout is a terminal (not piped or redirected)

if [[ -t 1 ]] && [[ "${TERM:-}" != "dumb" ]]; then
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[1;33m'
    BLUE='\033[0;34m'
    BOLD='\033[1m'
    NC='\033[0m'
else
    RED=''
    GREEN=''
    YELLOW=''
    BLUE=''
    BOLD=''
    NC=''
fi

# ─── Logging ──────────────────────────────────────────────────────────────────

log_info()    { echo -e "${BLUE}ℹ${NC}  $*"; }
log_success() { echo -e "${GREEN}✔${NC}  $*"; }
log_error()   { echo -e "${RED}✖${NC}  $*" >&2; }
log_warn()    { echo -e "${YELLOW}⚠${NC}  $*"; }
log_step()    { echo -e "\n${BOLD}▸ $*${NC}"; }

# ─── Prerequisites ────────────────────────────────────────────────────────────

require_commands() {
    local missing=()
    for cmd in "$@"; do
        if ! command -v "$cmd" &>/dev/null; then
            missing+=("$cmd")
        fi
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        log_error "Missing required commands: ${missing[*]}"
        log_error "Install them and try again."
        exit 1
    fi
}

# ─── AWS Identity ─────────────────────────────────────────────────────────────

check_aws_identity() {
    log_step "Checking AWS identity"
    local identity
    identity=$(aws sts get-caller-identity 2>&1) || {
        log_error "Failed to get AWS identity. Check your credentials."
        log_error "$identity"
        exit 1
    }

    local account arn
    account=$(echo "$identity" | jq -r '.Account')
    arn=$(echo "$identity" | jq -r '.Arn')

    echo -e "  Account: ${BOLD}${account}${NC}"
    echo -e "  ARN:     ${BOLD}${arn}${NC}"
    echo ""

    read -rp "Is this the correct AWS account? [Y/n] " confirm
    if echo "$confirm" | tr '[:upper:]' '[:lower:]' | grep -q '^n'; then
        log_error "Aborted. Switch AWS credentials and try again."
        exit 1
    fi

    # Export for use by callers
    AWS_ACCOUNT_ID="$account"
}

# ─── Config I/O ───────────────────────────────────────────────────────────────

CONFIG_FILE=".deploy-config.json"

read_config() {
    if [[ ! -f "$CONFIG_FILE" ]]; then
        log_error "Config file not found: $CONFIG_FILE"
        log_error "Run step2-onetime-create-s3-bucket-and-cloudfront-once-per-site.sh first to create infrastructure."
        exit 1
    fi
}

get_config_value() {
    jq -r ".$1 // empty" "$CONFIG_FILE"
}

write_config() {
    # Usage: write_config '{"key": "value", ...}'
    echo "$1" | jq '.' > "$CONFIG_FILE"
    log_success "Config saved to $CONFIG_FILE"
}

update_config() {
    # Usage: update_config '.key = "value"'
    local tmp
    tmp=$(jq "$1" "$CONFIG_FILE")
    echo "$tmp" > "$CONFIG_FILE"
}

# ─── Validation ───────────────────────────────────────────────────────────────

validate_bucket_name() {
    local name="$1"

    if [[ ${#name} -lt 3 || ${#name} -gt 63 ]]; then
        log_error "Bucket name must be 3-63 characters (got ${#name})."
        return 1
    fi
    if [[ "$name" =~ \. ]]; then
        log_error "Bucket name must not contain dots."
        return 1
    fi
    if ! [[ "$name" =~ ^[a-z0-9][a-z0-9-]*[a-z0-9]$ ]]; then
        log_error "Bucket name must be lowercase alphanumeric + hyphens, and start/end with alphanumeric."
        return 1
    fi
    return 0
}

# ─── Prompts ──────────────────────────────────────────────────────────────────

prompt_with_default() {
    local prompt="$1"
    local default="$2"
    local result

    if [[ -n "$default" ]]; then
        read -rp "$prompt [$default]: " result
        echo "${result:-$default}"
    else
        read -rp "$prompt: " result
        echo "$result"
    fi
}

prompt_yes_no() {
    local prompt="$1"
    local default="${2:-n}"
    local result

    if [[ "$default" == "y" ]]; then
        read -rp "$prompt [Y/n]: " result
        ! echo "$result" | tr '[:upper:]' '[:lower:]' | grep -q '^n'
    else
        read -rp "$prompt [y/N]: " result
        echo "$result" | tr '[:upper:]' '[:lower:]' | grep -q '^y'
    fi
}
