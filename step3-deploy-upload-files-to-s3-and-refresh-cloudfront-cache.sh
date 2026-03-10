#!/usr/bin/env bash
# step3-deploy-upload-files-to-s3-and-refresh-cloudfront-cache.sh — Upload static files to S3 + invalidate CloudFront cache
#
# Usage: ./step3-deploy-upload-files-to-s3-and-refresh-cloudfront-cache.sh [source-directory]
#
# If source directory is not provided, uses source_project_dir from config.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  Step 3: Push to S3 + CloudFront${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo ""
echo "  This step uploads your static files to S3 and"
echo "  tells CloudFront to refresh its cache so visitors"
echo "  see the latest version of your site."
echo ""
echo "  What happens:"
echo "    1. Compares your local files to what's in S3"
echo "    2. Shows you what will be added, updated, or deleted"
echo "    3. Asks for confirmation before making changes"
echo "    4. Uploads the files to your S3 bucket"
echo "    5. Creates a CloudFront 'invalidation' — this"
echo "       tells all CloudFront edge servers worldwide"
echo "       to fetch the new files (takes ~1-2 minutes)"
echo ""

# ─── Prerequisites ────────────────────────────────────────────────────────────

require_commands aws jq

# ─── Load Config ──────────────────────────────────────────────────────────────

read_config

BUCKET_NAME=$(get_config_value "bucket_name")
REGION=$(get_config_value "region")
DIST_ID=$(get_config_value "distribution_id")
DIST_DOMAIN=$(get_config_value "distribution_domain")
BUILD_COMMAND=$(get_config_value "build_command")
BUILD_OUTPUT_DIR=$(get_config_value "build_output_dir")
CONFIG_SOURCE_DIR=$(get_config_value "source_project_dir")

# ─── Determine Source Directory ───────────────────────────────────────────────

SOURCE_DIR="${1:-}"

# If no argument given, try to auto-detect
if [[ -z "$SOURCE_DIR" ]]; then
    # Check for crawl-output from step1-crawl-site.sh
    if [[ -d "${SCRIPT_DIR}/crawl-output" ]]; then
        SOURCE_DIR="${SCRIPT_DIR}/crawl-output"
        log_info "Auto-detected crawl output: $SOURCE_DIR"
    elif [[ -n "$CONFIG_SOURCE_DIR" ]]; then
        SOURCE_DIR="$CONFIG_SOURCE_DIR"
    else
        log_error "No source directory specified."
        echo ""
        echo "  If you used step1-crawl-site.sh, the output should be"
        echo "  in ./crawl-output/ — but it doesn't seem to exist."
        echo ""
        echo "  Usage: ./step3-deploy-upload-files-to-s3-and-refresh-cloudfront-cache.sh [source-directory]"
        echo "  Example: ./step3-deploy-upload-files-to-s3-and-refresh-cloudfront-cache.sh ./crawl-output"
        exit 1
    fi
fi

if [[ ! -d "$SOURCE_DIR" ]]; then
    log_error "Source directory does not exist: $SOURCE_DIR"
    exit 1
fi

# Resolve to absolute path
SOURCE_DIR="$(cd "$SOURCE_DIR" && pwd)"

log_info "Source directory: $SOURCE_DIR"
log_info "Target bucket:   $BUCKET_NAME"
log_info "Distribution:    $DIST_ID"
echo ""

# ─── AWS Identity ─────────────────────────────────────────────────────────────

check_aws_identity

# ─── Build (Optional) ────────────────────────────────────────────────────────

SYNC_DIR="$SOURCE_DIR"

if [[ -n "$BUILD_COMMAND" ]]; then
    log_step "Running build command"
    log_info "Command: $BUILD_COMMAND"
    log_info "Working directory: $SOURCE_DIR"
    echo ""

    (cd "$SOURCE_DIR" && eval "$BUILD_COMMAND")

    log_success "Build complete."

    # After build, sync the output subdirectory
    if [[ -n "$BUILD_OUTPUT_DIR" ]]; then
        SYNC_DIR="$SOURCE_DIR/$BUILD_OUTPUT_DIR"
    fi
else
    log_info "No build command configured, syncing source directory directly."
fi

if [[ ! -d "$SYNC_DIR" ]]; then
    log_error "Sync directory does not exist: $SYNC_DIR"
    if [[ -n "$BUILD_COMMAND" ]]; then
        log_error "Build may have failed or output directory is incorrect."
    fi
    exit 1
fi

# ─── Preview Changes ─────────────────────────────────────────────────────────

FILE_COUNT=$(find "$SYNC_DIR" -type f | wc -l | tr -d ' ')
log_info "Files to sync: $FILE_COUNT"

# Dry-run to show what would be deleted
log_step "Previewing changes (dry run)"
DRYRUN_OUTPUT=$(aws s3 sync "$SYNC_DIR" "s3://$BUCKET_NAME" --delete --region "$REGION" --dryrun 2>&1)

DELETES=$(echo "$DRYRUN_OUTPUT" | grep "^(dryrun) delete:" || true)
UPLOADS=$(echo "$DRYRUN_OUTPUT" | grep "^(dryrun) upload:" || true)

if [[ -z "$UPLOADS" ]]; then
    UPLOAD_COUNT=0
else
    UPLOAD_COUNT=$(echo "$UPLOADS" | wc -l | tr -d ' ')
fi
if [[ -z "$DELETES" ]]; then
    DELETE_COUNT=0
else
    DELETE_COUNT=$(echo "$DELETES" | wc -l | tr -d ' ')
fi

log_info "Files to upload: $UPLOAD_COUNT"

if [[ "$DELETE_COUNT" -gt 0 ]]; then
    log_warn "Files to DELETE from S3: $DELETE_COUNT"
    echo "$DELETES" | head -20
    if [[ "$DELETE_COUNT" -gt 20 ]]; then
        log_warn "... and $((DELETE_COUNT - 20)) more deletions"
    fi
else
    log_info "No files will be deleted from S3."
fi

echo ""
if ! prompt_yes_no "Push to S3 and invalidate CloudFront?"; then
    log_warn "Aborted."
    exit 0
fi

# ─── Sync to S3 ──────────────────────────────────────────────────────────────

log_step "Syncing to S3"

aws s3 sync "$SYNC_DIR" "s3://$BUCKET_NAME" --delete --region "$REGION"

log_success "S3 sync complete."

# ─── Invalidate CloudFront ───────────────────────────────────────────────────

log_step "Creating CloudFront invalidation"

INVALIDATION_RESULT=$(aws cloudfront create-invalidation \
    --distribution-id "$DIST_ID" \
    --paths "/*")

INVALIDATION_ID=$(echo "$INVALIDATION_RESULT" | jq -r '.Invalidation.Id')

log_success "Invalidation created: $INVALIDATION_ID"

# ─── Summary ─────────────────────────────────────────────────────────────────

echo ""
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  Push Complete${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo ""
echo -e "  Site URL:       ${BOLD}https://${DIST_DOMAIN}${NC}"
echo -e "  Files synced:   ${FILE_COUNT}"
echo -e "  Invalidation:   ${INVALIDATION_ID}"
echo ""
log_info "CloudFront invalidation typically completes in 1-2 minutes."
