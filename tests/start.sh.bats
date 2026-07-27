#!/usr/bin/env bats

setup() {
  TEST_ROOT="${BATS_TEST_TMPDIR}/ado-agent"
  AGENT_ROOT="${TEST_ROOT}/agent"
  MOCK_BIN="${TEST_ROOT}/bin"
  LOG_FILE="${TEST_ROOT}/commands.log"
  mkdir -p "${AGENT_ROOT}" "${MOCK_BIN}"
  cp "${BATS_TEST_DIRNAME}/../scripts/az-entry.sh" "${AGENT_ROOT}/start.sh"
  chmod +x "${AGENT_ROOT}/start.sh"

  cat > "${MOCK_BIN}/az" <<'EOF'
#!/usr/bin/env bash
echo "az $*" >> "${TEST_LOG}"
if [[ "$1 $2" == "account get-access-token" ]]; then
  printf 'entra-token\n'
fi
EOF

cat > "${MOCK_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "${TEST_LOG}"
if [[ "$*" == *"packages/agent"* ]]; then
  printf '{"value":[{"downloadUrl":"https://example.test/agent.tar.gz"}]}'
elif [[ "$*" == *"-X DELETE"* ]]; then
  for ((index = 1; index <= $#; index++)); do
    if [[ "${!index}" == "-o" ]]; then
      next_index=$((index + 1))
      : > "${!next_index}"
      break
    fi
  done
  printf '200'
fi
EOF

  cat > "${MOCK_BIN}/jq" <<'EOF'
#!/usr/bin/env bash
echo "jq $*" >> "${TEST_LOG}"
printf 'https://example.test/agent.tar.gz\n'
EOF

  cat > "${MOCK_BIN}/tar" <<'EOF'
#!/usr/bin/env bash
echo "tar $*" >> "${TEST_LOG}"
cat > env.sh <<'ENV'
#!/usr/bin/env bash
ENV
cat > config.sh <<'CONFIG'
#!/usr/bin/env bash
echo "config $*" >> "${TEST_LOG}"
CONFIG
cat > run.sh <<'RUN'
#!/usr/bin/env bash
echo "run $*" >> "${TEST_LOG}"
exit "${RUN_EXIT_CODE:-0}"
RUN
chmod +x config.sh run.sh
EOF

  cat > "${MOCK_BIN}/uname" <<'EOF'
#!/usr/bin/env bash
printf 'x86_64\n'
EOF

  chmod +x "${MOCK_BIN}/az" "${MOCK_BIN}/curl" "${MOCK_BIN}/jq" "${MOCK_BIN}/tar" "${MOCK_BIN}/uname"
}

run_agent() {
  run env \
    PATH="${MOCK_BIN}:${PATH}" \
    TEST_LOG="${LOG_FILE}" \
    AZP_URL="https://dev.azure.com/example" \
    AZP_AGENT_NAME="hermetic-agent" \
    "$@" \
    bash -c "cd '${AGENT_ROOT}' && ./start.sh"
}

@test "PAT mode is the default and one-shot mode is the default" {
  run_agent AZP_TOKEN="pat-token"

  [ "$status" -eq 0 ]
  grep -F -- "config --unattended --agent hermetic-agent --url https://dev.azure.com/example --auth PAT --token pat-token --pool Default --work _work --replace --acceptTeeEula" "${LOG_FILE}"
  grep -Fx -- "run --once" "${LOG_FILE}"
  grep -F -- "config remove --unattended --auth PAT --token pat-token" "${LOG_FILE}"
  [ ! -e "${AGENT_ROOT}/.token" ]
}

@test "persistent mode does not pass --once" {
  run_agent AZP_TOKEN="pat-token" AZP_RUN_ONCE=false

  [ "$status" -eq 0 ]
  grep -Fx -- "run " "${LOG_FILE}"
}

@test "PAT mode reports a meaningful missing credential error" {
  run_agent

  [ "$status" -ne 0 ]
  [[ "$output" == *"pat authentication requires AZP_TOKEN or AZP_TOKEN_FILE"* ]]
}

@test "SPN mode exchanges credentials for an Azure DevOps token" {
  run_agent \
    AZP_AUTH_MODE=spn \
    AZP_CLIENTID=client-id \
    AZP_CLIENTSECRET=client-secret \
    AZP_TENANTID=tenant-id

  [ "$status" -eq 0 ]
  grep -F -- "az login --allow-no-subscriptions --service-principal --username client-id --password client-secret --tenant tenant-id" "${LOG_FILE}"
  grep -F -- "config --unattended --agent hermetic-agent --url https://dev.azure.com/example --auth PAT --token entra-token" "${LOG_FILE}"
}

@test "Azure Workload Identity exchanges the projected token for an Azure DevOps token" {
  federated_token_file="${TEST_ROOT}/federated-token"
  printf 'projected-token' > "${federated_token_file}"

  run_agent \
    AZP_AUTH_MODE=azure_workload \
    AZURE_FEDERATED_TOKEN_FILE="${federated_token_file}" \
    AZURE_CLIENT_ID=client-id \
    AZURE_TENANT_ID=tenant-id

  [ "$status" -eq 0 ]
  grep -F -- "az login --allow-no-subscriptions --service-principal --username client-id --tenant tenant-id --federated-token projected-token" "${LOG_FILE}"
  grep -F -- "config --unattended --agent hermetic-agent --url https://dev.azure.com/example --auth PAT --token entra-token" "${LOG_FILE}"
}

@test "unsupported authentication modes fail before network access" {
  run_agent AZP_AUTH_MODE=unknown

  [ "$status" -ne 0 ]
  [[ "$output" == *"unsupported AZP_AUTH_MODE=unknown"* ]]
  [ ! -e "${LOG_FILE}" ]
}

@test "SPN mode rejects an ambiguous pre-existing token file" {
  token_file="${TEST_ROOT}/unexpected-token"
  : > "${token_file}"

  run_agent \
    AZP_AUTH_MODE=spn \
    AZP_TOKEN_FILE="${token_file}" \
    AZP_CLIENTID=client-id \
    AZP_CLIENTSECRET=client-secret \
    AZP_TENANTID=tenant-id

  [ "$status" -ne 0 ]
  [[ "$output" == *"spn authentication does not accept AZP_TOKEN_FILE"* ]]
  [ ! -e "${LOG_FILE}" ]
}

@test "pod self-deletion requires both one-shot mode and the explicit opt-in" {
  token_file="${TEST_ROOT}/service-account-token"
  ca_file="${TEST_ROOT}/service-account-ca.crt"
  : > "${token_file}"
  : > "${ca_file}"

  run_agent \
    AZP_TOKEN=pat-token \
    AZP_RUN_ONCE=false \
    AZP_RECYCLE_POD_AFTER_RUN_ONCE=true \
    POD_NAME=agent-pod \
    POD_NAMESPACE=agents \
    KUBERNETES_SERVICE_HOST=kubernetes.example.test \
    AZP_KUBERNETES_SERVICE_ACCOUNT_TOKEN_FILE="${token_file}" \
    AZP_KUBERNETES_SERVICE_ACCOUNT_CA_FILE="${ca_file}"

  [ "$status" -eq 0 ]
  ! grep -q -- "-X DELETE" "${LOG_FILE}"
}

@test "one-shot self-deletion requests the current Kubernetes pod after cleanup" {
  token_file="${TEST_ROOT}/service-account-token"
  ca_file="${TEST_ROOT}/service-account-ca.crt"
  printf 'service-account-token' > "${token_file}"
  : > "${ca_file}"

  run_agent \
    AZP_TOKEN=pat-token \
    AZP_RUN_ONCE=true \
    AZP_RECYCLE_POD_AFTER_RUN_ONCE=true \
    POD_NAME=agent-pod \
    POD_NAMESPACE=agents \
    KUBERNETES_SERVICE_HOST=kubernetes.example.test \
    AZP_KUBERNETES_SERVICE_ACCOUNT_TOKEN_FILE="${token_file}" \
    AZP_KUBERNETES_SERVICE_ACCOUNT_CA_FILE="${ca_file}"

  [ "$status" -eq 0 ]
  grep -F -- "-X DELETE https://kubernetes.example.test:443/api/v1/namespaces/agents/pods/agent-pod" "${LOG_FILE}"
}
