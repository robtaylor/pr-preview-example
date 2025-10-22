#!/bin/bash
set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo -e "${GREEN}Google Cloud PR Preview Setup${NC}"
echo "================================"
echo ""

# Check if gcloud is installed
if ! command -v gcloud &> /dev/null; then
    echo -e "${RED}Error: gcloud CLI not found${NC}"
    echo "Install it from: https://cloud.google.com/sdk/docs/install"
    exit 1
fi

# Prompt for project details
read -p "Enter your GCP Project ID: " PROJECT_ID
read -p "Enter your GitHub organization/username: " GITHUB_ORG
read -p "Enter your GitHub repository name: " GITHUB_REPO
read -p "Enter GCP region (default: us-central1): " REGION
REGION=${REGION:-us-central1}

echo ""
echo -e "${YELLOW}Setting up with:${NC}"
echo "  Project ID: $PROJECT_ID"
echo "  GitHub: $GITHUB_ORG/$GITHUB_REPO"
echo "  Region: $REGION"
echo ""
read -p "Continue? (y/n) " -n 1 -r
echo ""
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    exit 1
fi

# Set project
echo -e "${GREEN}Setting active project...${NC}"
gcloud config set project $PROJECT_ID

# Get project number
PROJECT_NUMBER=$(gcloud projects describe $PROJECT_ID --format="value(projectNumber)")

# Enable APIs
echo -e "${GREEN}Enabling required APIs...${NC}"
gcloud services enable run.googleapis.com
gcloud services enable artifactregistry.googleapis.com
gcloud services enable compute.googleapis.com
gcloud services enable iamcredentials.googleapis.com

# Create Artifact Registry repository
echo -e "${GREEN}Creating Artifact Registry repository...${NC}"
gcloud artifacts repositories create pr-previews \
  --repository-format=docker \
  --location=$REGION \
  --description="Docker repository for PR preview deployments" \
  || echo "Repository might already exist"

# Create Workload Identity Pool
echo -e "${GREEN}Creating Workload Identity Pool...${NC}"
gcloud iam workload-identity-pools create "github-actions" \
  --location="global" \
  --description="GitHub Actions pool for PR previews" \
  || echo "Pool might already exist"

# Create Workload Identity Provider
echo -e "${GREEN}Creating Workload Identity Provider...${NC}"
gcloud iam workload-identity-pools providers create-oidc "github-provider" \
  --location="global" \
  --workload-identity-pool="github-actions" \
  --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="google.subject=assertion.sub,attribute.actor=assertion.actor,attribute.repository=assertion.repository" \
  --attribute-condition="assertion.repository_owner=='$GITHUB_ORG'" \
  || echo "Provider might already exist"

# Create service account
echo -e "${GREEN}Creating service account...${NC}"
gcloud iam service-accounts create github-actions-deploy \
  --display-name="GitHub Actions PR Preview Deployment" \
  || echo "Service account might already exist"

SERVICE_ACCOUNT="github-actions-deploy@${PROJECT_ID}.iam.gserviceaccount.com"

# Grant permissions
echo -e "${GREEN}Granting permissions to service account...${NC}"
gcloud projects add-iam-policy-binding $PROJECT_ID \
  --member="serviceAccount:$SERVICE_ACCOUNT" \
  --role="roles/run.admin"

gcloud projects add-iam-policy-binding $PROJECT_ID \
  --member="serviceAccount:$SERVICE_ACCOUNT" \
  --role="roles/artifactregistry.writer"

gcloud projects add-iam-policy-binding $PROJECT_ID \
  --member="serviceAccount:$SERVICE_ACCOUNT" \
  --role="roles/iam.serviceAccountUser"

# Allow GitHub Actions to impersonate service account
echo -e "${GREEN}Configuring Workload Identity Federation...${NC}"
gcloud iam service-accounts add-iam-policy-binding \
  "$SERVICE_ACCOUNT" \
  --role="roles/iam.workloadIdentityUser" \
  --member="principalSet://iam.googleapis.com/projects/$PROJECT_NUMBER/locations/global/workloadIdentityPools/github-actions/attribute.repository/$GITHUB_ORG/$GITHUB_REPO"

# Output secrets for GitHub
echo ""
echo -e "${GREEN}✅ Setup complete!${NC}"
echo ""
echo -e "${YELLOW}Add these secrets to your GitHub repository:${NC}"
echo "Go to: https://github.com/$GITHUB_ORG/$GITHUB_REPO/settings/secrets/actions"
echo ""
echo "WIF_PROVIDER:"
echo "projects/$PROJECT_NUMBER/locations/global/workloadIdentityPools/github-actions/providers/github-provider"
echo ""
echo "WIF_SERVICE_ACCOUNT:"
echo "$SERVICE_ACCOUNT"
echo ""
echo -e "${YELLOW}Next steps:${NC}"
echo "1. Add the secrets above to GitHub"
echo "2. Configure DNS (see docs/DNS.md)"
echo "3. Verify domain ownership: gcloud domains verify YOUR_DOMAIN.com"
echo "4. Update .github/workflows/pr-preview-deploy.yml with your domain"
echo "5. Open a PR to test!"
