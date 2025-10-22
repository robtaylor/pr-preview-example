# PR Preview Deployment Setup Guide

Complete guide for setting up automated PR preview deployments using Google Cloud Run with custom domains and SSL certificates.

## Table of Contents
- [Overview](#overview)
- [Architecture](#architecture)
- [Prerequisites](#prerequisites)
- [Setup Steps](#setup-steps)
- [DNS Configuration](#dns-configuration)
- [GitHub Actions Workflow](#github-actions-workflow)
- [OAuth Cross-Domain Considerations](#oauth-cross-domain-considerations)
- [Troubleshooting](#troubleshooting)
- [Cost Estimation](#cost-estimation)

## Overview

This setup provides:
- **Automatic PR preview deployments** on pull request open/sync
- **Custom domains** per PR (e.g., `pr-123.yourapp.example.com`)
- **Automatic SSL certificates** via Google-managed certificates
- **Automatic cleanup** when PRs are closed/merged
- **Cross-domain OAuth support** for authentication flows

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│ GitHub PR #123 opened/updated                               │
└────────────────┬────────────────────────────────────────────┘
                 │
                 ▼
┌─────────────────────────────────────────────────────────────┐
│ GitHub Actions Workflow                                     │
│  1. Build Docker image                                      │
│  2. Push to Artifact Registry                               │
│  3. Deploy to Cloud Run (service: app-pr-123)               │
│  4. Map custom domain (pr-123.yourapp.example.com)          │
│  5. Comment PR with preview URL                             │
└────────────────┬────────────────────────────────────────────┘
                 │
                 ▼
┌─────────────────────────────────────────────────────────────┐
│ Google Cloud Run                                            │
│  - Service: app-pr-123                                      │
│  - Domain: pr-123.yourapp.example.com (SSL auto-provisioned)│
│  - Environment variables (including OAUTH_REDIRECT_URI)     │
└─────────────────────────────────────────────────────────────┘
```

## Prerequisites

### 1. Google Cloud Project Setup

```bash
# Set project ID
PROJECT_ID="your-project-id"
REGION="us-central1"

# Enable required APIs
gcloud services enable run.googleapis.com
gcloud services enable artifactregistry.googleapis.com
gcloud services enable compute.googleapis.com

# Create Artifact Registry repository
gcloud artifacts repositories create your-app \
  --repository-format=docker \
  --location=$REGION \
  --description="Docker repository for your-app"
```

### 2. Workload Identity Federation

Set up Workload Identity Federation to allow GitHub Actions to authenticate with Google Cloud without service account keys:

```bash
# Create Workload Identity Pool
gcloud iam workload-identity-pools create "github-actions" \
  --location="global" \
  --description="GitHub Actions pool"

# Create Workload Identity Provider
gcloud iam workload-identity-pools providers create-oidc "github-provider" \
  --location="global" \
  --workload-identity-pool="github-actions" \
  --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="google.subject=assertion.sub,attribute.actor=assertion.actor,attribute.repository=assertion.repository" \
  --attribute-condition="assertion.repository_owner=='YOUR_GITHUB_ORG'"

# Create service account for deployments
gcloud iam service-accounts create github-actions-deploy \
  --display-name="GitHub Actions Deployment"

# Grant necessary permissions to service account
gcloud projects add-iam-policy-binding $PROJECT_ID \
  --member="serviceAccount:github-actions-deploy@${PROJECT_ID}.iam.gserviceaccount.com" \
  --role="roles/run.admin"

gcloud projects add-iam-policy-binding $PROJECT_ID \
  --member="serviceAccount:github-actions-deploy@${PROJECT_ID}.iam.gserviceaccount.com" \
  --role="roles/artifactregistry.writer"

gcloud projects add-iam-policy-binding $PROJECT_ID \
  --member="serviceAccount:github-actions-deploy@${PROJECT_ID}.iam.gserviceaccount.com" \
  --role="roles/iam.serviceAccountUser"

# Allow GitHub Actions to impersonate the service account
gcloud iam service-accounts add-iam-policy-binding \
  "github-actions-deploy@${PROJECT_ID}.iam.gserviceaccount.com" \
  --role="roles/iam.workloadIdentityUser" \
  --member="principalSet://iam.googleapis.com/projects/PROJECT_NUMBER/locations/global/workloadIdentityPools/github-actions/attribute.repository/YOUR_ORG/YOUR_REPO"
```

### 3. Domain Verification

Verify domain ownership with Google:

```bash
# Get verification token
gcloud domains verify example.com

# Add TXT record to DNS:
# Name: @
# Type: TXT
# Value: google-site-verification=...
```

### 4. GitHub Repository Secrets

Add these secrets to your GitHub repository:

```
WIF_PROVIDER: projects/PROJECT_NUMBER/locations/global/workloadIdentityPools/github-actions/providers/github-provider
WIF_SERVICE_ACCOUNT: github-actions-deploy@PROJECT_ID.iam.gserviceaccount.com
```

If using OAuth (optional):
```
APP_CLIENT_ID: your-github-app-client-id
APP_CLIENT_SECRET: your-github-app-client-secret
APP_ID: your-github-app-id
APP_INSTALLATION_ID: your-github-app-installation-id
APP_PRIVATE_KEY: your-github-app-private-key
```

## DNS Configuration

### Wildcard DNS Setup

Add a wildcard CNAME record for PR preview subdomains:

```
Type: CNAME
Name: *.pr
Value: ghs.googlehosted.com.
TTL: 300
```

This allows `pr-1.yourapp.example.com`, `pr-2.yourapp.example.com`, etc. to all resolve to Google Cloud Run.

### Alternative: Explicit DNS Records

If you prefer not to use wildcards, you'll need to add individual CNAME records for each PR:

```bash
# This would need to be done manually or via DNS API for each PR
Type: CNAME
Name: pr-123
Value: ghs.googlehosted.com.
```

### DNS Provider Examples

**Cloudflare:**
```
Type: CNAME
Name: *
Target: ghs.googlehosted.com
Proxy status: DNS only (gray cloud)
TTL: Auto
```

**Google Cloud DNS:**
```bash
gcloud dns record-sets create "*.pr.yourapp.example.com." \
  --rrdatas="ghs.googlehosted.com." \
  --ttl=300 \
  --type=CNAME \
  --zone=your-zone-name
```

**AWS Route 53:**
```json
{
  "Changes": [{
    "Action": "CREATE",
    "ResourceRecordSet": {
      "Name": "*.pr.yourapp.example.com",
      "Type": "CNAME",
      "TTL": 300,
      "ResourceRecords": [{"Value": "ghs.googlehosted.com"}]
    }
  }]
}
```

## GitHub Actions Workflow

Create `.github/workflows/pr-preview-deploy.yml`:

```yaml
name: PR Preview Deployment

on:
  pull_request:
    types: [opened, synchronize, reopened, closed]
    branches: [main]

env:
  PROJECT_ID: your-project-id
  SERVICE_BASE: your-app
  REGION: us-central1
  PREVIEW_DOMAIN_BASE: yourapp.example.com

jobs:
  deploy-preview:
    runs-on: ubuntu-latest
    if: github.event.action != 'closed'

    permissions:
      contents: read
      id-token: write
      pull-requests: write

    steps:
    - name: Checkout
      uses: actions/checkout@v4

    - name: Set PR-specific service name and domain
      id: service-name
      run: |
        SERVICE_NAME="${{ env.SERVICE_BASE }}-pr-${{ github.event.pull_request.number }}"
        CUSTOM_DOMAIN="pr-${{ github.event.pull_request.number }}.${{ env.PREVIEW_DOMAIN_BASE }}"
        echo "service_name=${SERVICE_NAME}" >> $GITHUB_OUTPUT
        echo "custom_domain=${CUSTOM_DOMAIN}" >> $GITHUB_OUTPUT

    - name: Google Auth
      id: auth
      uses: google-github-actions/auth@v2
      with:
        token_format: 'access_token'
        workload_identity_provider: '${{ secrets.WIF_PROVIDER }}'
        service_account: '${{ secrets.WIF_SERVICE_ACCOUNT }}'

    - name: Docker Auth
      uses: docker/login-action@v3
      with:
        username: 'oauth2accesstoken'
        password: '${{ steps.auth.outputs.access_token }}'
        registry: '${{ env.REGION }}-docker.pkg.dev'

    - name: Build and Push Container
      run: |-
        docker build --platform linux/amd64 \
          -t "${{ env.REGION }}-docker.pkg.dev/${{ env.PROJECT_ID }}/${{ env.SERVICE_BASE }}/${{ steps.service-name.outputs.service_name }}:${{ github.sha }}" \
          ./
        docker push "${{ env.REGION }}-docker.pkg.dev/${{ env.PROJECT_ID }}/${{ env.SERVICE_BASE }}/${{ steps.service-name.outputs.service_name }}:${{ github.sha }}"

    - name: Deploy to Cloud Run
      id: deploy
      uses: google-github-actions/deploy-cloudrun@v2
      with:
        service: ${{ steps.service-name.outputs.service_name }}
        region: ${{ env.REGION }}
        image: ${{ env.REGION }}-docker.pkg.dev/${{ env.PROJECT_ID }}/${{ env.SERVICE_BASE }}/${{ steps.service-name.outputs.service_name }}:${{ github.sha }}
        flags: '--allow-unauthenticated --port=3000 --memory=1Gi --cpu=1 --min-instances=0 --max-instances=3'
        env_vars: |
          NODE_ENV=production
          OAUTH_REDIRECT_URI=https://${{ steps.service-name.outputs.custom_domain }}/api/auth/callback
        labels: |
          pr-number=${{ github.event.pull_request.number }}
          managed-by=github-actions

    - name: Setup gcloud with beta components
      uses: google-github-actions/setup-gcloud@v2
      with:
        install_components: 'beta'

    - name: Map Custom Domain
      run: |
        # Check if domain mapping already exists
        EXISTING_MAPPING=$(gcloud beta run domain-mappings list \
          --platform=managed \
          --region=${{ env.REGION }} \
          --project=${{ env.PROJECT_ID }} \
          --filter="DOMAIN:${{ steps.service-name.outputs.custom_domain }}" \
          --format="value(DOMAIN)" || echo "")

        if [ -z "$EXISTING_MAPPING" ]; then
          # Create new domain mapping
          gcloud beta run domain-mappings create \
            --service=${{ steps.service-name.outputs.service_name }} \
            --domain=${{ steps.service-name.outputs.custom_domain }} \
            --platform=managed \
            --region=${{ env.REGION }} \
            --project=${{ env.PROJECT_ID }}
          echo "✅ Domain mapping created"
        else
          echo "✅ Domain mapping already exists (SSL certificate preserved)"
        fi

    - name: Comment on PR
      uses: actions/github-script@v7
      with:
        github-token: ${{ secrets.GITHUB_TOKEN }}
        script: |
          const customDomain = '${{ steps.service-name.outputs.custom_domain }}';
          const deployUrl = `https://${customDomain}`;
          const prNumber = context.issue.number;

          const comments = await github.rest.issues.listComments({
            owner: context.repo.owner,
            repo: context.repo.repo,
            issue_number: prNumber,
          });

          const botComment = comments.data.find(comment =>
            comment.user.type === 'Bot' &&
            comment.body.includes('Preview Deployment')
          );

          const commentBody = `## 🚀 Preview Deployment

          Your PR has been deployed!

          **Preview URL:** ${deployUrl}

          > ⚠️ This preview will be deleted when the PR is closed.`;

          if (botComment) {
            await github.rest.issues.updateComment({
              owner: context.repo.owner,
              repo: context.repo.repo,
              comment_id: botComment.id,
              body: commentBody,
            });
          } else {
            await github.rest.issues.createComment({
              owner: context.repo.owner,
              repo: context.repo.repo,
              issue_number: prNumber,
              body: commentBody,
            });
          }

  cleanup-preview:
    runs-on: ubuntu-latest
    if: github.event.action == 'closed'

    permissions:
      contents: read
      id-token: write
      pull-requests: write

    steps:
    - name: Set PR-specific service name and domain
      id: service-name
      run: |
        SERVICE_NAME="${{ env.SERVICE_BASE }}-pr-${{ github.event.pull_request.number }}"
        CUSTOM_DOMAIN="pr-${{ github.event.pull_request.number }}.${{ env.PREVIEW_DOMAIN_BASE }}"
        echo "service_name=${SERVICE_NAME}" >> $GITHUB_OUTPUT
        echo "custom_domain=${CUSTOM_DOMAIN}" >> $GITHUB_OUTPUT

    - name: Google Auth
      uses: google-github-actions/auth@v2
      with:
        token_format: 'access_token'
        workload_identity_provider: '${{ secrets.WIF_PROVIDER }}'
        service_account: '${{ secrets.WIF_SERVICE_ACCOUNT }}'

    - name: Setup gcloud with beta components
      uses: google-github-actions/setup-gcloud@v2
      with:
        install_components: 'beta'

    - name: Delete Custom Domain Mapping
      run: |
        gcloud beta run domain-mappings delete \
          --domain=${{ steps.service-name.outputs.custom_domain }} \
          --platform=managed \
          --region=${{ env.REGION }} \
          --project=${{ env.PROJECT_ID }} \
          --quiet || echo "Domain mapping may not exist"

    - name: Delete Cloud Run Service
      run: |
        gcloud run services delete ${{ steps.service-name.outputs.service_name }} \
          --region=${{ env.REGION }} \
          --project=${{ env.PROJECT_ID }} \
          --quiet || echo "Service may not exist"

    - name: Delete Container Images
      run: |
        gcloud artifacts docker images list \
          ${{ env.REGION }}-docker.pkg.dev/${{ env.PROJECT_ID }}/${{ env.SERVICE_BASE }}/${{ steps.service-name.outputs.service_name }} \
          --format="get(version)" \
          --project=${{ env.PROJECT_ID }} | while read version; do
          gcloud artifacts docker images delete \
            ${{ env.REGION }}-docker.pkg.dev/${{ env.PROJECT_ID }}/${{ env.SERVICE_BASE }}/${{ steps.service-name.outputs.service_name }}@${version} \
            --quiet || echo "Failed to delete image ${version}"
        done || echo "No images to delete"

    - name: Comment on PR
      uses: actions/github-script@v7
      with:
        github-token: ${{ secrets.GITHUB_TOKEN }}
        script: |
          await github.rest.issues.createComment({
            owner: context.repo.owner,
            repo: context.repo.repo,
            issue_number: context.issue.number,
            body: '## 🧹 Preview Deployment Cleaned Up\n\nThe preview deployment has been removed.',
          });
```

## OAuth Cross-Domain Considerations

### The Problem

When using OAuth in PR previews, you need to handle cross-domain redirect URIs. The callback must return to the same domain that initiated the auth flow.

**Without proper configuration:**
```
1. PR preview (pr-123.example.com) initiates OAuth
2. OAuth redirects to production callback (app.example.com/callback)
3. Callback tries to communicate with PR preview → FAILS (cross-domain)
```

### The Solution

Set the `OAUTH_REDIRECT_URI` environment variable to the PR preview domain:

```yaml
env_vars: |
  OAUTH_REDIRECT_URI=https://${{ steps.service-name.outputs.custom_domain }}/api/auth/callback
```

**With proper configuration:**
```
1. PR preview (pr-123.example.com) initiates OAuth
2. OAuth redirects to PR preview callback (pr-123.example.com/callback)
3. Callback communicates with same domain → SUCCESS
```

### OAuth Code Pattern

In your auth initialization endpoint:

```typescript
// app/api/auth/github/route.ts
export async function GET(request: NextRequest) {
  const clientId = process.env.APP_CLIENT_ID

  // Use OAUTH_REDIRECT_URI if set (PR preview), otherwise use default
  const redirectUri = process.env.OAUTH_REDIRECT_URI ||
    (process.env.NODE_ENV === 'development'
      ? 'http://localhost:3000/api/auth/github/callback'
      : 'https://app.example.com/api/auth/github/callback')

  const authUrl = new URL('https://github.com/login/oauth/authorize')
  authUrl.searchParams.set('client_id', clientId)
  authUrl.searchParams.set('redirect_uri', redirectUri)

  return NextResponse.redirect(authUrl.toString())
}
```

### Popup OAuth with postMessage

For better UX, use popup windows with postMessage:

```typescript
// Frontend - Open OAuth in popup
const openOAuth = () => {
  const width = 600, height = 700
  const left = window.screen.width / 2 - width / 2
  const top = window.screen.height / 2 - height / 2

  window.open(
    '/api/auth/github',
    'oauth-popup',
    `width=${width},height=${height},left=${left},top=${top},popup=yes`
  )
}

// Frontend - Listen for postMessage
useEffect(() => {
  const handleMessage = (event: MessageEvent) => {
    if (event.data.type === 'AUTH_SUCCESS') {
      const { token, user } = event.data
      // Handle authentication
    }
  }

  window.addEventListener('message', handleMessage)
  return () => window.removeEventListener('message', handleMessage)
}, [])

// Backend - Callback sends postMessage
const html = `
  <script>
    if (window.opener) {
      window.opener.postMessage(
        {
          type: 'AUTH_SUCCESS',
          token: '${accessToken}',
          user: ${JSON.stringify(user)}
        },
        '${request.nextUrl.origin}' // returnOrigin
      );
      window.close();
    }
  </script>
`
```

## Troubleshooting

### SSL Certificate Not Provisioning

**Problem:** Domain mapping created but SSL certificate stuck in "Provisioning"

**Solutions:**
1. Verify DNS is correctly configured: `dig pr-123.yourapp.example.com`
2. Ensure domain is verified in Google Search Console
3. Check domain ownership: `gcloud domains list-user-verified`
4. Wait 15-30 minutes for SSL provisioning

### Domain Mapping Already Exists

**Problem:** `gcloud beta run domain-mappings create` fails with "already exists"

**Solution:** The workflow checks for existing mappings and skips creation to preserve SSL certificates:

```bash
EXISTING_MAPPING=$(gcloud beta run domain-mappings list \
  --filter="DOMAIN:pr-123.example.com" \
  --format="value(DOMAIN)")

if [ -z "$EXISTING_MAPPING" ]; then
  # Create new mapping
else
  # Skip - preserves SSL certificate
fi
```

### Component Manager Disabled

**Problem:** `gcloud components install beta` fails in GitHub Actions

**Solution:** Use `setup-gcloud` action with `install_components`:

```yaml
- name: Setup gcloud with beta components
  uses: google-github-actions/setup-gcloud@v2
  with:
    install_components: 'beta'
```

### OAuth Popup Blocked

**Problem:** Browser blocks OAuth popup window

**Solutions:**
1. Only open popup in direct response to user action (click handler)
2. Don't open popup in async callback
3. Test in different browsers (Safari is more restrictive)

## Cost Estimation

**Cloud Run:**
- Request: $0.40 per million requests
- CPU: $0.00002400 per vCPU-second
- Memory: $0.00000250 per GiB-second
- Minimum: 0 instances (pay per use)

**Example PR preview costs:**
- 10 PRs × 100 requests/day × 30 days = 30,000 requests
- Cost: ~$0.01/month per PR (negligible)

**Artifact Registry:**
- Storage: $0.10 per GB/month
- Example: 10 images × 500MB = 5GB = $0.50/month

**Total estimated cost:** ~$1-5/month for typical usage

## Example Repository Structure

```
your-app/
├── .github/
│   └── workflows/
│       └── pr-preview-deploy.yml
├── app/
│   └── api/
│       └── auth/
│           ├── github/
│           │   ├── route.ts          # OAuth init
│           │   └── callback/
│           │       └── route.ts      # OAuth callback
├── docs/
│   └── PR_PREVIEW_SETUP.md           # This file
├── Dockerfile
└── package.json
```

## Additional Resources

- [Cloud Run Domain Mappings](https://cloud.google.com/run/docs/mapping-custom-domains)
- [Workload Identity Federation](https://cloud.google.com/iam/docs/workload-identity-federation)
- [GitHub Actions OIDC](https://docs.github.com/en/actions/deployment/security-hardening-your-deployments/about-security-hardening-with-openid-connect)
- [Google Managed Certificates](https://cloud.google.com/load-balancing/docs/ssl-certificates/google-managed-certs)

---

**Built with reference from:** ChipFlow Configurator PR Preview Implementation
