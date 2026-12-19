# File Vault Pro deployment

This repository contains a Flask application that stores file objects and its JSON index in AWS S3.

## Deployment options

- Docker: build and run the container locally or on a container host.
- Amazon EC2: use the systemd setup script and optional Nginx reverse proxy.
- GitHub Actions: validate on pull requests and deploy to EC2 on pushes to `main`.

## Required environment configuration

Create a server-side `.env` file. Never commit it.

```dotenv
AWS_REGION=ap-south-1
S3_BUCKET_NAME=your-unique-s3-bucket-name
VAULT_API_KEY=replace-with-a-long-random-secret
AWS_ACCESS_KEY_ID=...
AWS_SECRET_ACCESS_KEY=...
```

Prefer an EC2 instance profile / IAM role with least-privilege S3 access instead of static AWS access keys. When using an instance profile, omit the two static credential variables so boto3 uses the instance role.

The EC2 role/user needs the S3 permissions required by this application: `s3:GetObject`, `s3:PutObject`, and `s3:DeleteObject` for the configured bucket objects. The bucket must already exist in the configured region.

## Docker

```bash
cp .env.example .env
# Edit .env with real values
docker compose up --build -d
docker compose logs -f
```

Open `http://localhost:5000`.

## Amazon EC2 manual setup

1. Launch an Ubuntu EC2 instance and attach an IAM role scoped to the target S3 bucket.
2. Allow inbound TCP 22 from your trusted IP and TCP 80 from intended clients. Do not expose port 5000 publicly when using Nginx.
3. Clone or copy the repository into `~/storage_blob`.
4. Create `~/storage_blob/.env` with the values above.
5. Run:

```bash
cd ~/storage_blob
chmod +x deploy/ec2_setup.sh
./deploy/ec2_setup.sh
```

6. Install Nginx and configure the reverse proxy:

```bash
sudo apt-get install -y nginx
sudo cp deploy/nginx-file-vault.conf /etc/nginx/sites-available/file-vault
sudo ln -sf /etc/nginx/sites-available/file-vault /etc/nginx/sites-enabled/file-vault
sudo nginx -t
sudo systemctl reload nginx
```

Configure HTTPS with a valid TLS certificate before exposing the service to the internet.

## GitHub Actions: EC2 deployment

The workflow `.github/workflows/deploy.yml` validates the application and deploys on pushes to `main` (and manual dispatch).

Add these repository or production-environment secrets in GitHub Settings → Secrets and variables → Actions:

- `EC2_HOST`: public DNS name or IP of the EC2 instance.
- `EC2_USER`: SSH user, for example `ubuntu`.
- `EC2_SSH_KEY`: private SSH key matching an authorized key on the instance.

Before the first workflow deployment, create the server-side `~/storage_blob/.env` file and ensure the SSH user can run the required sudo commands. The workflow intentionally does not transmit AWS credentials or the vault API key.

## Health check

```bash
curl http://YOUR_HOST/api/health
```

Expected shape:

```json
{"status":"ok","bucket":"your-unique-s3-bucket-name"}
```

## Production checklist

- Keep `.env` out of Git and restrict access to it on the host.
- Use an EC2 IAM role rather than long-lived AWS keys.
- Enable S3 Block Public Access and use least-privilege bucket policy.
- Configure HTTPS and restrict SSH access.
- Set a strong `VAULT_API_KEY`.
- Review upload size limits, rate limiting, CORS policy, and file validation before public production use.
- Back up and protect the S3 index object; consider versioning on the bucket.
