#!/usr/bin/env bash
# step0-setup-aws-account.sh — Set up AWS account, IAM user, and CLI credentials
#
# Usage: ./setup-aws.sh
#
# Run this before step1 if you haven't configured AWS credentials yet.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  AWS Setup Guide (One-Time)${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo ""
echo "  This guide walks you through setting up an AWS"
echo "  account so you can host websites on the internet."
echo ""
echo "  Here's what's happening behind the scenes:"
echo ""
echo "  AWS (Amazon Web Services) is a cloud platform."
echo "  We'll use two of its services:"
echo ""
echo "    S3 (Simple Storage Service)"
echo "      Think of it as a hard drive in the cloud."
echo "      Your HTML, CSS, JS, and image files get"
echo "      uploaded here."
echo ""
echo "    CloudFront (Content Delivery Network / CDN)"
echo "      A network of servers around the world that"
echo "      serves your site to visitors from the nearest"
echo "      location. It also gives you free HTTPS."
echo ""
echo "  To use AWS from the command line, you need:"
echo "    1. An AWS account (free to create)"
echo "    2. An IAM user (like a sub-account with limited"
echo "       permissions — more secure than using your"
echo "       root account)"
echo "    3. Access keys (like a username + password for"
echo "       the command line)"
echo ""
echo "  Estimated time: 5-10 minutes"
echo "  Cost: \$0-0.50/month (most static sites are free-tier)"
echo ""

# ─── Check Prerequisites ─────────────────────────────────────────────────────

log_step "Step 0: Prerequisites"
echo ""
echo "  Before we start, we need two command-line tools:"
echo "    - aws CLI: lets you talk to AWS from your terminal"
echo "    - jq: a tool for reading JSON data (used by our scripts)"
echo ""

if ! command -v aws &>/dev/null; then
    echo -e "  ${RED}AWS CLI is not installed.${NC}"
    echo ""
    echo "  Install it:"
    echo "    macOS:  brew install awscli"
    echo "    Linux:  https://aws.amazon.com/cli/"
    echo ""
    if command -v brew &>/dev/null; then
        if prompt_yes_no "Install AWS CLI via Homebrew now?"; then
            brew install awscli
            log_success "AWS CLI installed."
        else
            log_error "Install AWS CLI and re-run this script."
            exit 1
        fi
    else
        exit 1
    fi
else
    log_success "AWS CLI found"
fi

if ! command -v jq &>/dev/null; then
    echo -e "  ${YELLOW}jq is not installed (needed for step1/step2).${NC}"
    if command -v brew &>/dev/null; then
        if prompt_yes_no "Install jq via Homebrew now?"; then
            brew install jq
            log_success "jq installed."
        else
            log_warn "You'll need jq before running step1."
        fi
    fi
else
    log_success "jq found"
fi

# ─── Check Existing Credentials ──────────────────────────────────────────────

echo ""
if aws sts get-caller-identity &>/dev/null; then
    IDENTITY=$(aws sts get-caller-identity)
    ACCOUNT=$(echo "$IDENTITY" | jq -r '.Account')
    ARN=$(echo "$IDENTITY" | jq -r '.Arn')

    log_success "You already have AWS credentials configured:"
    echo ""
    echo -e "  Account: ${BOLD}${ACCOUNT}${NC}"
    echo -e "  ARN:     ${BOLD}${ARN}${NC}"
    echo ""
    echo "  If this is the right account, you can skip to step1:"
    echo "    ./step2-onetime-create-s3-bucket-and-cloudfront-once-per-site.sh"
    echo ""

    if prompt_yes_no "Continue with this guide anyway?"; then
        echo ""
    else
        exit 0
    fi
fi

# ─── Step 1: AWS Account ─────────────────────────────────────────────────────

log_step "Step 1: AWS Account"
echo ""
echo "  You need an AWS account. It's free to create, and"
echo "  you won't be charged unless you exceed the free tier"
echo "  (which is very generous for static sites)."
echo ""
echo "  If you don't have one yet:"
echo ""
echo "    1. Go to https://aws.amazon.com/free/"
echo "    2. Click 'Create a Free Account'"
echo "    3. You'll need: email, phone number, credit card"
echo "       (the card is for identity verification — you"
echo "       won't be charged for normal static site usage)"
echo ""
echo "  Free tier includes (way more than you'll need):"
echo "    - S3: 5 GB storage, 20,000 GET requests/month"
echo "    - CloudFront: 1 TB data transfer, 10M requests/month"
echo "    - For reference, a typical static site uses < 1% of this"
echo ""
read -rp "Press Enter when you have an AWS account ready..."

# ─── Step 2: Create IAM Policy ───────────────────────────────────────────────

echo ""
log_step "Step 2: Create an IAM Policy"
echo ""
echo "  A 'policy' is a set of rules that says what an IAM"
echo "  user is allowed to do. Think of it like permissions"
echo "  on a shared Google Drive — you can give someone view"
echo "  access, edit access, etc."
echo ""
echo "  We're creating a policy that allows ONLY what's"
echo "  needed to deploy a static site — nothing more."
echo "  This is a security best practice called 'least"
echo "  privilege'."
echo ""
echo "  1. Log into the AWS Console (https://console.aws.amazon.com)"
echo "  2. Search for 'IAM' in the top search bar and click it"
echo "  3. Click 'Policies' in the left sidebar"
echo "  4. Click the orange 'Create policy' button"
echo "  5. Click the 'JSON' tab (instead of the visual editor)"
echo "  6. Select all the default text and delete it"
echo "  7. Paste the JSON below:"
echo ""
echo -e "${BOLD}────────────────── copy below ──────────────────${NC}"
cat <<'POLICY'
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Sid": "S3StaticSiteSetup",
            "Effect": "Allow",
            "Action": [
                "s3:CreateBucket",
                "s3:HeadBucket",
                "s3:PutBucketPolicy",
                "s3:GetBucketPolicy",
                "s3:PutBucketPublicAccessBlock",
                "s3:GetBucketPublicAccessBlock",
                "s3:ListBucket",
                "s3:PutObject",
                "s3:GetObject",
                "s3:DeleteObject"
            ],
            "Resource": [
                "arn:aws:s3:::*",
                "arn:aws:s3:::*/*"
            ]
        },
        {
            "Sid": "CloudFrontStaticSiteSetup",
            "Effect": "Allow",
            "Action": [
                "cloudfront:CreateDistribution",
                "cloudfront:GetDistribution",
                "cloudfront:GetDistributionConfig",
                "cloudfront:UpdateDistribution",
                "cloudfront:ListDistributions",
                "cloudfront:CreateOriginAccessControl",
                "cloudfront:ListOriginAccessControls",
                "cloudfront:CreateInvalidation",
                "cloudfront:CreateFunction",
                "cloudfront:DescribeFunction",
                "cloudfront:PublishFunction",
                "cloudfront:ListFunctions",
                "cloudfront:DeleteDistribution",
                "cloudfront:DeleteFunction",
                "cloudfront:DeleteOriginAccessControl",
                "s3:DeleteBucket"
            ],
            "Resource": "*"
        },
        {
            "Sid": "Identity",
            "Effect": "Allow",
            "Action": "sts:GetCallerIdentity",
            "Resource": "*"
        }
    ]
}
POLICY
echo -e "${BOLD}────────────────── copy above ──────────────────${NC}"
echo ""
echo "  8. Click 'Next'"
echo "  9. For the policy name, type: StaticSiteDeployPolicy"
echo "  10. Click 'Create policy'"
echo ""
echo "  You should see a green success banner at the top."
echo ""
read -rp "Press Enter when the policy is created..."

# ─── Step 3: Create IAM User ─────────────────────────────────────────────────

echo ""
log_step "Step 3: Create an IAM User"
echo ""
echo "  An IAM user is like a sub-account within your AWS"
echo "  account. Instead of using your root login (which has"
echo "  god-mode access to everything), you create a limited"
echo "  user that can only do what the policy allows."
echo ""
echo "  This way, even if the access keys leak, the damage"
echo "  is limited to S3 and CloudFront — not your entire"
echo "  AWS account."
echo ""
echo "  1. In IAM (you should still be there), click 'Users'"
echo "     in the left sidebar"
echo "  2. Click the orange 'Create user' button"
echo "  3. For user name, type: static-site-deployer"
echo "  4. Click 'Next'"
echo "  5. Select 'Attach policies directly'"
echo "  6. In the search box, type 'StaticSiteDeployPolicy'"
echo "  7. Check the checkbox next to it"
echo "  8. Click 'Next', then 'Create user'"
echo ""
read -rp "Press Enter when the user is created..."

# ─── Step 4: Create Access Keys ──────────────────────────────────────────────

echo ""
log_step "Step 4: Create Access Keys"
echo ""
echo "  Access keys are how the AWS CLI authenticates you"
echo "  from the command line. They work like a username"
echo "  and password pair:"
echo ""
echo "    Access Key ID     = your username (starts with AKIA...)"
echo "    Secret Access Key = your password (a long random string)"
echo ""
echo "  1. Click on the user name 'static-site-deployer'"
echo "     (it's a clickable link in the users list)"
echo "  2. Click the 'Security credentials' tab"
echo "  3. Scroll down to the 'Access keys' section"
echo "  4. Click 'Create access key'"
echo "  5. Select 'Command Line Interface (CLI)'"
echo "  6. Check the confirmation checkbox at the bottom"
echo "  7. Click 'Next', then 'Create access key'"
echo ""
echo "  You'll see both keys on the next screen."
echo ""
echo "  IMPORTANT: The Secret Access Key is only shown"
echo "  ONCE. Copy both values now — you can paste them"
echo "  into the next step. If you lose the secret key,"
echo "  you'll have to delete this access key and create"
echo "  a new one."
echo ""
read -rp "Press Enter when you have your access keys..."

# ─── Step 5: Configure AWS CLI ───────────────────────────────────────────────

echo ""
log_step "Step 5: Configure AWS CLI"
echo ""
echo "  Now we'll save your access keys on this computer"
echo "  so the AWS CLI can use them automatically."
echo ""
echo "  You'll be asked for 4 things:"
echo "    - AWS Access Key ID:     paste the key from step 4"
echo "    - AWS Secret Access Key: paste the secret from step 4"
echo "    - Default region:        type 'us-east-1' (cheapest)"
echo "    - Default output format: just press Enter (default is fine)"
echo ""

aws configure

echo ""

# ─── Verify ──────────────────────────────────────────────────────────────────

log_step "Verifying credentials"

if aws sts get-caller-identity &>/dev/null; then
    IDENTITY=$(aws sts get-caller-identity)
    ACCOUNT=$(echo "$IDENTITY" | jq -r '.Account')
    ARN=$(echo "$IDENTITY" | jq -r '.Arn')

    echo ""
    echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  AWS Setup Complete${NC}"
    echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "  Account: ${BOLD}${ACCOUNT}${NC}"
    echo -e "  User:    ${BOLD}${ARN}${NC}"
    echo ""
    log_success "Credentials working!"
    echo ""
    log_info "Next: run ./step2-onetime-create-s3-bucket-and-cloudfront-once-per-site.sh to create S3 + CloudFront"
else
    echo ""
    log_error "Credentials don't seem to work."
    log_error "Double-check your Access Key ID and Secret Access Key."
    log_info "You can re-run: aws configure"
fi
