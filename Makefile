IMAGE ?= ghcr.io/CHANGE_ME/prefect-swarm:0.1.0
ADDR  ?= $(shell ip -4 route get 1.1.1.1 | awk '{print $$7; exit}')
SHELL := bash

.PHONY: build push swarm secrets deploy ps down

build:
	docker build -t $(IMAGE) app

push: build
	docker push $(IMAGE)

# IPv4 advertise address: init fails on hosts with several IPv6 addresses.
# Data-path port 7789: the default 4789 clashes with other VXLAN users (Calico, Flannel).
swarm:
	docker swarm init --advertise-addr $(ADDR) --data-path-port 7789

secrets:
	openssl rand -hex 16 | docker secret create pg_password -
	read -rsp 'Prefect UI password: ' p; echo; printf 'admin:%s' "$$p" | docker secret create prefect_auth -
	openssl rand -hex 16 | docker secret create grafana_admin_password -
	read -rsp 'Cloudflare tunnel token: ' t; echo; printf '%s' "$$t" | docker secret create cf_tunnel_token -

deploy:
	IMAGE=$(IMAGE) docker stack deploy -c stack.yml prefect

ps:
	docker stack services prefect

down:
	docker stack rm prefect
