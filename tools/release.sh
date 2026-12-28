#!/usr/bin/env bash
# Publish a release on GitHub and the AUR.
#
#   bash tools/release.sh [-n] X.Y.Z   release main as X.Y.Z
#   bash tools/release.sh [-n] aur     only update the AUR package to the current main
#
#   -n  dry run: do the checks and builds, show the changes and publish nothing
#
# CHANGELOG.md needs a section "## X.Y.Z (unreleased)" or "## Unreleased" first; it becomes the
# release notes. The work is done in a temporary clone, and nothing is published before the
# question. After a failure, run the same command again: finished steps are skipped.
#
# Requires: base-devel, nim, nimtest, gh (logged in) and an SSH key for the AUR account.

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export GH_REPO=Vyrnexis/nimdow-wl
GITHUB_SOURCE="git+https://github.com/$GH_REPO.git"
AUR_URL="${AUR_URL:-ssh://aur@aur.archlinux.org/nimdow-wl-git.git}"
export PATH="$HOME/.nimble/bin:$PATH"

die() { echo "release: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

DRY=0
if [ "${1:-}" = "-n" ]; then DRY=1; shift; fi
[ $# -eq 1 ] || die "usage: tools/release.sh [-n] X.Y.Z|aur"
VERSION=$1

# --- Checks -----------------------------------------------------------------
step "Checking the checkout and the accounts"
cd "$ROOT"
[ "$(git branch --show-current)" = main ] || die "not on main"
[ -z "$(git status --porcelain)" ] || die "there are uncommitted changes"
git fetch -q --tags origin
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || die "main differs from origin/main: push or pull first"
gh auth status >/dev/null 2>&1 || die "gh is not logged in"

current=$(sed -n 's/^version *= *"\(.*\)"/\1/p' nimdow.nimble)
if [ "$VERSION" = aur ]; then
  VERSION=$current
  git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null || die "v$VERSION is not released yet"
fi
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "'$VERSION' is not a version like 1.2.3"
[ "$(vercmp "$VERSION" "$current")" -ge 0 ] || die "$VERSION is older than the current $current"
TAG=v$VERSION
TAGGED=0
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then TAGGED=1; fi

# The clones have no user.name of their own: commit as this checkout does.
GIT_AUTHOR_NAME=$(git config user.name) || die "git user.name is not set"
GIT_AUTHOR_EMAIL=$(git config user.email) || die "git user.email is not set"
export GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL
export GIT_COMMITTER_NAME=$GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL=$GIT_AUTHOR_EMAIL

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
git clone -q -b main "$ROOT" "$TMP/repo"
git -C "$TMP/repo" remote set-url origin "$(git remote get-url origin)"
git clone -q "$AUR_URL" "$TMP/aur"
cd "$TMP/repo"

# --- Release commit ---------------------------------------------------------
if [ $TAGGED = 0 ]; then
  step "Preparing $VERSION"
  sed -i "s/^version *= *\".*\"/version = \"$VERSION\"/" nimdow.nimble
  sed -i "s/^pkgver=.*/pkgver=$VERSION.r0.g0000000/" packaging/arch/PKGBUILD
  # Only an undated heading, so that a second run keeps the date.
  sed -i -E "s/^## (${VERSION//./\\.}( \(unreleased\))?|Unreleased)\$/## $VERSION ($(date +%F))/I" CHANGELOG.md
  (cd packaging/arch && makepkg --printsrcinfo > .SRCINFO)
  if ! git diff --quiet; then
    git commit -qam "Release $VERSION"
    git show --format='%h %s' HEAD
  fi
fi
awk -v heading="## $VERSION " '
  /^## / { inside = index($0, heading) == 1; next }
  inside' CHANGELOG.md > "$TMP/notes.md"
grep -q '[^[:space:]]' "$TMP/notes.md" || die "CHANGELOG.md has no notes for $VERSION"

# --- Tests and package ------------------------------------------------------
step "Building the package and running the unit tests"
mkdir "$TMP/build"
cp packaging/arch/PKGBUILD packaging/arch/*.install "$TMP/build"
cd "$TMP/build"
# The release commit is not on GitHub yet: build it from the clone.
sed -i "s|$GITHUB_SOURCE|git+file://$TMP/repo|" PKGBUILD
grep -qF "git+file://$TMP/repo" PKGBUILD || die "the source in the PKGBUILD is not $GITHUB_SOURCE"
# -d: nim may be installed without pacman.
PKGDEST=$TMP/build SRCDEST=$TMP/build BUILDDIR=$TMP/build makepkg -d --noconfirm > "$TMP/build.log" 2>&1 &
build=$!
(cd "$TMP/repo" && nimble test) > "$TMP/test.log" 2>&1 &
tests=$!
failed=0
wait $build || { tail -n 30 "$TMP/build.log"; echo "release: the package does not build"; failed=1; }
wait $tests || {
  grep -aE '(^|\) )Error: |\[Failed\]: ' "$TMP/test.log" || tail -n 30 "$TMP/test.log"
  echo "release: the unit tests failed (nimble test)"
  failed=1
}
[ $failed = 0 ] || exit 1

mkdir "$TMP/root"
for package in "$TMP"/build/*.pkg.tar*; do bsdtar -xf "$package" -C "$TMP/root"; done
nimdow=$TMP/root/usr/bin/nimdow-wl
"$nimdow" --version | tee "$TMP/version"
grep -qF "v$VERSION " "$TMP/version" || die "the program does not report v$VERSION"
"$nimdow" --check-config "$TMP/root/usr/share/nimdow-wl/config.default.toml"
"$nimdow" --check-config "$TMP/root/etc/xdg/nimdow-wl/config.toml"

# --- AUR commit -------------------------------------------------------------
PKGVER=$(sed -n 's/^pkgver=//p' PKGBUILD)
cd "$TMP/aur"
cp "$TMP"/repo/packaging/arch/{PKGBUILD,*.install} .
sed -i "s/^pkgver=.*/pkgver=$PKGVER/" PKGBUILD
makepkg --printsrcinfo > .SRCINFO
git add -A
if ! git diff --cached --quiet; then
  git commit -qm "Update to $PKGVER"
  step "AUR changes"
  git show --format='%h %s' HEAD
fi

# --- Publish ----------------------------------------------------------------
if [ $TAGGED = 0 ]; then
  step "Release notes"
  cat "$TMP/notes.md"
fi
if [ $DRY = 1 ]; then
  step "Dry run: nothing was published"
  exit
fi
echo
echo "The end-to-end tests are not part of this script (nimble e2e)."
if [ $TAGGED = 0 ]; then
  question="Publish $VERSION on GitHub and $PKGVER on the AUR?"
else
  question="$TAG is already tagged. Publish $PKGVER on the AUR?"
fi
read -r -p "$question [y/N] " answer || true
[[ ${answer:-} == [yY] ]] || die "nothing was published"

cd "$TMP/repo"
step "Pushing main and waiting for the CI"
git push -q origin main
git -C "$ROOT" pull -q --ff-only origin main
sha=$(git rev-parse HEAD)
run=""
for _ in {1..30}; do
  run=$(gh run list --workflow test.yml --commit "$sha" --limit 1 --json databaseId --jq '.[].databaseId')
  [ -z "$run" ] || break
  sleep 3
done
[ -n "$run" ] || die "no CI run for $sha: run this command again later"
gh run watch "$run" --exit-status --interval 10 > "$TMP/ci.log" 2>&1 ||
  die "the CI did not pass, so nothing more is published: gh run view $run --log-failed"

if [ $TAGGED = 0 ]; then
  step "Tagging $TAG"
  git tag -a "$TAG" -m "nimdow-wl $VERSION"
  git push -q origin "$TAG"
  git -C "$ROOT" fetch -q --tags origin
fi
if ! gh release view "$TAG" >/dev/null 2>&1; then
  step "Publishing the GitHub release"
  gh release create "$TAG" --verify-tag --title "nimdow-wl $VERSION" --notes-file "$TMP/notes.md"
fi

step "Pushing to the AUR"
git -C "$TMP/aur" push origin HEAD:master
echo "Done. It can take some minutes until paru and yay see $PKGVER."
