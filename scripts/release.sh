#!/bin/sh
# Cut a bloodguard release: bump the version, commit, tag and push.
# Pushing the vX.Y.Z tag triggers .github/workflows/release.yml, which
# builds the release tarball, generates notes with git-cliff and publishes
# the GitHub release.
#
#   sh scripts/release.sh [patch|minor|major|current]     (default: patch)
#
# `current` tags the version already in package.blood without bumping —
# used for the first release (0.1.0 is the initial version).
#
# The version lives in package.blood and in the `-v` output in main.blood.
set -eu
cd "$(dirname "$0")/.."

BUMP="${1:-patch}"
case "$BUMP" in
  patch|minor|major|current) ;;
  *) echo "usage: sh scripts/release.sh [patch|minor|major|current]" >&2; exit 1 ;;
esac

if [ -n "$(git status --porcelain)" ]; then
  echo "Release aborted: git working tree must be clean before releasing." >&2
  exit 1
fi

if ! git remote get-url origin >/dev/null 2>&1; then
  echo "Release aborted: no git remote 'origin' configured." >&2
  exit 1
fi

CUR="$(sed -n 's/.*version: "\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)".*/\1/p' package.blood | head -1)"
if [ -z "$CUR" ]; then
  echo "Release aborted: could not read version from package.blood." >&2
  exit 1
fi

if [ "$BUMP" = "current" ]; then
  NEW="$CUR"
else
  major="${CUR%%.*}"
  rest="${CUR#*.}"
  minor="${rest%%.*}"
  patch="${rest#*.}"
  case "$BUMP" in
    major) major=$((major + 1)); minor=0; patch=0 ;;
    minor) minor=$((minor + 1)); patch=0 ;;
    patch) patch=$((patch + 1)) ;;
  esac
  NEW="$major.$minor.$patch"
fi
TAG="v$NEW"

if [ -n "$(git tag --list "$TAG")" ]; then
  echo "Release aborted: tag $TAG already exists." >&2
  exit 1
fi

if [ "$BUMP" = "current" ]; then
  echo "tagging current version $TAG"
  git push
  git tag "$TAG"
  git push origin "$TAG"
  echo "pushed $TAG — the Release workflow will build artifacts, generate the changelog and publish the GitHub release."
  exit 0
fi

echo "releasing $TAG (was $CUR)"

sed "s/version: \"$CUR\"/version: \"$NEW\"/" package.blood > package.blood.tmp
mv package.blood.tmp package.blood
sed "s/bloodguard $CUR/bloodguard $NEW/" main.blood > main.blood.tmp
mv main.blood.tmp main.blood

grep -q "version: \"$NEW\"" package.blood || { echo "Release aborted: version bump failed in package.blood." >&2; exit 1; }
grep -q "bloodguard $NEW" main.blood || { echo "Release aborted: version bump failed in main.blood." >&2; exit 1; }

git add package.blood main.blood
git commit -m "chore(release): $TAG"
git push
git tag "$TAG"
git push origin "$TAG"
echo "pushed $TAG — the Release workflow will build artifacts, generate the changelog and publish the GitHub release."
