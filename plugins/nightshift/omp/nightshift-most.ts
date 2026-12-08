// nightshift-most.ts — Nightshift's bridge into Oh My Pi (omp).
//
// omp runs no command hooks from a plugin's hooks.json, so this extension does what a host's hook
// manifest does elsewhere: on each omp event it runs `hooks/run.sh omp <hook>` with one JSON payload
// on stdin, and turns the hook's one-line reply into omp's answer. hosts/omp.sh reads the payload
// and writes the replies; the two files are one contract.
//
//   tool_call        → hardhat         deny  → { block: true, reason }
//   tool_result      → pulse           context → additionalContext on that result
//   session_stop     → clock-out-gate  block → { decision: "block", reason }
//   input            → prompt-submit   context → the next prompt's custom message
//   session_compact  → session-start (source compact), context queued
//   session_start    → session-start (source resume) for a session that already has history
//   session_clear / session_before_switch / session_shutdown → session-end (clear / resume / other)
//
// The hooks stay idle until a workspace above the cwd holds .nightshift or .nightshift-link, so the
// bridge spawns nothing for a project that never ran a shift.
import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";
import { existsSync } from "node:fs";
import * as path from "node:path";

const ROOT = path.resolve(import.meta.dir, "..");
const RUN = path.join(ROOT, "hooks", "run.sh");
// omp gives a handler 30 s and blocks the tool when tool_call runs out (fail-closed). A hook that
// is still running at 25 s is dropped, so its tool runs as on a host whose hook timed out.
const HOOK_TIMEOUT_MS = 25_000;

type Reply = { decision?: string; reason?: string; event?: string; additionalContext?: string };
// What the bridge reads from omp's handler context.
interface HookCtx {
	cwd: string;
	agent?: { kind: string };
	sessionManager: { getSessionId(): string; getSessionFile(): string | undefined; getBranch?(): unknown[] };
}

// The main session's identity. Handlers also fire in subagent sessions; their calls belong to the
// shift of the session that spawned them, so every payload names the main one. omp shares module
// state between a session and its subagents, which is why this lives here and not in the factory.
let main: { id: string; file: string; cwd: string } | undefined;
// The running token counter of this process: main agent and subagents together.
const usage = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, model: "" };
// Context waiting for the next point where omp lets an extension hand the model a message.
const pending: string[] = [];

function shiftNearby(cwd: string): boolean {
	if (process.env.NIGHTSHIFT_REVIVAL === "1") return true;
	let dir = path.resolve(cwd);
	for (;;) {
		if (existsSync(path.join(dir, ".nightshift")) || existsSync(path.join(dir, ".nightshift-link"))) return true;
		const up = path.dirname(dir);
		if (up === dir) return false;
		dir = up;
	}
}

async function runHook(hook: string, cwd: string, payload: Record<string, unknown>): Promise<Reply | undefined> {
	if (!shiftNearby(cwd)) return undefined;
	let out: string;
	try {
		const proc = Bun.spawn(["bash", RUN, "omp", hook], {
			cwd,
			env: { ...process.env, NIGHTSHIFT_HOST: "omp" },
			stdin: new Blob([JSON.stringify(payload)]),
			stdout: "pipe",
			stderr: "ignore",
		});
		// A hook can leave a detached child holding stdout open, so the reply is what arrived by the
		// time the hook itself exited, not what arrives by end of stream.
		const chunks: string[] = [];
		const decoder = new TextDecoder();
		const reading = (async () => {
			for await (const chunk of proc.stdout) chunks.push(decoder.decode(chunk, { stream: true }));
		})();
		const exited = await Promise.race([proc.exited, Bun.sleep(HOOK_TIMEOUT_MS).then(() => null)]);
		if (exited === null) proc.kill(9);
		await Promise.race([reading, Bun.sleep(300)]);
		out = chunks.join("");
	} catch {
		return undefined;
	}
	const lines = out.split("\n").map(l => l.trim()).filter(Boolean);
	for (const line of lines.reverse()) {
		try {
			const parsed: unknown = JSON.parse(line);
			if (parsed && typeof parsed === "object") return parsed as Reply;
		} catch {}
	}
	return undefined;
}

function base(ctx: HookCtx, event: string): Record<string, unknown> {
	const own = { id: ctx.sessionManager.getSessionId(), file: ctx.sessionManager.getSessionFile() ?? "" };
	const who = ctx.agent?.kind === "sub" && main ? main : own;
	return {
		hook_event_name: event,
		session_id: who.id,
		transcript_path: who.file,
		cwd: ctx.cwd,
	};
}

// Files edit and ast_edit write are named inside their own syntax. A copy of the input carries them
// under __ns_targets, where the hardhat's target scan finds them; omp's own input is untouched.
function toolInput(toolName: string, input: Record<string, unknown>): Record<string, unknown> {
	const targets: { path: string }[] = [];
	if (toolName === "edit" && typeof input.input === "string") {
		for (const m of input.input.matchAll(/^\[([^\]\n]+)#[0-9A-Fa-f]{4}\]/gm)) targets.push({ path: m[1] });
		for (const m of input.input.matchAll(/^MV\s+("?)(.+?)\1\s*$/gm)) targets.push({ path: m[2] });
	}
	if (toolName === "ast_edit" && Array.isArray(input.paths)) {
		for (const p of input.paths) if (typeof p === "string") targets.push({ path: p });
	}
	return targets.length > 0 ? { ...input, __ns_targets: targets } : input;
}

// The token figures lead the payload, so the hook's reader meets them before anything a tool's
// input might contain.
function withUsage(payload: Record<string, unknown>): Record<string, unknown> {
	if (usage.input === 0 && usage.output === 0) return payload;
	return {
		model: usage.model,
		input_tokens: usage.input,
		output_tokens: usage.output,
		cache_read_tokens: usage.cacheRead,
		cache_write_tokens: usage.cacheWrite,
		...payload,
	};
}

function takePending(): string | undefined {
	if (pending.length === 0) return undefined;
	return pending.splice(0).join("\n\n");
}

// Skills load as /skill:<name> in omp; the hooks know the typed commands by Nightshift's own names.
function promptForHooks(text: string): string {
	return text.replace(/^\s*\/skill:(start|plan-exit)\b/, "/nightshift:$1");
}

export default function nightshiftMost(pi: ExtensionAPI) {
	pi.on("session_start", async (_event, ctx) => {
		if (ctx.agent?.kind === "sub") return;
		main = {
			id: ctx.sessionManager.getSessionId(),
			file: ctx.sessionManager.getSessionFile() ?? "",
			cwd: ctx.cwd,
		};
		const history = ctx.sessionManager.getBranch?.() ?? [];
		if (history.length === 0) return;
		const r = await runHook("session-start", ctx.cwd, { ...base(ctx, "SessionStart"), source: "resume" });
		if (r?.additionalContext) pending.push(r.additionalContext);
	});

	pi.on("session_compact", async (_event, ctx) => {
		if (ctx.agent?.kind === "sub") return;
		const r = await runHook("session-start", ctx.cwd, { ...base(ctx, "SessionStart"), source: "compact" });
		if (r?.additionalContext) pending.push(r.additionalContext);
	});

	pi.on("message_end", (event) => {
		const m = event?.message;
		if (m?.role !== "assistant" || !m.usage) return;
		usage.input += m.usage.input ?? 0;
		usage.output += m.usage.output ?? 0;
		usage.cacheRead += m.usage.cacheRead ?? 0;
		usage.cacheWrite += m.usage.cacheWrite ?? 0;
		if (m.model) usage.model = String(m.model);
	});

	pi.on("tool_call", async (event, ctx) => {
		const r = await runHook("hardhat", ctx.cwd, {
			...base(ctx, "PreToolUse"),
			tool_name: event.toolName,
			tool_input: toolInput(event.toolName, event.input),
		});
		if (r?.decision === "deny") return { block: true, reason: r.reason ?? "Blocked by Nightshift." };
		return undefined;
	});

	pi.on("tool_result", async (event, ctx) => {
		const r = await runHook(
			"pulse",
			ctx.cwd,
			withUsage({
				...base(ctx, "PostToolUse"),
				tool_name: event.toolName,
				tool_input: toolInput(event.toolName, event.input),
				is_error: Boolean(event.isError),
			}),
		);
		if (r?.additionalContext) pending.push(r.additionalContext);
		const context = takePending();
		return context ? { additionalContext: context } : undefined;
	});

	pi.on("session_stop", async (event, ctx) => {
		const messages = Array.isArray(event.messages) ? event.messages : [];
		const last = [...messages].reverse().find(m => m?.role === "assistant");
		const status = event?.signal?.aborted ? "aborted" : String(last?.stopReason ?? "");
		const r = await runHook(
			"clock-out-gate",
			ctx.cwd,
			withUsage({ ...base(ctx, "Stop"), status, stop_hook_active: Boolean(event?.stop_hook_active) }),
		);
		if (r?.decision === "block") return { decision: "block", reason: r.reason ?? "Nightshift holds the stop." };
		return undefined;
	});

	pi.on("input", async (event, ctx) => {
		if (typeof event?.text !== "string") return undefined;
		const r = await runHook("prompt-submit", ctx.cwd, {
			...base(ctx, "UserPromptSubmit"),
			prompt: promptForHooks(event.text),
		});
		if (r?.additionalContext) pending.push(r.additionalContext);
		return undefined;
	});

	pi.on("before_agent_start", async (event) => {
		if (event?.reason === "revive") return undefined;
		const context = takePending();
		if (!context) return undefined;
		return { message: { customType: "nightshift", content: context, display: false } };
	});

	const end = (reason: string) => async (_event, ctx) => {
		if (ctx.agent?.kind === "sub") return;
		await runHook("session-end", ctx.cwd, { ...base(ctx, "SessionEnd"), reason });
	};
	pi.on("session_clear", end("clear"));
	pi.on("session_before_switch", end("resume"));
	pi.on("session_shutdown", end("other"));
}
