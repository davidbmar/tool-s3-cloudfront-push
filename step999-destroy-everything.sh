#!/usr/bin/env bash
# step999-destroy-everything.sh — Delete all AWS resources created by this tool
#
# Usage: ./step999-destroy-everything.sh
#
# This is IRREVERSIBLE. It will delete:
#   - All files in the S3 bucket
#   - The S3 bucket itself
#   - The CloudFront distribution
#   - The CloudFront Function (URL rewrite)
#   - The Origin Access Control
#   - The local .deploy-config.json

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  DESTROY ALL AWS RESOURCES${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo ""
echo "  This will PERMANENTLY DELETE everything created"
echo "  by this tool:"
echo ""
echo "    - All files in the S3 bucket"
echo "    - The S3 bucket itself"
echo "    - The CloudFront distribution"
echo "    - The CloudFront URL rewrite function"
echo "    - The Origin Access Control (OAC)"
echo "    - The local config file"
echo ""
echo "  Your site will go offline immediately."
echo ""
echo -e "  ${RED}THIS CANNOT BE UNDONE.${NC}"
echo ""

# ─── Prerequisites ────────────────────────────────────────────────────────────

require_commands aws jq

# ─── Load Config ──────────────────────────────────────────────────────────────

read_config

BUCKET_NAME=$(get_config_value "bucket_name")
REGION=$(get_config_value "region")
DIST_ID=$(get_config_value "distribution_id")
DIST_DOMAIN=$(get_config_value "distribution_domain")
OAC_ID=$(get_config_value "oac_id")

echo -e "  Resources to destroy:"
echo -e "    S3 Bucket:      ${BOLD}${BUCKET_NAME}${NC}"
echo -e "    Distribution:   ${BOLD}${DIST_ID}${NC} (${DIST_DOMAIN})"
echo -e "    OAC:            ${BOLD}${OAC_ID}${NC}"
echo ""

# ─── AWS Identity ─────────────────────────────────────────────────────────────

check_aws_identity

# ─── Confirm ──────────────────────────────────────────────────────────────────

echo ""
echo -e "  ${RED}Type the bucket name to confirm deletion:${NC}"
read -rp "  Bucket name: " CONFIRM_NAME

if [[ "$CONFIRM_NAME" != "$BUCKET_NAME" ]]; then
    log_error "Bucket name does not match. Aborting."
    exit 1
fi

echo ""
if ! prompt_yes_no "Are you ABSOLUTELY sure? This deletes everything"; then
    log_warn "Aborted. Nothing was deleted."
    exit 0
fi

echo ""

# ─── 1. Disable CloudFront Distribution ──────────────────────────────────────

log_step "Disabling CloudFront distribution: $DIST_ID"

DIST_CONFIG_FULL=$(aws cloudfront get-distribution-config --id "$DIST_ID" 2>/dev/null) || {
    log_warn "Distribution not found, skipping."
    DIST_CONFIG_FULL=""
}

if [[ -n "$DIST_CONFIG_FULL" ]]; then
    DIST_ETAG=$(echo "$DIST_CONFIG_FULL" | jq -r '.ETag')
    DIST_CONFIG_ONLY=$(echo "$DIST_CONFIG_FULL" | jq '.DistributionConfig')
    IS_ENABLED=$(echo "$DIST_CONFIG_ONLY" | jq -r '.Enabled')

    # Remove function associations before disabling
    UPDATED_CONFIG=$(echo "$DIST_CONFIG_ONLY" | jq '.DefaultCacheBehavior.FunctionAssociations = {"Quantity": 0, "Items": []}')

    if [[ "$IS_ENABLED" == "true" ]]; then
        # Disable the distribution (required before deletion)
        DISABLED_CONFIG=$(echo "$UPDATED_CONFIG" | jq '.Enabled = false')

        aws cloudfront update-distribution \
            --id "$DIST_ID" \
            --distribution-config "$DISABLED_CONFIG" \
            --if-match "$DIST_ETAG" > /dev/null

        log_success "Distribution disabled."
        log_warn "CloudFront takes 5-15 minutes to finish disabling."
        log_info "Waiting for distribution to be fully disabled..."

        # Wait for the distribution to be deployed (disabled state)
        while true; do
            STATUS=$(aws cloudfront get-distribution --id "$DIST_ID" \
                --query 'Distribution.Status' --output text 2>/dev/null)
            if [[ "$STATUS" == "Deployed" ]]; then
                break
            fi
            echo -n "."
            sleep 10
        done
        echo ""
        log_success "Distribution fully disabled."
    else
        log_info "Distribution already disabled."
    fi

    # Delete the distribution
    log_info "Deleting distribution..."
    DIST_ETAG=$(aws cloudfront get-distribution-config --id "$DIST_ID" \
        --query 'ETag' --output text)

    aws cloudfront delete-distribution --id "$DIST_ID" --if-match "$DIST_ETAG"
    log_success "Distribution deleted: $DIST_ID"
fi

# ─── 2. Delete CloudFront Function ───────────────────────────────────────────

log_step "Deleting CloudFront Function"

CF_FUNC_NAME=$(get_config_value "cf_function_name")
CF_FUNC_NAME="${CF_FUNC_NAME:-${BUCKET_NAME}-url-rewrite}"

FUNC_ETAG=$(aws cloudfront describe-function --name "$CF_FUNC_NAME" \
    --query 'ETag' --output text 2>/dev/null || echo "")

if [[ -n "$FUNC_ETAG" ]]; then
    aws cloudfront delete-function --name "$CF_FUNC_NAME" --if-match "$FUNC_ETAG"
    log_success "Function deleted: $CF_FUNC_NAME"
else
    log_info "No function found, skipping."
fi

# ─── 3. Delete Origin Access Control ─────────────────────────────────────────

log_step "Deleting Origin Access Control: $OAC_ID"

if [[ -n "$OAC_ID" ]]; then
    OAC_ETAG=$(aws cloudfront get-origin-access-control --id "$OAC_ID" \
        --query 'ETag' --output text 2>/dev/null || echo "")

    if [[ -n "$OAC_ETAG" ]]; then
        aws cloudfront delete-origin-access-control --id "$OAC_ID" --if-match "$OAC_ETAG"
        log_success "OAC deleted: $OAC_ID"
    else
        log_info "OAC not found, skipping."
    fi
fi

# ─── 4. Empty and Delete S3 Bucket ───────────────────────────────────────────

log_step "Emptying S3 bucket: $BUCKET_NAME"

if aws s3api head-bucket --bucket "$BUCKET_NAME" 2>/dev/null; then
    # Delete all objects
    OBJECT_COUNT=$(aws s3 ls "s3://$BUCKET_NAME" --recursive --summarize \
        | grep "Total Objects" | awk '{print $3}')
    log_info "Deleting $OBJECT_COUNT files..."

    aws s3 rm "s3://$BUCKET_NAME" --recursive
    log_success "All files deleted."

    # Delete the bucket
    log_info "Deleting bucket..."
    aws s3api delete-bucket --bucket "$BUCKET_NAME" --region "$REGION"
    log_success "Bucket deleted: $BUCKET_NAME"
else
    log_info "Bucket not found, skipping."
fi

# ─── 5. Clean Up Local Config ────────────────────────────────────────────────

log_step "Cleaning up local files"

if [[ -f "$CONFIG_FILE" ]]; then
    rm "$CONFIG_FILE"
    log_success "Deleted $CONFIG_FILE"
fi

# ─── Done ─────────────────────────────────────────────────────────────────────

echo ""
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  Destruction Complete${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo ""
echo "  All AWS resources have been deleted."
echo "  Your site is no longer accessible."
echo ""
echo "  Deleted:"
echo "    - S3 bucket: $BUCKET_NAME"
echo "    - CloudFront distribution: $DIST_ID"
echo "    - CloudFront function: $CF_FUNC_NAME"
echo "    - Origin Access Control: $OAC_ID"
echo "    - Local config: $CONFIG_FILE"
echo ""
log_info "To redeploy, start from step 2."
