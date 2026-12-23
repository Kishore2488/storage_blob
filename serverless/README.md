# File Vault Pro — Serverless deployment

This deployment is isolated from the existing EC2 deployment. The EC2 workflow and Flask application remain unchanged.

## Components

- API Gateway HTTP API with Cognito JWT authorization
- Python 3.12 Lambda API
- Private, encrypted S3 bucket for file objects
- DynamoDB table keyed by user ID and file ID
- S3 pre-signed PUT and GET URLs (five-minute expiry)

## GitHub Actions configuration

Create a GitHub Actions repository variable named `AWS_ROLE_ARN` containing the ARN of an IAM role trusted by GitHub's OIDC provider. The role trust policy must restrict `token.actions.githubusercontent.com:sub` to this repository and the `serverless` GitHub environment (or the exact branch/environment subject you configure). Grant the role permissions to create/update the SAM CloudFormation stack, Lambda, API Gateway, Cognito, DynamoDB, S3, and the SAM deployment artifact bucket.

Optionally set `AWS_REGION`; it defaults to `ap-south-1`.

The workflow uses the GitHub environment named `serverless`. Configure that environment and its deployment protection rules in repository settings if required.

## Deploy

Push changes under `serverless/` to `main`, or run **File Vault Pro - Serverless CI/CD** manually from the Actions tab. Pull requests run validation only.

After deployment, CloudFormation outputs the API URL, Cognito User Pool ID, Cognito Client ID, issuer URL, S3 bucket, and DynamoDB table.

## API behavior

- `GET /health` — unauthenticated health check
- `GET /vault` — list the authenticated user's folders and files
- `POST /folders` and `DELETE /folders/{folder+}` — folder metadata
- `POST /files/upload-url` — create metadata and return a pre-signed S3 PUT URL
- `POST /files/complete` — mark a completed upload ready
- `GET /files/{file_id}/download` — return a pre-signed S3 GET URL
- `PATCH /files/{file_id}` and `DELETE /files/{file_id}` — update or delete a file

The browser must obtain a Cognito JWT and send it as `Authorization: Bearer <token>`. For uploads, PUT the file bytes directly to the returned `upload_url` with the same content type, then call `/files/complete`.

## Important

The workflow cannot assume an AWS account role until `AWS_ROLE_ARN` and the matching GitHub OIDC trust relationship have been configured. No AWS resources are created merely by committing these files. The EC2 deployment remains independent.
