#!/usr/bin/env bats

load helpers

ROOT="$BATS_TEST_DIRNAME/.."
PLUGIN="$ROOT/plugins/nightshift"

@test "omp loads the bridge from the plugin's package.json at the release version" {
  version="$(jq -er '.version' "$PLUGIN/.claude-plugin/plugin.json")"
  jq -e --arg version "$version" '.name == "nightshift" and .version == $version' "$PLUGIN/package.json"
  ext="$(jq -er '.omp.extensions[0]' "$PLUGIN/package.json")"
  [ -f "$PLUGIN/$ext" ]
  jq -e '.packages["."]."extra-files" | any(.path == "plugins/nightshift/package.json" and .jsonpath == "$.version")' "$ROOT/release-please-config.json"
}

@test "the bridge names every hook it runs, and each exists" {
  for hook in hardhat pulse clock-out-gate prompt-submit session-start session-end; do
    grep -F "\"$hook\"" "$PLUGIN/omp/nightshift-most.ts" >/dev/null
    [ -f "$PLUGIN/hooks/$hook.sh" ]
  done
}

@test "an omp install is fenced from other hosts" {
  # shellcheck source=/dev/null
  . "$PLUGIN/lib/lib.sh"
  installed="$HOME/.omp/plugins/cache/plugins/nightshift___nightshift___1.0.0"
  [ "$(ns_installing_host "$installed")" = omp ]
  ns_copy_serves_host "$installed" omp
  if ns_copy_serves_host "$installed" claude; then
    return 1
  fi
  run env NIGHTSHIFT_HOST=omp "$PLUGIN/runtime/ns" help
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -F 'host omp'
}

# omp_hook <hook> <payload-json> — one hook run the way the bridge runs it.
omp_hook() {
  printf '%s' "$2" | NIGHTSHIFT_HOST=omp bash "$PLUGIN/hooks/run.sh" omp "$1"
}

# omp_payload <project> <event> [extra-jq-object] — a bridge payload from session omp-1.
omp_payload() {
  jq -nc --arg p "$1" --arg e "$2" --argjson x "${3:-{\}}" \
    '{hook_event_name:$e,session_id:"omp-1",transcript_path:"",cwd:$p} + $x'
}

@test "an omp question during a shift is denied with the park message" {
  p="$(new_project omp-question)"
  punch_open "$p"
  bind_session "$p" omp-1 omp
  out="$(omp_hook hardhat "$(omp_payload "$p" PreToolUse '{"tool_name":"ask","tool_input":{"questions":[]}}')")"
  printf '%s' "$out" | jq -e '.decision == "deny" and (.reason | test("park"))' >/dev/null
}

@test "an omp shell command is read from tool_input.command" {
  p="$(new_project omp-command)"
  punch_open "$p"
  bind_session "$p" omp-1 omp
  payload="$(omp_payload "$p" PreToolUse '{"tool_name":"bash","tool_input":{"command":"git push origin main"}}')"
  out="$(printf '%s' "$payload" | NIGHTSHIFT_FORBIDDEN_COMMANDS='git push' bash "$PLUGIN/hooks/run.sh" omp hardhat)"
  printf '%s' "$out" | jq -e '.decision == "deny"' >/dev/null
  out="$(printf '%s' "$payload" | bash "$PLUGIN/hooks/run.sh" omp hardhat)"
  [ -z "$out" ]
}

@test "the omp gate blocks an open shift's stop and lets a finished one stop" {
  p="$(new_project omp-gate)"
  punch_open "$p"
  bind_session "$p" omp-1 omp
  out="$(omp_hook clock-out-gate "$(omp_payload "$p" Stop '{"status":"stop","stop_hook_active":false}')")"
  printf '%s' "$out" | jq -e '.decision == "block" and (.reason | length > 0)' >/dev/null
  punch_done "$p"
  out="$(omp_hook clock-out-gate "$(omp_payload "$p" Stop '{"status":"stop","stop_hook_active":false}')")"
  if printf '%s' "$out" | grep -q '"block"'; then
    printf '%s\n' "$out"
    return 1
  fi
}

@test "an aborted omp turn is the owner's interrupt, never blocked" {
  p="$(new_project omp-abort)"
  punch_open "$p"
  bind_session "$p" omp-1 omp
  out="$(omp_hook clock-out-gate "$(omp_payload "$p" Stop '{"status":"aborted","stop_hook_active":false}')")"
  if printf '%s' "$out" | grep -q '"block"'; then
    printf '%s\n' "$out"
    return 1
  fi
}

@test "the binding probe binds an omp session to an armed shift" {
  p="$(new_project omp-probe)"
  punch_open "$p"
  out="$(omp_hook hardhat "$(omp_payload "$p" PreToolUse '{"tool_name":"bash","tool_input":{"command":": nightshift-binding-probe"}}')")"
  [ -z "$out" ]
  [ "$(sed -n 1p "$p/.nightshift/.shift-session")" = omp-1 ]
  [ "$(sed -n 5p "$p/.nightshift/.shift-session")" = omp ]
}

@test "omp's token figures at the head of the payload reach the shift's usage" {
  p="$(new_project omp-usage)"
  punch_open "$p"
  bind_session "$p" omp-1 omp
  usage='{"model":"anthropic/claude-x","input_tokens":1200,"output_tokens":300,"cache_read_tokens":5000,"cache_write_tokens":40}'
  payload="$(jq -nc --argjson u "$usage" --arg p "$p" \
    '$u + {hook_event_name:"PostToolUse",session_id:"omp-1",transcript_path:"",cwd:$p,tool_name:"bash",tool_input:{command:"true"}}')"
  omp_hook pulse "$payload" >/dev/null
  grep -rqs 'omp:omp-1' "$p/.nightshift" || { find "$p/.nightshift" -type f | head -30; return 1; }
}
