#!/usr/bin/env bash
# step1-crawl-site.sh — Crawl a running website into static files
#
# Usage: ./step1-crawl-site.sh
#
# Interactive prompts guide you through configuration.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  Step 1: Crawl a Website${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo ""
echo "  This tool turns a running website into a folder"
echo "  of static files that can be hosted anywhere."
echo ""
echo "  How it works:"
echo "    1. It visits your site's homepage"
echo "    2. It finds every link on the page"
echo "    3. It follows each link, downloading the HTML,"
echo "       CSS, JavaScript, images, and fonts"
echo "    4. It rewrites all URLs so the files work"
echo "       without a server (relative paths)"
echo "    5. It repeats this for each page it discovers,"
echo "       up to the depth limit you set"
echo ""
echo "  The result is a folder of files that looks like"
echo "  a snapshot of your entire site. This is perfect"
echo "  for putting a dynamic site (Next.js, Rails, etc.)"
echo "  on cheap static hosting like S3 + CloudFront."
echo ""
echo "  IMPORTANT: Your site must be running and accessible"
echo "  before you start. For a local dev server, make sure"
echo "  it's running in another terminal window."
echo ""

# ─── Prerequisites ────────────────────────────────────────────────────────────

if ! command -v wget &>/dev/null; then
    log_warn "wget is not installed (required for crawling)."
    if command -v brew &>/dev/null; then
        if prompt_yes_no "Install wget via Homebrew?"; then
            log_info "Installing wget..."
            brew install wget
            log_success "wget installed."
        else
            log_error "wget is required. Install it manually and try again."
            exit 1
        fi
    else
        log_error "wget is required. Install it with your package manager:"
        log_error "  macOS:  brew install wget"
        log_error "  Ubuntu: sudo apt install wget"
        log_error "  Fedora: sudo dnf install wget"
        exit 1
    fi
fi

# ─── Interactive Prompts ─────────────────────────────────────────────────────

log_step "Configuration"

echo ""
echo "  Enter the URL of the site you want to crawl."
echo "  If it's running on your computer, it's probably"
echo "  something like http://localhost:3000"
echo ""
CRAWL_URL=$(prompt_with_default "URL of the running site" "http://localhost:3000")

echo ""
echo "  Where should the crawled files be saved?"
echo "  This folder will contain the complete static"
echo "  copy of the site, ready to upload."
echo ""
OUTPUT_DIR=$(prompt_with_default "Output directory" "${SCRIPT_DIR}/crawl-output")

echo ""
echo "  How many levels of links deep should we go?"
echo "  Depth 1 = just the homepage."
echo "  Depth 2 = homepage + every page it links to."
echo "  Depth 10 = follows links 10 levels deep (usually"
echo "  enough to get every page on a typical site)."
echo ""
MAX_DEPTH=$(prompt_with_default "Maximum crawl depth" "10")

echo ""
log_step "Summary"
echo "  URL:        $CRAWL_URL"
echo "  Output dir: $OUTPUT_DIR"
echo "  Max depth:  $MAX_DEPTH"
echo ""

if ! prompt_yes_no "Start crawl?"; then
    log_warn "Aborted."
    exit 0
fi

# ─── Verify Site is Reachable ─────────────────────────────────────────────────

log_step "Checking site is reachable"

HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' "$CRAWL_URL" 2>/dev/null || echo "000")
if [[ "$HTTP_CODE" == "000" ]]; then
    log_error "Cannot reach $CRAWL_URL — is the server running?"
    exit 1
fi
log_success "Site responded with HTTP $HTTP_CODE"

# ─── Clean Output Directory ──────────────────────────────────────────────────

if [[ -d "$OUTPUT_DIR" ]]; then
    FILE_COUNT=$(find "$OUTPUT_DIR" -type f | wc -l | tr -d ' ')
    if [[ "$FILE_COUNT" -gt 0 ]]; then
        log_warn "Output directory already exists with $FILE_COUNT files."
        if prompt_yes_no "Delete existing output and re-crawl?"; then
            rm -rf "$OUTPUT_DIR"
            log_success "Cleaned output directory."
        else
            log_warn "Aborted."
            exit 0
        fi
    fi
fi

mkdir -p "$OUTPUT_DIR"

# ─── Crawl ────────────────────────────────────────────────────────────────────

log_step "Crawling $CRAWL_URL (depth $MAX_DEPTH)"
echo ""

# Temp files to track progress
CRAWL_LOG=$(mktemp)
trap "rm -f '$CRAWL_LOG'" EXIT

# Detect localhost — no delay needed for local sites
if echo "$CRAWL_URL" | grep -qE '^https?://(localhost|127\.0\.0\.1|0\.0\.0\.0)(:|/)'; then
    WAIT_TIME=0
    log_info "Local site detected — crawling at full speed"
else
    WAIT_TIME=1
    log_info "Remote site — crawling at 1 request/sec to avoid rate limiting"
fi

wget \
    --recursive \
    --level="$MAX_DEPTH" \
    --convert-links \
    --adjust-extension \
    --page-requisites \
    --no-parent \
    --no-host-directories \
    --directory-prefix="$OUTPUT_DIR" \
    --execute robots=off \
    --reject-regex='/api/|/_next/data/' \
    --user-agent="Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15" \
    --timeout=10 \
    --tries=2 \
    --wait="$WAIT_TIME" \
    --server-response \
    "$CRAWL_URL" \
    2>&1 | tee "$CRAWL_LOG" | while IFS= read -r line; do
        # Track which URL we're currently fetching
        if [[ "$line" == *"--"*"--  "* ]]; then
            # wget prints: --TIMESTAMP--  URL
            CURRENT_URL=$(echo "$line" | sed 's/.*--  //')
            # Strip the base URL to show just the path
            CURRENT_PATH="${CURRENT_URL#$CRAWL_URL}"
            CURRENT_PATH="${CURRENT_PATH:-/}"
        fi
        # Show HTTP status for each request
        if [[ "$line" == *"HTTP/"*" 200"* ]]; then
            echo -e "  ${GREEN}✔${NC} 200  ${CURRENT_PATH:-/}"
        elif [[ "$line" == *"HTTP/"*" 301"* || "$line" == *"HTTP/"*" 302"* ]]; then
            echo -e "  ${BLUE}→${NC} 3xx  ${CURRENT_PATH:-/} (redirect)"
        elif [[ "$line" == *"HTTP/"*" 304"* ]]; then
            echo -e "  ${GREEN}✔${NC} 304  ${CURRENT_PATH:-/} (not modified)"
        elif [[ "$line" == *"HTTP/"*" 404"* ]]; then
            echo -e "  ${RED}✖${NC} 404  ${CURRENT_PATH:-/}"
        elif echo "$line" | grep -q 'HTTP/.*[45][0-9][0-9]'; then
            HTTP_STATUS=$(echo "$line" | grep -o '[45][0-9][0-9]')
            echo -e "  ${RED}✖${NC} ${HTTP_STATUS}  ${CURRENT_PATH:-/}"
        fi
    done || true

# wget returns non-zero if any single request fails (e.g. 404), which is expected

# ─── Results ──────────────────────────────────────────────────────────────────

echo ""
log_step "Results"

# Count files by type
TOTAL_FILES=$(find "$OUTPUT_DIR" -type f | wc -l | tr -d ' ')
HTML_FILES=$(find "$OUTPUT_DIR" -name '*.html' | wc -l | tr -d ' ')
CSS_FILES=$(find "$OUTPUT_DIR" -name '*.css' | wc -l | tr -d ' ')
JS_FILES=$(find "$OUTPUT_DIR" -name '*.js' | wc -l | tr -d ' ')
IMG_FILES=$(find "$OUTPUT_DIR" \( -name '*.png' -o -name '*.jpg' -o -name '*.jpeg' -o -name '*.gif' -o -name '*.svg' -o -name '*.webp' -o -name '*.ico' \) | wc -l | tr -d ' ')
OTHER_FILES=$((TOTAL_FILES - HTML_FILES - CSS_FILES - JS_FILES - IMG_FILES))

# Count errors from log (4xx and 5xx status codes)
ERROR_COUNT=$(grep -c 'HTTP/.*[45][0-9][0-9]' "$CRAWL_LOG" 2>/dev/null || echo "0")

echo ""
echo -e "  ${BOLD}Files crawled:${NC}"
echo -e "    HTML pages:   ${GREEN}${HTML_FILES}${NC}"
echo -e "    CSS files:    ${CSS_FILES}"
echo -e "    JS files:     ${JS_FILES}"
echo -e "    Images:       ${IMG_FILES}"
if [[ "$OTHER_FILES" -gt 0 ]]; then
    echo -e "    Other:        ${OTHER_FILES}"
fi
echo -e "    ${BOLD}Total:        ${TOTAL_FILES}${NC}"

# Show crawled HTML pages
echo ""
echo -e "  ${BOLD}Pages:${NC}"
find "$OUTPUT_DIR" -name '*.html' -type f | sort | while read -r f; do
    # Show path relative to output dir
    REL_PATH="${f#$OUTPUT_DIR/}"
    echo -e "    ${GREEN}✔${NC} /${REL_PATH%.html}"
done

# Show errors with URLs
if [[ "$ERROR_COUNT" -gt 0 ]]; then
    echo ""
    echo -e "  ${BOLD}Errors (${ERROR_COUNT}):${NC}"
    # Parse the log to find failed URLs: look for URL lines followed by error status
    awk '/^--.*--  /{url=$NF} /HTTP\/.*[45][0-9][0-9]/{print url}' "$CRAWL_LOG" | while read -r url; do
        FAIL_PATH="${url#$CRAWL_URL}"
        FAIL_PATH="${FAIL_PATH:-/}"
        echo -e "    ${RED}✖${NC} ${FAIL_PATH}"
    done
fi

# Total size
TOTAL_SIZE=$(du -sh "$OUTPUT_DIR" 2>/dev/null | cut -f1)

# ─── Summary ──────────────────────────────────────────────────────────────────

echo ""
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  Crawl Complete${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo ""
echo -e "  Output:     ${BOLD}${OUTPUT_DIR}${NC}"
echo -e "  Total size: ${BOLD}${TOTAL_SIZE}${NC}"
echo -e "  Pages:      ${BOLD}${HTML_FILES}${NC}"
if [[ "$ERROR_COUNT" -gt 0 ]]; then
    echo -e "  Errors:     ${YELLOW}${ERROR_COUNT}${NC} (usually expected — missing favicons, API routes, etc.)"
else
    echo -e "  Errors:     ${GREEN}0${NC}"
fi
echo ""
log_info "Next steps:"
log_info "  1. ./step2-onetime-create-s3-bucket-and-cloudfront-once-per-site.sh        — set up S3 + CloudFront"
log_info "  2. ./step3-deploy-upload-files-to-s3-and-refresh-cloudfront-cache.sh $OUTPUT_DIR  — push to S3"
