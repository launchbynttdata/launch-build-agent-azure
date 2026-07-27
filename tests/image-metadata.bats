#!/usr/bin/env bats

setup() {
  OUTPUT_FILE="${BATS_TEST_TMPDIR}/github-output"
  SCRIPT="${BATS_TEST_DIRNAME}/../scripts/image-metadata.sh"
}

run_metadata() {
  run env \
    IMAGE_NAME="ghcr.io/launchbynttdata/launch-build-agent-azure" \
    RELEASE_TAG="$1" \
    RELEASE_IS_PRERELEASE="$2" \
    GIT_SHA="abcdef1234567890abcdef1234567890abcdef12" \
    GITHUB_OUTPUT="${OUTPUT_FILE}" \
    bash "${SCRIPT}"
}

@test "stable releases receive version, semver aliases, latest, and revision tags" {
  run_metadata "2.4.6" false

  [ "$status" -eq 0 ]
  grep -Fx -- "version=2.4.6" "${OUTPUT_FILE}"
  grep -Fx -- "revision=abcdef1234567890abcdef1234567890abcdef12" "${OUTPUT_FILE}"
  grep -Fx -- "prerelease=false" "${OUTPUT_FILE}"
  grep -Fx -- "ghcr.io/launchbynttdata/launch-build-agent-azure:2.4.6" "${OUTPUT_FILE}"
  grep -Fx -- "ghcr.io/launchbynttdata/launch-build-agent-azure:sha-abcdef123456" "${OUTPUT_FILE}"
  grep -Fx -- "ghcr.io/launchbynttdata/launch-build-agent-azure:2.4" "${OUTPUT_FILE}"
  grep -Fx -- "ghcr.io/launchbynttdata/launch-build-agent-azure:2" "${OUTPUT_FILE}"
  grep -Fx -- "ghcr.io/launchbynttdata/launch-build-agent-azure:latest" "${OUTPUT_FILE}"
}

@test "release candidates receive only immutable version and revision tags" {
  run_metadata "2.4.6-rc.1" true

  [ "$status" -eq 0 ]
  grep -Fx -- "prerelease=true" "${OUTPUT_FILE}"
  grep -Fx -- "ghcr.io/launchbynttdata/launch-build-agent-azure:2.4.6-rc.1" "${OUTPUT_FILE}"
  grep -Fx -- "ghcr.io/launchbynttdata/launch-build-agent-azure:sha-abcdef123456" "${OUTPUT_FILE}"
  ! grep -q -- ':latest$' "${OUTPUT_FILE}"
  ! grep -q -- ':2\.4$' "${OUTPUT_FILE}"
  ! grep -q -- ':2$' "${OUTPUT_FILE}"
}

@test "release candidate tags must be marked as prereleases" {
  run_metadata "2.4.6-rc.1" false

  [ "$status" -ne 0 ]
  [[ "$output" == *"does not match release tag 2.4.6-rc.1"* ]]
}

@test "release tags must be valid Docker-compatible SemVer" {
  run_metadata "v2.4.6" false

  [ "$status" -ne 0 ]
  [[ "$output" == *"RELEASE_TAG must be MAJOR.MINOR.PATCH"* ]]
}
