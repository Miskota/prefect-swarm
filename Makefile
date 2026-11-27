IMAGE ?= ghcr.io/miskota/prefect-swarm:0.1.0
ADDR  ?= $(shell ip -4 route get 1.1.1.1 | awk '{print $$7; exit}')
SHELL := bash

.PHONY: build push swarm secrets deploy up ps scale down

build:
	docker build -t $(IMAGE) app

push: build
	docker push $(IMAGE)

# IPv4 advertise address: init fails on hosts with several IPv6 addresses.
# Data-path port 7789: the default 4789 clashes with other VXLAN users (Calico, Flannel).
swarm:
	docker swarm init --advertise-addr $(ADDR) --data-path-port 7789

# .env (gitignored) is the readable copy of the secrets. Created once with random values.
.env:
	printf 'PG_PASSWORD=%s\nPREFECT_AUTH=admin:%s\nGRAFANA_ADMIN_PASSWORD=%s\nCF_TUNNEL_TOKEN=\n' \
	  $$(openssl rand -hex 16) $$(openssl rand -hex 12) $$(openssl rand -hex 16) > $@
	chmod 600 $@
	@echo "Created .env with random passwords. Set CF_TUNNEL_TOKEN in it if you use the tunnel."

# Secrets in use can't be replaced: to rotate, edit .env, then `make down`, wait, `make secrets deploy`.
secrets: .env
	set -a; . ./.env; set +a; \
	for s in pg_password prefect_auth grafana_admin_password cf_tunnel_token; do \
	  v=$$(printenv $${s^^}); printf '%s' "$${v:-none}" | docker secret create $$s - || exit 1; \
	done

deploy:
	IMAGE=$(IMAGE) docker stack deploy -c stack.yml prefect

# From any state: init Swarm and create the secrets only if they're missing, then deploy.
up:
	@docker info -f '{{.Swarm.LocalNodeState}}' | grep -qx active || $(MAKE) swarm
	@docker secret inspect pg_password >/dev/null 2>&1 || $(MAKE) secrets
	$(MAKE) deploy

ps:
	docker stack services prefect

# make scale N=3. Resets to stack.yml's replicas on the next deploy.
scale:
	docker service scale prefect_prefect-worker=$(N)

down:
	docker stack rm prefect
