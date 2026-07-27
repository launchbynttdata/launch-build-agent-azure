#!/usr/bin/env bash
set -euo pipefail

# https://learn.microsoft.com/en-us/rest/api/azure/devops/tokens/?view=azure-devops-rest-7.1&tabs=powershell#personal-access-tokens-pats
readonly AZP_TOKEN_RESOURCE_DEFAULT="499b84ac-1321-427f-aa17-267ca6975798" #  Well-known resource identifier for Azure DevOps personal access tokens.

print_header() {
  local lightcyan="\033[1;36m"
  local nocolor="\033[0m"
  echo -e "\n${lightcyan}$1${nocolor}\n"
}

fail() {
  echo "error: $*" >&2
  exit 1
}

require_environment() {
  local variable_name="$1"
  [[ -n "${!variable_name:-}" ]] || fail "${AZP_AUTH_MODE} authentication requires ${variable_name}"
}

run_azure_agent_command() {
  set +u
  "$@"
  local status=$?
  set -u
  return "${status}"
}

source_azure_agent_env() {
  set +u
  # shellcheck source=/dev/null
  source ./env.sh
  local status=$?
  set -u
  return "${status}"
}

request_entra_token() {
  local tenant_id="$1"
  local client_id="$2"
  shift 2

  local response
  if ! response="$(curl --fail-with-body --silent --show-error \
    --request POST "https://login.microsoftonline.com/${tenant_id}/oauth2/v2.0/token" \
    --header "Content-Type: application/x-www-form-urlencoded" \
    --data-urlencode "client_id=${client_id}" \
    --data-urlencode "scope=${AZP_TOKEN_RESOURCE%/}/.default" \
    --data-urlencode "grant_type=client_credentials" \
    "$@")"; then
    echo "error: failed to acquire an Azure DevOps token from Microsoft Entra" >&2
    return 1
  fi

  if ! jq -er '.access_token' <<<"${response}"; then
    echo "error: Microsoft Entra did not return an access token for Azure DevOps" >&2
    return 1
  fi
}

cleanup() {
  if [[ "${AZP_AGENT_REGISTERED}" != "true" ]]; then
    if [[ "${AZP_TOKEN_FILE_CREATED}" == "true" ]]; then
      rm -f "${AZP_TOKEN_FILE}"
    fi
    return 0
  fi

  print_header "Cleanup. Removing Azure Pipelines agent..."

  local cleanup_timeout_seconds="${AZP_CLEANUP_TIMEOUT_SECONDS:-300}"
  local cleanup_deadline=$((SECONDS + cleanup_timeout_seconds))

  while true; do
    if run_azure_agent_command ./config.sh remove --unattended --auth "PAT" --token "$(<"${AZP_TOKEN_FILE}")"; then
      print_header "Cleanup complete. Azure Pipelines agent removed."
      if [[ "${AZP_TOKEN_FILE_CREATED}" == "true" ]]; then
        rm -f "${AZP_TOKEN_FILE}"
      fi
      return 0
    fi

    if [[ "${SECONDS}" -ge "${cleanup_deadline}" ]]; then
      echo "error: timed out removing Azure Pipelines agent after ${cleanup_timeout_seconds} seconds" >&2
      if [[ "${AZP_TOKEN_FILE_CREATED}" == "true" ]]; then
        rm -f "${AZP_TOKEN_FILE}"
      fi
      return 1
    fi

    echo "Retrying in 30 seconds..."
    sleep 30
  done

}

delete_own_pod() {
  if [[ "${AZP_RUN_ONCE:-true}" != "true" || "${AZP_RECYCLE_POD_AFTER_RUN_ONCE:-false}" != "true" ]]; then
    return 0
  fi

  [[ -n "${POD_NAME:-}" ]] || fail "pod self-deletion requires POD_NAME"
  [[ -n "${POD_NAMESPACE:-}" ]] || fail "pod self-deletion requires POD_NAMESPACE"
  [[ -n "${KUBERNETES_SERVICE_HOST:-}" ]] || fail "pod self-deletion requires Kubernetes service environment variables"

  local token_file="${AZP_KUBERNETES_SERVICE_ACCOUNT_TOKEN_FILE:-/var/run/secrets/kubernetes.io/serviceaccount/token}"
  local ca_file="${AZP_KUBERNETES_SERVICE_ACCOUNT_CA_FILE:-/var/run/secrets/kubernetes.io/serviceaccount/ca.crt}"
  [[ -r "${token_file}" ]] || fail "pod self-deletion cannot read service-account token at ${token_file}"
  [[ -r "${ca_file}" ]] || fail "pod self-deletion cannot read service-account CA certificate at ${ca_file}"

  print_header "Recycling pod after one completed agent run..."

  local response_file="${AZP_SELF_DELETE_RESPONSE_FILE:-/tmp/delete-pod-response.json}"
  local api="https://${KUBERNETES_SERVICE_HOST}:${KUBERNETES_SERVICE_PORT_HTTPS:-443}/api/v1/namespaces/${POD_NAMESPACE}/pods/${POD_NAME}"
  local http_code
  http_code="$(curl -sS -o "${response_file}" -w "%{http_code}" \
    --cacert "${ca_file}" \
    -H "Authorization: Bearer $(<"${token_file}")" \
    -X DELETE \
    "${api}")"

  case "${http_code}" in
    200|202)
      print_header "Pod self-deletion requested for ${POD_NAMESPACE}/${POD_NAME}."
      ;;
    *)
      echo "error: pod self-deletion for ${POD_NAMESPACE}/${POD_NAME} returned HTTP ${http_code}" >&2
      if [[ -s "${response_file}" ]]; then
        cat "${response_file}" >&2
      fi
      return 1
      ;;
  esac
}

cleanup_and_exit() {
  local exit_code="$1"
  trap - EXIT INT TERM
  cleanup || true
  exit "${exit_code}"
}

configure_url() {
  if [[ -n "${AZP_URL:-}" ]]; then
    return 0
  fi

  [[ -n "${AZP_ORG:-}" ]] || fail "missing AZP_URL; set AZP_URL or AZP_ORG"
  AZP_URL="https://dev.azure.com/${AZP_ORG}"
  export AZP_URL
}

configure_authentication() {
  case "${AZP_AUTH_MODE}" in
    pat)
      [[ -n "${AZP_TOKEN_FILE:-}" || -n "${AZP_TOKEN:-}" ]] || fail "pat authentication requires AZP_TOKEN or AZP_TOKEN_FILE"
      ;;
    spn)
      [[ -z "${AZP_TOKEN_FILE:-}" ]] || fail "spn authentication does not accept AZP_TOKEN_FILE; it acquires its own Azure DevOps token"
      require_environment AZP_CLIENTID
      require_environment AZP_CLIENTSECRET
      require_environment AZP_TENANTID
      print_header "Using service principal credentials for Azure DevOps"
      AZP_TOKEN="$(printf '%s' "${AZP_CLIENTSECRET}" | request_entra_token "${AZP_TENANTID}" "${AZP_CLIENTID}" \
        --data-urlencode "client_secret@-")"
      ;;
    azure_workload)
      [[ -z "${AZP_TOKEN_FILE:-}" ]] || fail "azure_workload authentication does not accept AZP_TOKEN_FILE; it acquires its own Azure DevOps token"
      require_environment AZURE_FEDERATED_TOKEN_FILE
      require_environment AZURE_CLIENT_ID
      require_environment AZURE_TENANT_ID
      [[ -r "${AZURE_FEDERATED_TOKEN_FILE}" ]] || fail "azure_workload authentication cannot read AZURE_FEDERATED_TOKEN_FILE=${AZURE_FEDERATED_TOKEN_FILE}"
      print_header "Using Azure Workload Identity credentials for Azure DevOps"
      AZP_TOKEN="$(request_entra_token "${AZURE_TENANT_ID}" "${AZURE_CLIENT_ID}" \
        --data-urlencode "client_assertion_type=urn:ietf:params:oauth:client-assertion-type:jwt-bearer" \
        --data-urlencode "client_assertion=$(<"${AZURE_FEDERATED_TOKEN_FILE}")")"
      ;;
    *)
      fail "unsupported AZP_AUTH_MODE=${AZP_AUTH_MODE}; expected pat, spn, or azure_workload"
      ;;
  esac
}

configure_token_file() {
  AZP_TOKEN_FILE_CREATED=false

  if [[ -n "${AZP_TOKEN_FILE:-}" ]]; then
    [[ -r "${AZP_TOKEN_FILE}" ]] || fail "cannot read AZP_TOKEN_FILE=${AZP_TOKEN_FILE}"
    return 0
  fi

  [[ -n "${AZP_TOKEN:-}" ]] || fail "${AZP_AUTH_MODE} authentication did not produce an Azure DevOps token"
  AZP_TOKEN_FILE="${PWD}/.token"
  ( umask 077; printf '%s' "${AZP_TOKEN}" > "${AZP_TOKEN_FILE}" )
  AZP_TOKEN_FILE_CREATED=true
}

configure_agent_architecture() {
  case "$(uname -m)" in
    x86_64) AZP_AGENT_ARCH="linux-x64" ;;
    aarch64) AZP_AGENT_ARCH="linux-arm64" ;;
    armv7l|armv6l) AZP_AGENT_ARCH="linux-arm" ;;
    *) fail "unsupported agent architecture: $(uname -m)" ;;
  esac
}

AZP_AUTH_MODE="${AZP_AUTH_MODE:-pat}"
AZP_TOKEN_RESOURCE="${AZP_TOKEN_RESOURCE:-${AZP_TOKEN_RESOURCE_DEFAULT}}"
AZP_TOKEN_FILE_CREATED=false
AZP_AGENT_REGISTERED=false

configure_url
configure_authentication
configure_token_file
unset AZP_TOKEN AZP_CLIENTSECRET

if [[ -n "${AZP_WORK:-}" ]]; then
  mkdir -p "${AZP_WORK}"
fi

configure_agent_architecture

# Keep credentials out of the agent process environment after registration.
export VSO_AGENT_IGNORE="AZP_TOKEN,AZP_TOKEN_FILE,AZP_CLIENTSECRET,AZURE_FEDERATED_TOKEN_FILE"

print_header "1. Determining matching Azure Pipelines agent..."
AZP_AGENT_PACKAGES="$(curl -fsSL \
  -u "user:$(<"${AZP_TOKEN_FILE}")" \
  -H "Accept: application/json" \
  "${AZP_URL}/_apis/distributedtask/packages/agent?platform=${AZP_AGENT_ARCH}&top=1")"
AZP_AGENT_PACKAGE_URL="$(jq -r '.value[0].downloadUrl // empty' <<<"${AZP_AGENT_PACKAGES}")"
[[ -n "${AZP_AGENT_PACKAGE_URL}" ]] || fail "could not determine a matching Azure Pipelines agent; check AZP_URL and the configured credentials"

print_header "2. Downloading and extracting Azure Pipelines agent..."
curl -fsSL "${AZP_AGENT_PACKAGE_URL}" | tar -xz
source_azure_agent_env

trap 'cleanup_and_exit $?' EXIT
trap 'cleanup_and_exit 130' INT
trap 'cleanup_and_exit 143' TERM

print_header "3. Configuring Azure Pipelines agent..."
run_azure_agent_command ./config.sh --unattended \
  --agent "${AZP_AGENT_NAME:-$(hostname)}" \
  --url "${AZP_URL}" \
  --auth "PAT" \
  --token "$(<"${AZP_TOKEN_FILE}")" \
  --pool "${AZP_POOL:-Default}" \
  --work "${AZP_WORK:-_work}" \
  --replace \
  --acceptTeeEula
AZP_AGENT_REGISTERED=true

if [[ "${AZP_PLACEHOLDER_AGENT:-false}" == "true" ]]; then
  print_header "Azure Pipelines placeholder agent ${AZP_AGENT_NAME:-$(hostname)} registered. Exiting without unregistering."
  trap - EXIT INT TERM
  if [[ "${AZP_TOKEN_FILE_CREATED}" == "true" ]]; then
    rm -f "${AZP_TOKEN_FILE}"
  fi
  exit 0
fi

print_header "4. Running Azure Pipelines agent..."
chmod +x ./run.sh

run_args=("$@")
if [[ "${AZP_RUN_ONCE:-true}" == "true" ]]; then
  run_args+=(--once)
fi

set +u
./run.sh "${run_args[@]}" &
agent_pid=$!
set -u

if wait "${agent_pid}"; then
  agent_exit=0
else
  agent_exit=$?
fi

if [[ "${AZP_RUN_ONCE:-true}" == "true" ]]; then
  trap - EXIT INT TERM
  if cleanup; then
    delete_own_pod
  else
    echo "error: agent cleanup failed; pod self-deletion was not requested" >&2
    exit 1
  fi
fi

exit "${agent_exit}"
