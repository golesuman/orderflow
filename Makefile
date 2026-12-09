# orderflow — build once, deploy many. No static creds:
# local uses AWS SSO (aws sso login), CI uses OIDC role.
ENV ?= dev
REGION ?= ap-south-1
TAG ?= v$(shell date +%Y%m%d).$(shell git rev-parse --short HEAD 2>/dev/null || echo local)
RATE ?= 100
ARTIFACT_BUCKET ?= orderflow-artifacts-$(shell aws sts get-caller-identity --query Account --output text 2>/dev/null)
TFDIR = infra/envs/$(ENV)

.PHONY: install package upload plan apply seed k6-load k6-abuse destroy fmt validate

install:
	pip install -r services/api-handler/requirements.txt --target build/py 2>/dev/null || true

package:
	rm -rf build && mkdir -p build
	for s in api-handler inventory notifier publisher; do \
	  rm -rf build/pkg-$$s build/$$s.zip; \
	  mkdir -p build/pkg-$$s; \
	  pip install -q -r services/$$s/requirements.txt -t build/pkg-$$s/; \
	  cp services/$$s/app.py build/pkg-$$s/; \
	  (cd build/pkg-$$s && zip -qr ../$$s.zip .) ; \
	done
	ls -la build/*.zip

upload: package
	aws s3 cp build/ s3://$(ARTIFACT_BUCKET)/lambdas/ --recursive --exclude "*" --include "*.zip"
	@echo "TAG=$(TAG) — rename zips to tag-pinned keys:"
	@for s in api-handler inventory notifier publisher; do \
	  echo "  aws s3 mv s3://$(ARTIFACT_BUCKET)/lambdas/$$s.zip s3://$(ARTIFACT_BUCKET)/lambdas/$$s/$(TAG).zip"; \
	done

plan:
	cd $(TFDIR) && terraform init \
	  -backend-config="bucket=orderflow-tfstate" \
	  -backend-config="key=orderflow/$(ENV)/terraform.tfstate" \
	  -backend-config="region=$(REGION)" \
	  -backend-config="use_lockfile=true"
	cd $(TFDIR) && terraform plan \
	  -var="region=$(REGION)" \
	  -var="artifact_bucket=$(ARTIFACT_BUCKET)" \
	  -var="lambda_version_tag=$(TAG)" \
	  -var-file="$(ENV).tfvars"

apply:
	cd $(TFDIR) && terraform apply \
	  -var="region=$(REGION)" \
	  -var="artifact_bucket=$(ARTIFACT_BUCKET)" \
	  -var="lambda_version_tag=$(TAG)" \
	  -var-file="$(ENV).tfvars"

seed:
	@echo "POST one order through the edge:"
	@echo 'curl -s -X POST $$(cd $(TFDIR) && terraform output -raw edge_domain)/orders ... (use api_endpoint for direct)'

k6-load:
	k6 run -e BASE_URL=$$(cd $(TFDIR) && terraform output -raw api_endpoint) -e RATE=$(RATE) tests/k6/load.js

k6-abuse:
	k6 run -e BASE_URL=https://$$(cd $(TFDIR) && terraform output -raw edge_domain) tests/k6/abuse.js

destroy:
	cd $(TFDIR) && terraform destroy \
	  -var="region=$(REGION)" \
	  -var="artifact_bucket=$(ARTIFACT_BUCKET)" \
	  -var="lambda_version_tag=$(TAG)" \
	  -var-file="$(ENV).tfvars"

fmt:
	terraform fmt -recursive infra

validate:
	for d in infra/modules/*/; do (cd $$d && terraform init -backend=false >/dev/null 2>&1; terraform validate); done
	python3 -m py_compile services/*/app.py && echo "py OK"

# ---- local simulation (floci; hits the regional HTTP API directly) ----
up-local:
	floci start
	@echo "floci up: http://localhost:4566 (UI: http://localhost:4566/_floci/ui)"

plan-local:
	(cd infra/envs/local && terraform init && terraform plan)

apply-local: package
	set -e; \
	export AWS_ENDPOINT_URL=http://localhost:4566 AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=us-east-1; \
	(cd infra/envs/local && terraform init >/dev/null); \
	(cd infra/envs/local && terraform apply -auto-approve \
	  -target=aws_s3_bucket.artifacts -target=aws_s3_bucket_versioning.artifacts); \
	for s in api-handler inventory notifier publisher; do \
	  aws s3 cp build/$$s.zip s3://orderflow-artifacts-local/lambdas/$$s/vlocal.zip; \
	done; \
	(cd infra/envs/local && terraform apply -auto-approve -var="lambda_version_tag=vlocal"); \
	SECRET=$$(cd infra/envs/local && terraform output -raw notifier_secret_arn 2>/dev/null || true); \
	if [ -n "$$SECRET" ]; then aws secretsmanager put-secret-value --secret-id "$$SECRET" --secret-string '{"webhook_url":""}' >/dev/null || true; fi
	@echo "local stack up. run: make seed-local"

seed-items:
	chmod +x tests/seed-items.sh && ./tests/seed-items.sh

seed-local:
	chmod +x tests/seed-local.sh && ./tests/seed-local.sh

down-local:
	floci stop
