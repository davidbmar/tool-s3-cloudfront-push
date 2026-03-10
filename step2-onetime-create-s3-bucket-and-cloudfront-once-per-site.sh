#!/usr/bin/env bash
# step2-onetime-create-s3-bucket-and-cloudfront-once-per-site.sh — Create S3 bucket + CloudFront distribution
#
# Usage: ./step2-onetime-create-s3-bucket-and-cloudfront-once-per-site.sh
#
# Interactive prompts guide you through setup. Safe to re-run (idempotent).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  S3 + CloudFront Static Site Setup${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo ""

# ─── Prerequisites ────────────────────────────────────────────────────────────

require_commands aws jq

# ─── AWS Identity ─────────────────────────────────────────────────────────────

check_aws_identity

# ─── Load Previous Config (if exists) ─────────────────────────────────────────

PREV_BUCKET="" PREV_REGION="us-east-1" PREV_SPA="false"
PREV_BUILD_CMD="" PREV_BUILD_DIR="crawl-output" PREV_SOURCE_DIR=""

if [[ -f "$CONFIG_FILE" ]]; then
    log_info "Found existing config — using previous values as defaults."
    PREV_BUCKET=$(get_config_value "bucket_name")
    PREV_REGION=$(get_config_value "region")
    PREV_SPA=$(get_config_value "spa_mode")
    PREV_BUILD_CMD=$(get_config_value "build_command")
    PREV_BUILD_DIR=$(get_config_value "build_output_dir")
    PREV_SOURCE_DIR=$(get_config_value "source_project_dir")
    # Ensure defaults if empty
    PREV_REGION="${PREV_REGION:-us-east-1}"
    PREV_BUILD_DIR="${PREV_BUILD_DIR:-crawl-output}"
fi

# ─── Interactive Prompts ──────────────────────────────────────────────────────

log_step "Configuration"

# Bucket name
echo ""
echo "  The S3 bucket name becomes part of your AWS storage URL."
echo "  Must be globally unique, lowercase, 3-63 characters,"
echo "  only letters, numbers, and hyphens."
echo ""
while true; do
    BUCKET_NAME=$(prompt_with_default "S3 bucket name" "$PREV_BUCKET")
    if [[ -z "$BUCKET_NAME" ]]; then
        log_error "Bucket name is required."
        continue
    fi
    if validate_bucket_name "$BUCKET_NAME"; then
        break
    fi
done

# Region
echo ""
echo "  The AWS region where your S3 bucket will be created."
echo "  us-east-1 (N. Virginia) is cheapest and works best"
echo "  with CloudFront. Only change if you have a specific reason."
echo ""
REGION=$(prompt_with_default "AWS region" "$PREV_REGION")

# SPA mode
echo ""
echo "  SPA (Single Page Application) mode makes CloudFront"
echo "  serve index.html for all 403/404 errors. This is needed"
echo "  for client-side routing (React Router, Vue Router, etc.)."
echo "  For multi-page sites or crawled sites, answer no."
echo ""
SPA_MODE=false
if [[ "$PREV_SPA" == "true" ]]; then
    if prompt_yes_no "Enable SPA mode?" "y"; then
        SPA_MODE=true
    fi
else
    if prompt_yes_no "Enable SPA mode?"; then
        SPA_MODE=true
    fi
fi

# Detect if crawl approach was used
CRAWL_DETECTED=false
if [[ -d "${SCRIPT_DIR}/crawl-output" ]]; then
    CRAWL_DETECTED=true
fi

# Build command
echo ""
echo "  Optional command to build your site before deploying."
echo "  Examples: 'npm run build', 'yarn build', 'make build'"
echo "  Leave empty if your files are already built (e.g. by"
echo "  step1-crawl-site.sh or a manual build)."
echo ""
if [[ "$CRAWL_DETECTED" == "true" ]]; then
    log_info "Crawl output detected — step1-crawl-site.sh already produced the static files."
    BUILD_COMMAND=$(prompt_with_default "Build command (empty = use crawled files)" "$PREV_BUILD_CMD")
else
    BUILD_COMMAND=$(prompt_with_default "Build command (empty = files already built)" "$PREV_BUILD_CMD")
fi

# Build output directory
echo ""
echo "  The folder containing the static files to upload to S3."
echo "  If you used step1-crawl-site.sh, this is 'crawl-output'."
echo "  If you used a build tool, this is its output folder"
echo "  (e.g. 'out' for Next.js, 'dist' for Vite, 'build' for CRA)."
echo ""
BUILD_OUTPUT_DIR=$(prompt_with_default "Static files directory" "$PREV_BUILD_DIR")

# Source project directory
echo ""
echo "  The root of your project, used as the default directory"
echo "  for step3-deploy-upload-files-to-s3-and-refresh-cloudfront-cache.sh when you don't pass one on the command"
echo "  line. If you used the crawl approach, leave this empty —"
echo "  you'll just run: ./step3-deploy-upload-files-to-s3-and-refresh-cloudfront-cache.sh ./crawl-output"
echo ""
if [[ "$CRAWL_DETECTED" == "true" ]]; then
    log_info "Using crawl approach — typically left empty."
fi
SOURCE_PROJECT_DIR=$(prompt_with_default "Source project directory (or empty)" "$PREV_SOURCE_DIR")

echo ""
log_step "Summary"
echo "  Bucket:     $BUCKET_NAME"
echo "  Region:     $REGION"
echo "  SPA mode:   $SPA_MODE"
echo "  Build cmd:  ${BUILD_COMMAND:-<none>}"
echo "  Output dir: $BUILD_OUTPUT_DIR"
echo "  Source dir: ${SOURCE_PROJECT_DIR:-<none>}"
echo ""

if ! prompt_yes_no "Proceed with setup?"; then
    log_warn "Aborted."
    exit 0
fi

# ─── A. Create S3 Bucket ─────────────────────────────────────────────────────

log_step "Creating S3 bucket: $BUCKET_NAME"

if aws s3api head-bucket --bucket "$BUCKET_NAME" 2>/dev/null; then
    log_warn "Bucket already exists, skipping creation."
else
    if [[ "$REGION" == "us-east-1" ]]; then
        aws s3api create-bucket --bucket "$BUCKET_NAME" --region "$REGION"
    else
        aws s3api create-bucket --bucket "$BUCKET_NAME" --region "$REGION" \
            --create-bucket-configuration LocationConstraint="$REGION"
    fi
    log_success "Bucket created."
fi

# Block all public access
aws s3api put-public-access-block --bucket "$BUCKET_NAME" \
    --public-access-block-configuration \
    "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
log_success "Public access blocked."

# ─── B. Create CloudFront Origin Access Control ──────────────────────────────

log_step "Creating Origin Access Control"

OAC_NAME="${BUCKET_NAME}-oac"

# Check if OAC already exists
EXISTING_OAC_ID=$(aws cloudfront list-origin-access-controls --query \
    "OriginAccessControlList.Items[?Name=='${OAC_NAME}'].Id | [0]" --output text 2>/dev/null || echo "None")

if [[ "$EXISTING_OAC_ID" != "None" && -n "$EXISTING_OAC_ID" ]]; then
    OAC_ID="$EXISTING_OAC_ID"
    log_warn "OAC already exists: $OAC_ID"
else
    OAC_RESULT=$(aws cloudfront create-origin-access-control --origin-access-control-config \
        "{
            \"Name\": \"${OAC_NAME}\",
            \"Description\": \"OAC for ${BUCKET_NAME}\",
            \"SigningProtocol\": \"sigv4\",
            \"SigningBehavior\": \"always\",
            \"OriginAccessControlOriginType\": \"s3\"
        }")
    OAC_ID=$(echo "$OAC_RESULT" | jq -r '.OriginAccessControl.Id')
    log_success "OAC created: $OAC_ID"
fi

# ─── C. Create CloudFront Distribution ───────────────────────────────────────

log_step "Creating CloudFront distribution"

S3_ORIGIN="${BUCKET_NAME}.s3.${REGION}.amazonaws.com"
CALLER_REF="setup-$(date +%s)"

# Build custom error responses for SPA mode
ERROR_RESPONSES='{"Quantity": 0}'
if [[ "$SPA_MODE" == "true" ]]; then
    ERROR_RESPONSES='{
        "Quantity": 2,
        "Items": [
            {
                "ErrorCode": 403,
                "ResponsePagePath": "/index.html",
                "ResponseCode": "200",
                "ErrorCachingMinTTL": 10
            },
            {
                "ErrorCode": 404,
                "ResponsePagePath": "/index.html",
                "ResponseCode": "200",
                "ErrorCachingMinTTL": 10
            }
        ]
    }'
fi

# Check if distribution already exists for this origin
EXISTING_DIST_ID=$(aws cloudfront list-distributions --query \
    "DistributionList.Items[?Origins.Items[0].DomainName=='${S3_ORIGIN}'].Id | [0]" \
    --output text 2>/dev/null || echo "None")

if [[ "$EXISTING_DIST_ID" != "None" && -n "$EXISTING_DIST_ID" ]]; then
    DIST_ID="$EXISTING_DIST_ID"
    DIST_DOMAIN=$(aws cloudfront get-distribution --id "$DIST_ID" \
        --query 'Distribution.DomainName' --output text)
    log_warn "Distribution already exists: $DIST_ID ($DIST_DOMAIN)"
else
    DIST_CONFIG=$(cat <<DISTEOF
{
    "CallerReference": "${CALLER_REF}",
    "Comment": "Static site: ${BUCKET_NAME}",
    "DefaultRootObject": "index.html",
    "Origins": {
        "Quantity": 1,
        "Items": [
            {
                "Id": "S3-${BUCKET_NAME}",
                "DomainName": "${S3_ORIGIN}",
                "OriginAccessControlId": "${OAC_ID}",
                "S3OriginConfig": {
                    "OriginAccessIdentity": ""
                }
            }
        ]
    },
    "DefaultCacheBehavior": {
        "TargetOriginId": "S3-${BUCKET_NAME}",
        "ViewerProtocolPolicy": "redirect-to-https",
        "AllowedMethods": {
            "Quantity": 2,
            "Items": ["GET", "HEAD"],
            "CachedMethods": {
                "Quantity": 2,
                "Items": ["GET", "HEAD"]
            }
        },
        "CachePolicyId": "658327ea-f89d-4fab-a63d-7e88639e58f6",
        "Compress": true
    },
    "Enabled": true,
    "PriceClass": "PriceClass_100",
    "CustomErrorResponses": ${ERROR_RESPONSES}
}
DISTEOF
)

    DIST_RESULT=$(aws cloudfront create-distribution \
        --distribution-config "$DIST_CONFIG")

    DIST_ID=$(echo "$DIST_RESULT" | jq -r '.Distribution.Id')
    DIST_DOMAIN=$(echo "$DIST_RESULT" | jq -r '.Distribution.DomainName')
    log_success "Distribution created: $DIST_ID"
    log_info "Domain: https://$DIST_DOMAIN"
fi

# ─── D. Set S3 Bucket Policy ─────────────────────────────────────────────────

log_step "Setting S3 bucket policy (CloudFront-only access)"

BUCKET_POLICY=$(cat <<POLICYEOF
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Sid": "AllowCloudFrontServicePrincipalReadOnly",
            "Effect": "Allow",
            "Principal": {
                "Service": "cloudfront.amazonaws.com"
            },
            "Action": "s3:GetObject",
            "Resource": "arn:aws:s3:::${BUCKET_NAME}/*",
            "Condition": {
                "StringEquals": {
                    "AWS:SourceArn": "arn:aws:cloudfront::${AWS_ACCOUNT_ID}:distribution/${DIST_ID}"
                }
            }
        }
    ]
}
POLICYEOF
)

aws s3api put-bucket-policy --bucket "$BUCKET_NAME" --policy "$BUCKET_POLICY"
log_success "Bucket policy applied."

# ─── E. CloudFront Function (URL Rewriting) ──────────────────────────────────
# Appends .html to URLs without extensions so /topics works like /topics.html

log_step "Setting up CloudFront URL rewrite function"

CF_FUNC_NAME="${BUCKET_NAME}-url-rewrite"

EXISTING_FUNC=$(aws cloudfront list-functions --query \
    "FunctionList.Items[?Name=='${CF_FUNC_NAME}'].Name | [0]" --output text 2>/dev/null || echo "None")

if [[ "$EXISTING_FUNC" != "None" && -n "$EXISTING_FUNC" ]]; then
    log_warn "CloudFront Function already exists: $CF_FUNC_NAME"
else
    # Create the function — AWS CLI requires function code as a binary file (fileb://)
    CF_FUNC_TMPFILE=$(mktemp)
    cat > "$CF_FUNC_TMPFILE" <<'FUNCEOF'
function handler(event) {
    var request = event.request;
    var uri = request.uri;

    // If URI ends with / serve index.html
    if (uri.endsWith('/')) {
        request.uri += 'index.html';
    }
    // If URI has no file extension, append .html
    else if (!uri.includes('.')) {
        request.uri += '.html';
    }

    return request;
}
FUNCEOF

    aws cloudfront create-function \
        --name "$CF_FUNC_NAME" \
        --function-config '{"Comment":"Append .html to extensionless URLs","Runtime":"cloudfront-js-2.0"}' \
        --function-code "fileb://$CF_FUNC_TMPFILE" > /dev/null

    rm -f "$CF_FUNC_TMPFILE"

    log_success "CloudFront Function created: $CF_FUNC_NAME"

    # Publish the function
    FUNC_ETAG=$(aws cloudfront describe-function --name "$CF_FUNC_NAME" \
        --query 'ETag' --output text)

    aws cloudfront publish-function \
        --name "$CF_FUNC_NAME" \
        --if-match "$FUNC_ETAG" > /dev/null

    log_success "Function published."
fi

# Get the function ARN
CF_FUNC_ARN=$(aws cloudfront describe-function --name "$CF_FUNC_NAME" --stage LIVE \
    --query 'FunctionSummary.FunctionMetadata.FunctionARN' --output text 2>/dev/null || echo "")

# Associate function with distribution
if [[ -n "$CF_FUNC_ARN" ]]; then
    log_info "Associating URL rewrite function with distribution..."

    # Get current distribution config
    DIST_CONFIG_FULL=$(aws cloudfront get-distribution-config --id "$DIST_ID")
    DIST_ETAG=$(echo "$DIST_CONFIG_FULL" | jq -r '.ETag')
    DIST_CONFIG_ONLY=$(echo "$DIST_CONFIG_FULL" | jq '.DistributionConfig')

    # Check if function is already associated
    EXISTING_ASSOC=$(echo "$DIST_CONFIG_ONLY" | jq -r \
        '.DefaultCacheBehavior.FunctionAssociations.Items[]?.FunctionARN // empty' 2>/dev/null)

    if [[ "$EXISTING_ASSOC" == "$CF_FUNC_ARN" ]]; then
        log_warn "Function already associated with distribution."
    else
        # Add function association to default cache behavior
        UPDATED_CONFIG=$(echo "$DIST_CONFIG_ONLY" | jq \
            --arg arn "$CF_FUNC_ARN" \
            '.DefaultCacheBehavior.FunctionAssociations = {
                "Quantity": 1,
                "Items": [{
                    "FunctionARN": $arn,
                    "EventType": "viewer-request"
                }]
            }')

        aws cloudfront update-distribution \
            --id "$DIST_ID" \
            --distribution-config "$UPDATED_CONFIG" \
            --if-match "$DIST_ETAG" > /dev/null

        log_success "URL rewrite function associated with distribution."
    fi
fi

# ─── F. Save Config ──────────────────────────────────────────────────────────

log_step "Saving configuration"

CONFIG_JSON=$(cat <<CFGEOF
{
    "bucket_name": "${BUCKET_NAME}",
    "region": "${REGION}",
    "distribution_id": "${DIST_ID}",
    "distribution_domain": "${DIST_DOMAIN}",
    "oac_id": "${OAC_ID}",
    "cf_function_name": "${CF_FUNC_NAME}",
    "spa_mode": ${SPA_MODE},
    "build_command": "${BUILD_COMMAND}",
    "build_output_dir": "${BUILD_OUTPUT_DIR}",
    "source_project_dir": "${SOURCE_PROJECT_DIR}",
    "created_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
CFGEOF
)

write_config "$CONFIG_JSON"

# ─── F. Summary ──────────────────────────────────────────────────────────────

echo ""
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  Setup Complete${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo ""
echo -e "  CloudFront URL: ${BOLD}https://${DIST_DOMAIN}${NC}"
echo -e "  Distribution:   ${DIST_ID}"
echo -e "  S3 Bucket:      ${BUCKET_NAME}"
echo -e "  Config:         ${CONFIG_FILE}"
echo ""
log_warn "CloudFront may take 5-10 minutes to fully deploy."
log_info "Next: run ./step3-deploy-upload-files-to-s3-and-refresh-cloudfront-cache.sh to deploy your site content."
