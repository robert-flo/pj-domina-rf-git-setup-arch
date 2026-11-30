#!/usr/bin/env bash
# shellcheck disable=SC2016

# Network-free contract tests for the on-the-fly packaging workflow:
# package.yml structure, the PKGBUILD contract, .SRCINFO consistency, and
# the version/tarball derivation run against local git fixtures.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
PACKAGE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
readonly PACKAGE_DIR
readonly WORKFLOW="$PACKAGE_DIR/.github/workflows/package.yml"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/package-workflow-test.XXXXXX")"
readonly TEST_ROOT

trap 'rm -rf "$TEST_ROOT"' EXIT

die() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

have() {
  grep -qF -- "$1" "$WORKFLOW" || die "package.yml is missing: $1"
}

miss() {
  ! grep -qF -- "$1" "$2" || die "$3"
}

expect_fail() { # expect_fail <por que debe fallar> <cmd...>
  local why="$1"; shift
  # En subshell: die del check hace exit y no debe matar el test entero.
  if ( "$@" ) > /dev/null 2>&1; then
    die "la mutación no fue detectada: $why"
  fi
}

# The run body of a named step, extracted from the YAML and dedented: this
# is the logic the workflow will execute, tested directly instead of trusted.
extract_run() {
  awk -v step="$1" '
    $0 == "      - name: " step { found_step = 1; next }
    found_step && /^        run: \|/ { in_run = 1; next }
    in_run {
      if ($0 ~ /^ {10}/) { sub(/^ {10}/, ""); print; next }
      if ($0 ~ /^[[:space:]]*$/) { next }
      exit
    }
  ' "${2:-$WORKFLOW}"
}

# package.yml structure: dispatch trigger, Arch container, checkout at the
# payload sha, git archive of that sha, install test, artifact upload.
have 'repository_dispatch:'
have 'Checkout this package repository'
have 'source-updated'
have 'image: archlinux:base'
have 'repository: ${{ steps.source.outputs.repo }}'
have 'ref: ${{ steps.source.outputs.sha }}'
have 'fetch-depth: 0'
have 'archive --format=tar.gz'
have 'pj-domina-rf-git-setup-${pkgver}/'
have 'pacman -U --noconfirm'
have '/usr/bin/git-setup'
have '/opt/git-setup/git-setup'
have '/usr/share/applications/git-setup.desktop'
have 'runtime/helper runtime/lib'
have '/opt/git-setup/runtime/commands.tsv'
have 'runtime/completion'
have 'make/workflow'
have 'workflow companion'
have '/usr/bin/git-setup help'
have '/opt/git-setup/git-setup help'
have 'default: robert-flo/pj-domina-rf-git-setup-arch'
have '${GITHUB_REPOSITORY%-arch}'
have 'actions/upload-artifact@v4'
have 'path: build/*.pkg.tar.zst'
have 'if-no-files-found: error'

# El orden importa: archlinux:base no trae git ni makepkg, así que las
# dependencias se instalan antes del primer paso que los usa.
deps_line="$(grep -n '      - name: Install build and runtime dependencies' "$WORKFLOW" | cut -d: -f1)"
version_line="$(grep -n '      - name: Compute the trackable version and generate the tarball' "$WORKFLOW" | cut -d: -f1)"
[[ -n "$deps_line" && -n "$version_line" && "$deps_line" -lt "$version_line" ]] || \
  die 'the dependency install step must come before the version step (the base image has no git)'
checkout_line="$(grep -n '      - name: Checkout the source at the dispatched commit' "$WORKFLOW" | cut -d: -f1)"
[[ -n "$checkout_line" && "$deps_line" -lt "$checkout_line" ]] || \
  die 'the dependency install step must come before the source checkout (the REST fallback leaves no history)'

# PKGBUILD contract: the tag tarball and its fixed checksum are gone, the
# generated tarball enters as a local source with SKIP, the launcher keeps
# its real checksum, and the version comes from PKGVER.
miss 'archive/refs/tags' "$PACKAGE_DIR/PKGBUILD" 'PKGBUILD still references the tag tarball'
grep -qF 'pkgver="${PKGVER:-0.2.0}"' "$PACKAGE_DIR/PKGBUILD" || \
  die 'PKGBUILD does not take the version from PKGVER'
grep -qF '${pkgname}-${pkgver}.tar.gz' "$PACKAGE_DIR/PKGBUILD" || \
  die 'PKGBUILD does not declare the generated tarball as a local source'
grep -qF "'SKIP'" "$PACKAGE_DIR/PKGBUILD" || \
  die 'PKGBUILD does not skip the checksum of the generated tarball'
grep -qF 'e1940018f1f1f042fdb697fdfcf022076cfcd2821c3689aaa3fd5c6d3583f150' "$PACKAGE_DIR/PKGBUILD" || \
  die 'PKGBUILD lost the launcher checksum'
grep -qF 'source_dir="${srcdir}/pj-domina-rf-git-setup-${pkgver}"' "$PACKAGE_DIR/PKGBUILD" || \
  die 'package() no longer matches the tarball layout'

# .SRCINFO is regenerated to the same contract. El .SRCINFO sangra con
# tab: el patrón genera el tab con $'\t' para no depender de un tab
# literal en este archivo.
miss 'archive/refs/tags' "$PACKAGE_DIR/.SRCINFO" '.SRCINFO still references the tag tarball'
srcinfo_lead=$'\t'
grep -qE "^${srcinfo_lead}pkgver = 0\.2\.0$" "$PACKAGE_DIR/.SRCINFO" || die '.SRCINFO pkgver is not the 0.2.0 base'
grep -qE "^${srcinfo_lead}source = git-setup-0\.2\.0\.tar\.gz$" "$PACKAGE_DIR/.SRCINFO" || die '.SRCINFO missing the generated tarball source'
grep -qE "^${srcinfo_lead}source = git-setup$" "$PACKAGE_DIR/.SRCINFO" || die '.SRCINFO missing the launcher source'
grep -qE "^${srcinfo_lead}sha256sums = SKIP$" "$PACKAGE_DIR/.SRCINFO" || die '.SRCINFO does not skip the tarball checksum'
grep -qE "^${srcinfo_lead}sha256sums = e1940018f1f1f042fdb697fdfcf022076cfcd2821c3689aaa3fd5c6d3583f150$" "$PACKAGE_DIR/.SRCINFO" || \
  die '.SRCINFO lost the launcher checksum'

# Version derivation against real git fixtures.
version_script="$TEST_ROOT/version.sh"
extract_run 'Compute the trackable version and generate the tarball' > "$version_script"
[[ -s "$version_script" ]] || die 'could not extract the version step from package.yml'
bash -n "$version_script" || die 'the extracted version step is not valid bash'

make_fixture() { # make_fixture <name> <commits> <tag?>
  local repo="$TEST_ROOT/$1"
  mkdir -p "$repo"
  git -C "$repo" init -q
  git -C "$repo" config user.name 'Fixture'
  git -C "$repo" config user.email fixture@example.test
  # El fixture no hereda la config global de git: con tag.gpgsign y
  # commit.gpgsign activos globalmente el tag del fixture muere y la
  # versión cae al total de commits (issue #16, hallazgo del PR #15).
  git -C "$repo" config tag.gpgsign false
  git -C "$repo" config commit.gpgsign false
  for _ in $(seq 1 "$2"); do
    printf '%s\n' "$RANDOM" > "$repo/file"
    git -C "$repo" add file
    git -C "$repo" commit -qm 'fixture commit'
  done
  if [[ -n ${3:-} ]]; then
    git -C "$repo" tag "$3" HEAD~3 2>/dev/null || git -C "$repo" tag "$3" HEAD
  fi
  printf '%s\n' "$repo"
}

run_version() { # run_version <fixture repo> -> echoes "pkgver sha"
  local out="$TEST_ROOT/gh-output" build="$TEST_ROOT/build"
  rm -rf "$out" "$build"
  SRC_DIR="$1" REF_SHA='' PKG_BUILD="$build" GITHUB_OUTPUT="$out" \
    bash "$version_script" >"$TEST_ROOT/version.log" 2>&1
  printf '%s %s\n' "$(sed -n 's/^pkgver=//p' "$out")" "$(sed -n 's/^sha=//p' "$out")"
}

# Tagged fixture: tag v0.2.0 two commits back, three commits after the tag.
tagged="$(make_fixture tagged 5 'v0.2.0')"
read -r pkgver sha <<<"$(run_version "$tagged")"
expected="0.2.0.r3.$(git -C "$tagged" rev-parse --short=7 HEAD)"
[[ $pkgver == "$expected" ]] || die "tagged fixture: expected $expected, got $pkgver"
[[ $sha == "$(git -C "$tagged" rev-parse HEAD)" ]] || die 'the reported sha is not the packaged commit'
tarball="$TEST_ROOT/build/git-setup-${pkgver}.tar.gz"
[[ -s "$tarball" ]] || die "the tarball was not generated: $tarball"
# El listing va a un archivo: tar | head -1 con pipefail muere por SIGPIPE
# de forma esporádica cuando head cierra el pipe antes de que tar termine.
tar -tzf "$tarball" > "$TEST_ROOT/tarball.listing" 2>/dev/null
head -1 "$TEST_ROOT/tarball.listing" | grep -qF "pj-domina-rf-git-setup-${pkgver}/" || \
  die 'the tarball root does not match the package() layout'

# Untagged fixture: no tags, so N is the total number of commits.
untagged="$(make_fixture untagged 2)"
read -r pkgver sha <<<"$(run_version "$untagged")"
expected="0.2.0.r2.$(git -C "$untagged" rev-parse --short=7 HEAD)"
[[ $pkgver == "$expected" ]] || die "untagged fixture: expected $expected, got $pkgver"

# ---------------------------------------------------------------------- #
# El fixture no hereda la config global de git (issue #16, hallazgo del  #
# PR #15): con tag.gpgsign y commit.gpgsign activos en la config global  #
# y GIT_EDITOR=false, el tag del fixture debe crearse igual (sin firmar) #
# y la versión seguir siendo 0.2.0.r3. Sin este aislamiento la suite     #
# solo pasaba con GIT_CONFIG_GLOBAL=/dev/null.                           #
# ---------------------------------------------------------------------- #
signed_config="$TEST_ROOT/gitconfig-signed"
cat > "$signed_config" <<'EOF'
[user]
	 signingkey = 0000000000000000000000000000000000000000
[commit]
	 gpgsign = true
[tag]
	 gpgsign = true
EOF
signed_repo="$(GIT_CONFIG_GLOBAL="$signed_config" GIT_EDITOR=false make_fixture signed 5 'v0.2.0')"
if ! git -C "$signed_repo" rev-parse HEAD >/dev/null 2>&1; then
  die 'el fixture con firmas activas quedó sin commits: make_fixture hereda la config global de git (issue #16)'
fi
git -C "$signed_repo" rev-parse -q --verify 'v0.2.0' >/dev/null 2>&1 \
  || die 'el fixture con firmas activas perdió el tag v0.2.0: make_fixture hereda la config global de git (issue #16)'
read -r signed_pkgver _ <<<"$(GIT_CONFIG_GLOBAL="$signed_config" GIT_EDITOR=false run_version "$signed_repo")"
signed_expected="0.2.0.r3.$(git -C "$signed_repo" rev-parse --short=7 HEAD)"
[[ $signed_pkgver == "$signed_expected" ]] || die "signed fixture: expected $signed_expected, got $signed_pkgver"

# Mutación: el mismo make_fixture sin el desactivado de firmas muere con
# ese entorno, o sea que el aislamiento es lo que salva al fixture.
test_file="$SCRIPT_DIR/test-package-workflow.sh"
stripped_fixture="$TEST_ROOT/make_fixture.sin-firmas.sh"
awk '/^make_fixture\(\)/{p=1} p{print} p&&/^}/{exit}' "$test_file" \
  | sed -e '/git -C "$repo" config tag.gpgsign false/d' \
        -e '/git -C "$repo" config commit.gpgsign false/d' > "$stripped_fixture"
grep -q 'config tag.gpgsign false' "$stripped_fixture" && die 'la mutación no quitó el desactivado de tag.gpgsign'
grep -q 'config commit.gpgsign false' "$stripped_fixture" && die 'la mutación no quitó el desactivado de commit.gpgsign'
expect_fail 'make_fixture sin el desactivado de firmas muere con firmas activas' \
  env GIT_CONFIG_GLOBAL="$signed_config" GIT_EDITOR=false bash -c '
    set -Eeuo pipefail
    die() { printf "FAIL: %s\n" "$1" >&2; exit 1; }
    source "$1"
    repo="$(make_fixture mutado 1)"
    test -d "$repo"
  ' _ "$stripped_fixture"

# The build and install step is syntactically valid.
build_script="$TEST_ROOT/build.sh"
extract_run 'Build the package and install-test it' > "$build_script"
[[ -s "$build_script" ]] || die 'could not extract the build step from package.yml'
bash -n "$build_script" || die 'the extracted build step is not valid bash'

# ---------------------------------------------------------------------- #
# Default del input repo: con owner y sin el sufijo -arch.                #
# ---------------------------------------------------------------------- #
resolve_script="$TEST_ROOT/resolve.sh"
extract_run 'Resolve the dispatched source' > "$resolve_script"
[[ -s "$resolve_script" ]] || die 'could not extract the resolve step from package.yml'
bash -n "$resolve_script" || die 'the extracted resolve step is not valid bash'

check_ownerful() { # check_ownerful <github_output_file> <why>
  local repo
  repo="$(sed -n 's/^repo=//p' "$1")"
  [[ $repo == */* ]] || die "el default del input repo no lleva owner ($2): '$repo'"
  [[ $repo != *-arch ]] || die "el default del input repo arrastra el sufijo -arch ($2): '$repo'"
}

run_resolve() { # run_resolve <script> <env...> -> imprime repo resuelto
  local script="$1"; shift
  local out="$TEST_ROOT/resolve-output"
  rm -f "$out"
  env -u DISPATCH_REPO -u DISPATCH_SHA -u INPUT_REPO -u INPUT_SHA \
    "$@" GITHUB_OUTPUT="$out" GITHUB_REPOSITORY='robert-flo/pj-domina-rf-git-setup-arch' \
    bash "$script"
  printf '%s\n' "$(sed -n 's/^repo=//p' "$out")"
}

# workflow_dispatch con defaults: el input vale este repo (con -arch) y el
# paso lo reduce a la fuente con owner.
resolved="$(run_resolve "$resolve_script" INPUT_REPO='robert-flo/pj-domina-rf-git-setup-arch')"
[[ $resolved == 'robert-flo/pj-domina-rf-git-setup' ]] || \
  die "workflow_dispatch con defaults resolvio '$resolved', esperaba la fuente con owner"
check_ownerful "$TEST_ROOT/resolve-output" 'dispatch con defaults'

# repository_dispatch manda su propio repo y el paso no lo toca.
resolved="$(run_resolve "$resolve_script" DISPATCH_REPO='octocat/otra-fuente')"
[[ $resolved == 'octocat/otra-fuente' ]] || die "repository_dispatch altero el repo despachado: $resolved"

# repository_dispatch sin payload: cae al default derivado, con owner.
resolved="$(run_resolve "$resolve_script")"
[[ $resolved == 'robert-flo/pj-domina-rf-git-setup' ]] || \
  die "dispatch sin payload resolvio '$resolved', esperaba la fuente con owner"

# Mutación: el default viejo hardcodeado sin owner debe morir en el check.
old_resolve="$TEST_ROOT/resolve-old.sh"
cat > "$old_resolve" <<'OLD_RESOLVE'
repo="${DISPATCH_REPO:-${INPUT_REPO:-pj-domina-rf-git-setup}}"
sha="${DISPATCH_SHA:-${INPUT_SHA:-}}"
{
  printf 'repo=%s\n' "$repo"
  printf 'sha=%s\n' "$sha"
} >> "$GITHUB_OUTPUT"
OLD_RESOLVE
resolved="$(run_resolve "$old_resolve")"
[[ $resolved == 'pj-domina-rf-git-setup' ]] || die "el fixture de la mutación no reproduce el bug: $resolved"
expect_fail 'default sin owner' check_ownerful "$TEST_ROOT/resolve-output" 'default viejo hardcodeado'

check_dispatch_inputs_literal() { # check_dispatch_inputs_literal <workflow_file>
  local workflow="${1:-$WORKFLOW}" inputs
  inputs="$(awk '
    /^  workflow_dispatch:/ { in_wd = 1; next }
    in_wd && /^    inputs:/ { in_inputs = 1; next }
    in_inputs {
      if (/^ {6}/) { print; next }
      if (/^[[:space:]]*$/) { next }
      exit
    }
  ' "$workflow")"
  [[ -n "$inputs" ]] || die "no se pudo extraer on.workflow_dispatch.inputs de $workflow"
  if grep -qF '${{' <<<"$inputs"; then
    die "on.workflow_dispatch.inputs contiene una expresión \${{ }}: GitHub Actions no admite expresiones en defaults de inputs"
  fi
}

# Aserción estática: los defaults de workflow_dispatch.inputs no admiten expresiones ${{ }}.
check_dispatch_inputs_literal "$WORKFLOW"

# Mutación: un default con expresión en workflow_dispatch.inputs debe morir en la aserción.
mutated_workflow="$TEST_ROOT/package-with-expression-default.yml"
sed 's|default: robert-flo/pj-domina-rf-git-setup-arch|default: ${{ github.repository }}|' "$WORKFLOW" \
  > "$mutated_workflow"
expect_fail 'default con expresión ${{ }}' check_dispatch_inputs_literal "$mutated_workflow"

# Opción A: package.yml NO debe publicar directo a gh-pages ni usar omarchy-pkgs.
miss 'bash omarchy-pkgs/bin/publish-artifact' "$WORKFLOW" 'package.yml no debe publicar directo a gh-pages (opción A)'
miss 'ref: gh-pages' "$WORKFLOW" 'package.yml no debe tocar gh-pages (opción A)'
printf 'PASS: %s (opción A)\n' "$WORKFLOW"
