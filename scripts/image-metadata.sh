#!/usr/bin/env bash

set -euo pipefail

: "${IMAGE_NAME:?IMAGE_NAME is required}"
: "${RELEASE_TAG:?RELEASE_TAG is required}"
: "${RELEASE_IS_PRERELEASE:?RELEASE_IS_PRERELEASE is required}"
: "${GIT_SHA:?GIT_SHA is required}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

# Docker image tags cannot include SemVer build metadata (+metadata), so
# releases use MAJOR.MINOR.PATCH with an optional prerelease suffix.
semver_regex='^([0]|[1-9][0-9]*)\.([0]|[1-9][0-9]*)\.([0]|[1-9][0-9]*)(-([0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*))?$'
if [[ ! "${RELEASE_TAG}" =~ ${semver_regex} ]]; then
  echo "RELEASE_TAG must be MAJOR.MINOR.PATCH with an optional prerelease suffix; got ${RELEASE_TAG}" >&2
  exit 1
fi

if [[ "${RELEASE_IS_PRERELEASE}" != "true" && "${RELEASE_IS_PRERELEASE}" != "false" ]]; then
  echo "RELEASE_IS_PRERELEASE must be true or false" >&2
  exit 1
fi

major="${BASH_REMATCH[1]}"
minor="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"
is_prerelease=false
if [[ "${RELEASE_TAG}" == *-* ]]; then
  is_prerelease=true
fi

if [[ "${is_prerelease}" != "${RELEASE_IS_PRERELEASE}" ]]; then
  echo "RELEASE_IS_PRERELEASE=${RELEASE_IS_PRERELEASE} does not match release tag ${RELEASE_TAG}" >&2
  exit 1
fi

short_sha="${GIT_SHA:0:12}"
image_tags="${IMAGE_NAME}:${RELEASE_TAG}"$'\n'"${IMAGE_NAME}:sha-${short_sha}"
if [[ "${is_prerelease}" == false ]]; then
  image_tags+=$'\n'"${IMAGE_NAME}:${minor}"
  image_tags+=$'\n'"${IMAGE_NAME}:${major}"
  image_tags+=$'\n'"${IMAGE_NAME}:latest"
fi

{
  echo "version=${RELEASE_TAG}"
  echo "revision=${GIT_SHA}"
  echo "prerelease=${is_prerelease}"
  echo "image_tags<<EOF"
  echo "${image_tags}"
  echo "EOF"
} >> "${GITHUB_OUTPUT}"
