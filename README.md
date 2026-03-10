# Static Site Deployer

**Put any website on the internet for basically free.**

This tool takes a running website (on your computer or anywhere), makes a
static copy of it, and deploys it to Amazon's cloud infrastructure. Your site
gets served over HTTPS from servers all around the world.

**Cost**: $0-0.50/month. Seriously. AWS free tier covers most static sites.

---

## What Does This Tool Actually Do?

Imagine you built a website — maybe a portfolio, a blog, a class project.
It runs on your laptop at `http://localhost:3000`. But only YOU can see it.
How do you put it on the real internet?

This tool solves that in 4 steps:

```
┌─────────────────────────────────────────────────────────────────────┐
│                                                                     │
│   YOUR LAPTOP                          AMAZON'S CLOUD (AWS)         │
│                                                                     │
│   ┌──────────────┐    step 1:crawl    ┌──────────────┐              │
│   │  Your site   │ ─────────────────► │ crawl-output/│              │
│   │  running at  │  saves a copy of   │  index.html  │              │
│   │  localhost   │  every page as     │  about.html  │              │
│   └──────────────┘  static files      │  styles.css  │              │
│                                       │  app.js      │              │
│                                       │  logo.png    │              │
│                                       └──────┬───────┘              │
│                                              │                      │
│                                              │ step 3: deploy       │
│                                              │ (upload)             │
│                                              ▼                      │
│                                       ┌──────────────┐              │
│                                       │  S3 Bucket   │              │
│                                       │  (private    │              │
│                                       │   storage)   │              │
│                                       └──────┬───────┘              │
│                                              │                      │
│                                              │ only CloudFront      │
│                                              │ can read these       │
│                                              ▼                      │
│                                       ┌──────────────┐              │
│                 https://d1234.         │  CloudFront  │              │
│    VISITORS ◄──── cloudfront.net ◄─── │    (CDN)     │              │
│                                       │  worldwide   │              │
│                                       │  servers     │              │
│                                       └──────────────┘              │
│                                                                     │
└─────────────────────────────────────────────────────────────────────┘
```

---

## Key Concepts (What Are These Things?)

### S3 (Simple Storage Service)
Think of S3 as **a hard drive in the cloud**. You upload files to a "bucket"
(like a folder), and they sit there. In our case, we upload HTML, CSS, JS,
and image files. S3 is incredibly cheap — pennies per GB per month.

### CloudFront (Content Delivery Network / CDN)
CloudFront is a **network of servers spread across the world** (called "edge
locations"). When someone visits your site, they connect to the nearest
server instead of going all the way to the S3 bucket. This makes your site
fast everywhere AND gives you **free HTTPS** (the lock icon in the browser).

### Why Not Just Make S3 Public?
You could, but it's less secure and doesn't give you HTTPS. Our setup keeps
S3 **completely private** — only CloudFront is allowed to read from it.
This is done using something called an **Origin Access Control (OAC)**.

### IAM (Identity and Access Management)
IAM is AWS's permission system. Instead of using your main AWS login for
everything (dangerous!), you create a **limited sub-account** that can only
do specific things. If those credentials ever leak, the damage is contained.

---

## The 4 Steps

```
 FIRST TIME ONLY                        EVERY TIME YOU UPDATE YOUR SITE
 ──────────────                         ──────────────────────────────────

 ┌──────────────────────┐               ┌────────────────────────┐
 │ Step 0                │               │ Step 1                 │
 │ Set up AWS account    │               │ Crawl your site        │
 │ (once per computer)   │               │ (makes a static copy)  │
 └──────────┬───────────┘               └───────────┬────────────┘
            │                                       │
            ▼                                       ▼
 ┌──────────────────────┐               ┌────────────────────────┐
 │ Step 2                │               │ Step 3                 │
 │ Create S3 bucket +    │               │ Upload to S3 +         │
 │ CloudFront            │               │ refresh CloudFront     │
 │ (once per site)       │               └────────────────────────┘
 └──────────────────────┘

```

### Step 0: Set Up Your AWS Account (one time ever)

```bash
./step0-setup-aws-account.sh
```

**What it does**: Walks you through creating an AWS account, setting up a
limited IAM user, and configuring your computer to talk to AWS.

**You only do this once.** After this, your computer remembers your AWS
credentials.

**What you'll need**: An email address, phone number, and credit card
(for verification — you won't be charged for normal static site usage).

---

### Step 1: Crawl Your Website

```bash
./step1-crawl-site.sh
```

**What it does**: Visits every page on your running website, downloads all
the HTML, CSS, JavaScript, images, and fonts, and saves them as regular
files in a folder called `crawl-output/`.

**You run this every time** you make changes to your site and want to
deploy them.

**Before running**: Make sure your site is running! If it's a local dev
server, it should be running in another terminal window (e.g.
`npm run dev`).

**How it works under the hood**:
```
Your running site                     crawl-output/ folder
──────────────────                    ──────────────────────

localhost:3000/           ──►         index.html
localhost:3000/about      ──►         about.html
localhost:3000/blog       ──►         blog.html
localhost:3000/style.css  ──►         style.css
localhost:3000/app.js     ──►         app.js
localhost:3000/logo.png   ──►         logo.png

All links get rewritten so they work without a server:
  href="http://localhost:3000/about"  becomes  href="about.html"
```

The script asks you 3 things:
- **URL**: Where is your site running? (default: `http://localhost:3000`)
- **Output directory**: Where to save the files? (default: `./crawl-output`)
- **Depth**: How many levels of links to follow? (default: 10, which gets
  everything on most sites)

---

### Step 2: Create S3 Bucket + CloudFront (one time per site)

```bash
./step2-onetime-create-s3-bucket-and-cloudfront-once-per-site.sh
```

**What it does**: Creates the AWS infrastructure to host your site:
1. An S3 bucket (where your files will live)
2. A CloudFront distribution (the CDN that serves your site)
3. Security rules so only CloudFront can access S3

**You only do this once per site.** If you want to deploy a second,
different site, you'd run this again with a different bucket name.

**What gets created**:
```
┌─────────────────────────────────────────────────────┐
│ AWS Account                                         │
│                                                     │
│  ┌─────────────────────┐                            │
│  │ S3 Bucket            │  "grassy-knoll-site"      │
│  │                      │  All public access BLOCKED │
│  │  Your files go here  │  Only CloudFront can read  │
│  └──────────┬───────────┘                            │
│             │                                        │
│             │  connected via OAC                     │
│             │  (Origin Access Control)               │
│             ▼                                        │
│  ┌──────────────────────┐                            │
│  │ CloudFront (CDN)      │  d1234.cloudfront.net     │
│  │                       │  HTTPS enabled             │
│  │  Edge servers in:     │  Compression enabled       │
│  │  - US                 │  Caching enabled            │
│  │  - Canada             │                            │
│  │  - Europe             │                            │
│  └───────────────────────┘                            │
│                                                      │
└──────────────────────────────────────────────────────┘
```

After this step, you'll get a URL like:
`https://d1234abcde.cloudfront.net`

That's your site's public URL! (You can later add a custom domain.)

---

### Step 3: Deploy (Upload Files + Refresh Cache)

```bash
./step3-deploy-upload-files-to-s3-and-refresh-cloudfront-cache.sh
```

**What it does**:
1. Compares your local files to what's already in S3
2. Shows you exactly what will change (added, updated, deleted)
3. Uploads the files to S3
4. Tells CloudFront to refresh its cache worldwide (~1-2 minutes)

**You run this every time** you want to push changes live, after step 1.

**What "invalidation" means**: CloudFront caches your files on servers
around the world so visitors get fast load times. When you update your
site, those cached copies are stale. An "invalidation" tells every
CloudFront server to throw away its cached copy and fetch the new version
from S3 next time someone asks for it.

```
  Before invalidation:                After invalidation:

  Visitor in NYC ──► NYC server       Visitor in NYC ──► NYC server
                     (old cached           asks S3 for ──► gets new
                      version)              latest file     version

  Visitor in London ──► London        Visitor in London ──► London
                        server             asks S3 for ──► gets new
                        (old cached         latest file     version
                         version)
```

---

## Day-to-Day Workflow

After the one-time setup (steps 0 and 2), updating your site is just:

```bash
# 1. Make changes to your site code
# 2. Make sure your dev server is running (npm run dev, etc.)

# 3. Crawl the updated site
./step1-crawl-site.sh

# 4. Deploy to the internet
./step3-deploy-upload-files-to-s3-and-refresh-cloudfront-cache.sh

# Done! Your changes are live in ~1-2 minutes.
```

Or as a one-liner:
```bash
./step1-crawl-site.sh && ./step3-deploy-upload-files-to-s3-and-refresh-cloudfront-cache.sh
```

---

## File Structure

```
tool-s3-cloudfront-push/
├── step0-setup-aws-account.sh          # One-time: AWS credentials
├── step1-crawl-site.sh                 # Crawl a running site
├── step2-onetime-create-s3-bucket-     # One-time: Create AWS
│   and-cloudfront-once-per-site.sh     #   infrastructure
├── step3-deploy-upload-files-to-s3-    # Upload files + refresh
│   and-refresh-cloudfront-cache.sh     #   CDN cache
├── lib/
│   └── common.sh                       # Shared utilities
├── iam-policy.json                     # IAM policy to copy-paste
├── crawl-output/                       # Generated: crawled files
│   ├── index.html                      #   (gitignored)
│   ├── about.html
│   └── ...
├── .deploy-config.json                 # Generated: saved settings
│                                       #   (gitignored)
└── README.md                           # You are here
```

---

## How the Security Works

```
  The Internet                          Your AWS Account
  ─────────────                         ────────────────

  Visitor types URL
       │
       ▼
  ┌─────────────┐     "Can I get      ┌─────────────┐
  │ CloudFront   │    index.html?" ──► │  S3 Bucket   │
  │              │◄── file contents ── │              │
  │  Checks:     │                     │  Checks:     │
  │  ✔ HTTPS     │                     │  ✔ Request   │
  │  ✔ Caching   │                     │    is from   │
  │  ✔ Compress  │                     │    CloudFront│
  └──────┬───────┘                     │  ✖ Block     │
         │                             │    everyone  │
         ▼                             │    else      │
  Visitor gets                         └──────────────┘
  the page
                                       Direct S3 access?
                                       ──────────────────
                                       ✖ BLOCKED (403 Forbidden)
                                       Nobody can bypass CloudFront
```

- **S3 is completely private** — no public access at all
- **Only CloudFront can read from S3** — enforced by a bucket policy
  that checks `AWS:SourceArn` (a unique ID for your CloudFront distribution)
- **Visitors always go through CloudFront** — which provides HTTPS,
  caching, and compression automatically

---

## What Does It Cost?

| Resource | Free Tier | After Free Tier |
|----------|-----------|-----------------|
| S3 Storage | 5 GB/month | $0.023/GB/month |
| S3 Requests | 20,000 GET/month | $0.0004 per 1,000 |
| CloudFront Transfer | 1 TB/month | $0.085/GB |
| CloudFront Requests | 10,000,000/month | $0.0075 per 10,000 |

**For a typical static site** (a few MB, a few hundred visitors/month):
**$0.00/month** — entirely within free tier.

---

## Prerequisites

| Tool | What It Is | Install |
|------|------------|---------|
| `aws` | AWS command-line tool | `brew install awscli` |
| `jq` | JSON parser for scripts | `brew install jq` |
| `wget` | Web page downloader | `brew install wget` |

Don't worry about installing these manually — the scripts will detect
if anything is missing and offer to install it for you.

---

## Troubleshooting

### "Cannot reach http://localhost:3000"
Your site isn't running. Start your dev server in another terminal window
first (e.g. `npm run dev`, `python -m http.server`, etc.).

### "Access Denied" errors during step 2
Your IAM user is missing permissions. Go to AWS Console → IAM → your user
→ check that the `StaticSiteDeployPolicy` is attached. Compare it with
the `iam-policy.json` file in this repo.

### "Distribution already exists"
That's fine! Step 2 is idempotent — it skips resources that already exist.
Just let it continue.

### Site shows old content after deploying
CloudFront cache invalidation takes 1-2 minutes. Wait a bit and hard
refresh your browser (Cmd+Shift+R on Mac, Ctrl+Shift+R on Windows).

### 404 errors during crawl
Usually expected. These are often links to pages that don't exist yet
(like /about, /privacy, /terms in the site footer). The crawler reports
them but keeps going.

---

## Glossary

| Term | Plain English |
|------|---------------|
| **S3** | Cloud storage — like Google Drive but for servers |
| **Bucket** | A container in S3 — like a folder for your files |
| **CloudFront** | A CDN — copies of your site on servers worldwide |
| **CDN** | Content Delivery Network — makes sites fast globally |
| **Edge Location** | One of CloudFront's servers around the world |
| **Distribution** | Your CloudFront setup — the thing that serves your site |
| **OAC** | Origin Access Control — the security link between CloudFront and S3 |
| **IAM** | AWS's permission system — controls who can do what |
| **Policy** | A set of permissions — like "can upload files to S3" |
| **Invalidation** | Telling CloudFront to refresh its cached copies |
| **Static Site** | A site made of plain files (HTML/CSS/JS) — no server needed |
| **HTTPS** | Encrypted connection — the lock icon in your browser |
| **Free Tier** | AWS gives you a bunch of stuff free for the first year |
