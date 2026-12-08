# Start on Oh My Pi

Arm the omp watchman. Record the omp session id in `.shift-session` (host line `omp`). Revival
resumes it with `omp --resume <id> -p`, and the fallback is a fresh `omp -p` whose handover is the
punch list. omp loads Nightshift's skills from the plugin, so the typed commands are
`/skill:start` and `/skill:plan-exit`; the bridge passes them to the hooks as `/nightshift:start` and
`/nightshift:plan-exit`.

omp runs no hook commands from `hooks.json`. The plugin's `omp/nightshift-most.ts` extension runs the
same hooks instead: the hardhat before each tool (`ask` included, which reads its own `toolDeny`
entry), the pulse after it, the clock-out gate when the agent stops, and prompt-submit on each typed
prompt. A pulse notice arrives with the tool's result; a notice from a typed prompt, a compaction or a
resume arrives as a hidden message before the next turn. Subagents report under the main session,
and their tokens count in its usage. An install loads the extension only after omp restarts.

A headless revival answers no permission prompt. Allow the tools the shift needs in omp's own
approval settings before the night; Nightshift never adds a bypass flag. OMP is supported on Linux
and macOS; the Windows scripts do not launch it.
