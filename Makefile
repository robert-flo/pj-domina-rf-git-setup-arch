# Atajos del hijo -arch: lo manda robert-flo/pj-template-arch (plantillas/hijo/Makefile); no lo
# edites en el hijo (./pa regenera). Modelo ravn-webapps-arch: make all en una pasada.
.DEFAULT_GOAL := help

.PHONY: help all build install clean update-upstream sync listo check

help:
	@awk 'BEGIN {FS = ":.*## "} /^[a-z0-9-]+:.*## / {printf "  %-16s %s\n", $$1, $$2}' $(firstword $(MAKEFILE_LIST))

all: clean update-upstream build install ## Clean, update from upstream, build and install in one pass

build: ## Build package with makepkg
	makepkg -s --noconfirm

install: ## Build and install locally (makepkg -si)
	makepkg -si --noconfirm

update-upstream: ## Check and update PKGBUILD from upstream, then refresh .SRCINFO
	scripts/update-local.sh
	makepkg --printsrcinfo > .SRCINFO

clean: ## Clean build artifacts
	rm -rf src pkg *.tar.gz *.pkg.tar.zst

sync: ## Sube template_ref al último main de pj-template-arch, regenera y corre check
	@./pa sync

listo: ## git pull + template + generar + check
	@./pa listo

check: ## Corre ./pa check (genera y verifica)
	@./pa check
