#!/usr/bin/env bash
# Publica el paquete construido en el canal de paquete.yml de robert-flo/omarchy-personal-repo
# (rama gh-pages), con el toolkit de empaquetado de omarchy-pkgs (bin/publish-artifact contra un
# checkout local del canal). Lo manda pj-template-arch (plantillas/hijo/scripts); no lo edites en
# el hijo. Solo lo llama update-upstream.yml dentro del run del cron con un paquete nuevo: el
# workflow_dispatch nunca llega a este paso (aserción estática en tests/test-publicar.sh).
# Exige 3 secretos que Roberto carga a mano (pj-template/docs/runbook-secrets-empaquetado-arch.md;
# ningún paso los prueba): SSH_DEPLOY_KEY (deploy key con write sobre omarchy-personal-repo),
# GPG_PRIVATE_KEY y GPG_PASSPHRASE (llave de firma del canal, passphrase vacía si no tiene).
set -euo pipefail

readonly CANAL_REPO="robert-flo/omarchy-personal-repo"
readonly PKGS_REPO="robert-flo/omarchy-pkgs"
readonly ARCH_DESTINO="x86_64"   # el canal publica en x86_64; los paquetes any entran ahí

die() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

canal_de_paquete() {
  local f="${PAQUETE_YML:-paquete.yml}"
  [[ -f "$f" ]] || die "no encuentro $f: corré desde la raíz del hijo -arch"
  local c
  c="$(sed -nE 's/^canal:[[:space:]]*["'"'"']?([^"'"'"' #]+).*$/\1/p' "$f" | head -n 1)"
  printf '%s' "${c:-stable}"
}

main() {
  local canal keyfile key_fpr canal_dir f pkg_file log import_status
  local archivos=()

  (( $# >= 1 )) || die "uso: publicar.sh <pkg.tar.zst>..."
  for f in "$@"; do
    [[ -f "$f" && "$f" == *.pkg.tar.zst && "$f" != *.sig ]] \
      || die "no es un paquete construido (*.pkg.tar.zst): $f"
    archivos+=("$f")
  done
  pkg_file="${archivos[0]}"

  canal="${CANAL:-$(canal_de_paquete)}"
  [[ $canal =~ ^[a-z0-9][a-z0-9._-]*$ ]] || die "canal inválido: $canal"

  : "${SSH_DEPLOY_KEY:?"FALTA SSH_DEPLOY_KEY: el runbook-secrets-empaquetado-arch.md de pj-template trae cómo cargarla"}"
  : "${GPG_PRIVATE_KEY:?"FALTA GPG_PRIVATE_KEY: el runbook-secrets-empaquetado-arch.md de pj-template trae cómo cargarla"}"
  GPG_PASSPHRASE="${GPG_PASSPHRASE:-}"

  # dir no es local: el trap EXIT corre al salir del script, ya fuera de main.
  dir="$(mktemp -d "${TMPDIR:-/tmp}/publicar.XXXXXX")"
  trap 'rm -rf "$dir"' EXIT

  # 1. Toolkit de empaquetado: la rama personal del fork es la que trae bin/publish-artifact y
  #    sus helpers (la upstream de omacom no conoce el canal personal).
  git clone --depth 1 --branch personal "https://github.com/$PKGS_REPO" "$dir/omarchy-pkgs" >/dev/null 2>&1 \
    || die "no se pudo clonar $PKGS_REPO (rama personal)"

  # 2. El canal gh-pages, con la deploy key (nunca el PAT: el runbook lo prohíbe).
  keyfile="$dir/ssh/deploy_key"
  mkdir -m 700 "$dir/ssh"
  umask 077
  printf '%s\n' "$SSH_DEPLOY_KEY" > "$keyfile"
  umask 022
  export GIT_SSH_COMMAND="ssh -i $keyfile -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
  git clone --depth 1 --branch gh-pages "git@github.com:$CANAL_REPO.git" "$dir/repo" >/dev/null 2>&1 \
    || die "no se pudo clonar $CANAL_REPO (gh-pages) con SSH_DEPLOY_KEY"

  # 3. Agregar el paquete al db del canal y firmar los .pkg (publish-artifact: los paquetes y sus
  #    firmas primero, el db al final; re-publicar la misma versión es un skip verde y no toca nada).
  log="$dir/publish.log"
  if ! REMOTE="$dir/repo" "$dir/omarchy-pkgs/bin/publish-artifact" \
      --mirror "$canal" --arch "$ARCH_DESTINO" "${archivos[@]}" >"$log" 2>&1; then
    cat "$log" >&2
    die "publish-artifact falló: el paquete no entró al canal $canal"
  fi
  cat "$log"

  # 4. Las piezas del canal que publish-artifact no deja: firmas armor del db y files y los
  #    aliases omarchy-personal.* (pacman consume [omarchy-personal], no [omarchy]). Solo cuando
  #    el toolkit dejó algo nuevo en el checkout; si nada cambió, el canal ya sirve esta versión.
  if [[ -z "$(git -C "$dir/repo" status --porcelain)" ]]; then
    echo "nada que publicar: el canal $canal ya sirve $(basename "$pkg_file")"
    return 0
  fi
  canal_dir="$dir/repo/$canal/$ARCH_DESTINO"
  for f in omarchy.db omarchy.files; do
    [[ -f "$canal_dir/$f" ]] || die "el toolkit no dejó $f en $canal_dir"
  done
  cp -f "$canal_dir/omarchy.db" "$canal_dir/omarchy-personal.db"
  cp -f "$canal_dir/omarchy.files" "$canal_dir/omarchy-personal.files"
  export GNUPGHOME="$dir/gnupg"
  mkdir -m 700 "$GNUPGHOME"
  # Huella de la clave recién importada (IMPORT_OK). Nunca la primera secreta del
  # keyring: si ya hubiera otra, firmaría con la equivocada (issue #21).
  import_status="$(printf '%s\n' "$GPG_PRIVATE_KEY" \
    | gpg --batch --quiet --status-fd 1 --import 2>/dev/null || true)"
  key_fpr="$(printf '%s\n' "$import_status" \
    | awk '/^\[GNUPG:\] IMPORT_OK /{print $4; exit}')"
  [[ -n $key_fpr ]] || die "no se pudo importar GPG_PRIVATE_KEY"
  for f in omarchy.db omarchy.files omarchy-personal.db omarchy-personal.files; do
    # --armor sin --output escribe $f.asc, que pacman no lee: la firma tiene
    # que quedar en $f.sig o el DB nuevo viaja con la firma vieja.
    rm -f "$canal_dir/$f.asc"
    gpg --batch --yes --pinentry-mode loopback --passphrase "$GPG_PASSPHRASE" \
      --detach-sign --armor --output "$canal_dir/$f.sig" --local-user "$key_fpr" "$canal_dir/$f"
  done

  # 5. Publicar de verdad: commit y push a gh-pages.
  git -C "$dir/repo" add -A
  git -C "$dir/repo" -c user.name="github-actions[bot]" \
      -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
      commit -q -m "publish: $(basename "$pkg_file")"
  git -C "$dir/repo" push -q origin gh-pages
  echo "publicado $(basename "$pkg_file") en el canal $canal de $CANAL_REPO"
  [[ -z "${GITHUB_STEP_SUMMARY:-}" ]] \
    || printf 'Publicado %s en el canal %s de %s.\n' "$(basename "$pkg_file")" "$canal" "$CANAL_REPO" >> "$GITHUB_STEP_SUMMARY"
}

main "$@"
