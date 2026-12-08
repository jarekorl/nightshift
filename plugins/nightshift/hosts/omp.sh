#!/usr/bin/env bash
# hosts/omp.sh — Oh My Pi (omp). What the shared hooks cannot know about this host: its wire format,
# its tool names, and the few behaviours only it has. hosts/README.md lists every field.
#
# omp runs no command hooks from a plugin's hooks.json. The plugin's extension module
# (omp/nightshift-most.ts, loaded through package.json `omp.extensions`) is the bridge: it turns
# omp's own events into hooks/run.sh omp <hook> calls with the payload below, and the replies back
# into omp's answers. The payload is the bridge's own, so the paths here are the bridge's contract.
# shellcheck disable=SC2034 # read by the shared hooks and hook-io.sh

NS_HOST=omp
# Where the host installs plugins, under the user's home. A copy installed there answers only this host.
NS_HOST_PLUGIN_DIR='.omp/plugins'
# omp installs from the Claude marketplace manifest, so the version lives in that manifest.
NS_HOST_MANIFEST_DIR='.claude-plugin'
NS_HOST_TITLE='Oh My Pi'
# What `ns hosts` runs. Version only — never a prompt. This CLI cannot say whether it is signed in,
# and its model list needs the network.
NS_HOST_BIN='omp'
NS_HOST_VERSION_ARGS='--version'
NS_HOST_AUTH_ARGS=''
NS_HOST_MODELS_ARGS=''
# omp names no project variable: the bridge sends the session's cwd. Nightshift sets this one for
# the processes it starts, and their hooks read it first.
NS_HOST_PROJECT_ENV='NIGHTSHIFT_PROJECT_DIR'
NS_HOST_DETECT_ENV='OMPCODE'
NS_HOST_INPUT_ENV=''
NS_HOST_TRANSCRIPT_ENV=''
NS_HOST_IN_SESSION='.session_id'
NS_HOST_IN_COMMAND='.tool_input.command'
NS_HOST_IN_CWD='.cwd'
NS_HOST_IN_FILEPATH='.tool_input.path'
NS_HOST_IN_TRANSCRIPT='.transcript_path'
NS_HOST_IN_TOOL='.tool_name'
NS_HOST_IN_PROMPT='.prompt'
NS_HOST_IN_STOP_STATUS='.status'
NS_HOST_IN_TOOL_INPUT='.tool_input'

NS_HOST_SHELL_TOOLS='bash'
NS_HOST_QUESTION_TOOLS='ask'
NS_HOST_BINDING_TOOLS='bash ask edit write ast_edit'
# Tools whose payload names the files they write. edit and ast_edit name them inside their own
# syntax; the bridge copies those names into tool_input.__ns_targets.
NS_HOST_WRITE_TOOLS='edit write ast_edit'

NS_HOST_DENY='{"decision":"deny","reason":@R@}'
# A stop the gate holds: the bridge answers omp's session_stop with a block, and omp re-enters the
# loop with the reason.
NS_HOST_BLOCK='{"decision":"block","reason":@R@}'
NS_HOST_RELEASE=''
NS_HOST_PROMPT_BLOCK=''
NS_HOST_CONTEXT='{"event":"@EVENT@","additionalContext":@R@}'
NS_HOST_CONTEXT_EVENTS='PostToolUse UserPromptSubmit SessionStart'

# The bridge sends clear for /clear and resume for a switch to another session; both are the
# owner's hand. A process shutdown is sent as other, and the watchman's ladder decides.
NS_HOST_OWNER_END_REASONS='clear resume'
NS_HOST_END_REASON_DEFAULT=unknown
# omp is the ancestor of every hook process the bridge starts, so its pid and start time identify
# the conversation that owns the shift.
NS_HOST_VOUCHES_ANCESTRY=1
# The bridge carries the session's running token counter on the payload, main agent and
# subagents together, counted from when the extension loaded.
NS_HOST_USAGE_SOURCE=payload
NS_HOST_USAGE_OVERLAP='Cache reads and cache writes are separate from the input figure; reasoning is inside output; subagent turns are included.'
NS_HOST_SCHEDULE_AGENT='omp -p'
# Said at Start when this host records no launch scope at all, so inheriting one can never succeed.
NS_HOST_UNRECORDED_SCOPE='omp records no launch scope, so under inherit-recorded-scope an unattended revival and a watchman clock-out are impossible.'
# What the watchman tells the owner when this host has been working and no Nightshift hook has run.
NS_HOST_HOOKS_TRUST='Install Nightshift with omp plugin install and restart omp, so its nightshift-most extension loads.'

# The owner interrupted the turn: release without reinjecting or clocking out.
host_stop_released() { # <stop-status>
  [ "${1:-}" = aborted ]
}

# The install omp records for Nightshift, from its installed_plugins.json: the last usable one.
host_current_install() { # <home>
  local last="" p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    ns_plugin_install_usable "$p" omp || continue
    last="$p"
  done <<EOF
$(ns_claude_plugin_installs "$1/$NS_HOST_PLUGIN_DIR/installed_plugins.json")
EOF
  [ -n "$last" ] || return 0
  ns_watchman_canon_dir "$last"
}

# Start's permission note.
host_check_permissions() {
  warn "permissions omp asks before tools its approval mode does not allow; a prompt mid-shift waits for the owner, and a headless revival (omp -p) answers none - set an approval mode that lets the shift's tools run"
}

# The pulse's usage reading, from the running counter the bridge puts on the payload. The first
# reading of a session is where its segment starts, so what the session spent before the shift
# does not count.
host_usage_read() { # <ns> <sid> <raw-payload>
  local ns="$1" sid="$2" reading
  ns_usage_mark_arm "$ns" || return 0
  reading="$(ns_usage_read_cursor "$3")" || return 0
  ns_usage_record "$ns" omp "$(printf '%s' "$reading" | cut -f3)" payload "omp:$sid" 0 \
    "$(printf '%s' "$reading" | cut -f1)" || return 0
}

# A helper or background worker's command line at <scope>, in NS_WORKER_ARGV, with the session id
# it is started under in NS_WORKER_SESSION. Optional model and effort become --model and --thinking.
# Status 1 for a scope this host cannot launch at, or for a model or effort that is not one word.
host_worker_command() { # <ns> <scope> <project> <prompt> [plan] [model] [effort]
  NS_WORKER_SESSION=""
  [ "$2" = host-default ] || return 1
  [ "${5:-}" = plan ] || NS_WORKER_SESSION="$(ns_new_uuid)"
  if [ -n "$NS_WORKER_SESSION" ]; then
    NS_WORKER_ARGV=(omp --session-id "$NS_WORKER_SESSION" -p "$4")
  else
    NS_WORKER_ARGV=(omp -p "$4")
  fi
  ns_worker_launch_choice omp "${6:-}" "${7:-}" || return 1
  ns_worker_choice_insert
}
