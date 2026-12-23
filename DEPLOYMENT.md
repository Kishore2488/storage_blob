# File Vault Pro deployment

This repository contains a Flask application that stores file objects and its JSON index in AWS S3.

## Deployment options

- Docker: build and run the container locally or on a container host.
- Amazon EC2: the deployment script installs the systemd service and Nginx reverse proxy.
- GitHub Actions: validates on pull requests and deploys to EC2 on pushes to `main` or manual dispatch.

## Required environment configuration

GitHub Actions provisions the server-side `.env` from these production environment secrets:

- `S3_BUCKET_NAME`
- `VAULT_API_KEY`

Set the optional repository/environment variable `AWS_REGION` (defaults to `ap-south-1`). Never commit `.env`.

Prefer an EC2 instance profile / IAM role with least-privilege S3 access instead of static AWS access keys. Do not add long-lived AWS access keys to the EC2 `.env` when using an instance profile.

## Required EC2 IAM role policy

Attach the following permissions to the IAM role associated with the EC2 instance. The deployment script verifies authenticated vault access and will fail with the S3 error if these permissions are missing. The script does not attempt to modify IAM roles because an EC2 application deployment should not have permission to grant itself AWS privileges.

Replace the bucket name if your configured `S3_BUCKET_NAME` differs.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "AllowVaultBucketListing",
      "Effect": "Allow",
      "Action": ["s3:ListBucket"],
      "Resource": "arn:aws:s3:::my-file-vault-2026"
    },
    {
      "Sid": "AllowVaultObjectOperations",
      "Effect": "Allow",
      "Action": [
        "s3:GetObject",
        "s3:PutObject",
        "s3:DeleteObject"
      ],
      "Resource": "arn:aws:s3:::my-file-vault-2026/*"
    }
  ]
}
```

## Deployment

Push to `main` or run the workflow manually from GitHub Actions. The workflow transfers the application and provisions `.env`, then runs `deploy/ec2_setup.sh`.

The deployment script automatically:
1. Installs Python and Nginx using the host package manager (including Amazon Linux 2023).
2. Installs Python dependencies and configures the `file-vault-pro` systemd service.
3. Configures Nginx as a reverse proxy from port 80 to Gunicorn on `127.0.0.1:5000`.
4. Checks the Flask health endpoint through Gunicorn and through Nginx.
5. Calls the authenticated `/api/vault` endpoint to verify API-key authentication and real S3 access, including bucket listing.
6. Fails the deployment with a diagnostic response if S3 permissions or configuration are incorrect.

The EC2 SSH user must have passwordless sudo access for the required package, Nginx, and systemd commands.

## Network requirements

- EC2 security group: allow inbound TCP 22 only from trusted administrator IPs.
- Allow inbound TCP 80 from intended clients.
- Do not expose port 5000 publicly; Gunicorn binds to localhost.
- Configure HTTPS with a valid TLS certificate before production use. The current Nginx configuration is HTTP-only.

## Verify

After deployment:

- Open `http://YOUR_EC2_PUBLIC_IP/`.
- Check `http://YOUR_EC2_PUBLIC_IP/api/health`.
- Enter the configured vault API key in the UI.
- Upload, download, and delete a test file to verify the full S3 object lifecycle.

## Production checklist

- Keep `.env` out of Git and restrict access to it on the host.
- Use an EC2 IAM role rather than long-lived AWS keys.
- Enable S3 Block Public Access and use least-privilege bucket policy.
- Configure HTTPS and restrict SSH access.
- Set a strong, rotated `VAULT_API_KEY`.
- Review upload size limits, rate limiting, CORS policy, and file validation before public production use.
- Back up and protect the S3 index object; consider versioning on the bucket.
