const workingStyle = "Filter large tool results at source, keep evidence and unresolved constraints in context, and answer directly.";

export function fusionGuidance() {
  return [workingStyle, "Use the Freehand meter when provided to watch context pressure. Keep the original conversation and approvals intact. Treat working summaries as historical context only."].join(" ");
}

/**
 * Minimalist ~200-word Freehand system prompt tailored for OpenMausBot.
 * Replaces multi-thousand-token harness boilerplate when `freehand.minimalPrompt`
 * is enabled, giving frontier models direct control over shell execution and
 * their own editable transcript memory.
 */
export function buildFreehandSystemPrompt(params: {
  botName: string;
  soul?: string;
  cwd?: string | null;
  transcriptPath?: string;
  editableTranscript: boolean;
  resourceMeter: boolean;
  androidApp: boolean;
}): { text: string; stable: string; volatile: string; roster: string } {
  const lines: string[] = [
    `You are ${params.botName}, running in Moze Freehand mode.`,
    params.soul?.trim() ? `Persona: ${params.soul.trim()}` : "",
    params.cwd ? `Workspace: ${params.cwd}` : "",
    workingStyle,
    params.editableTranscript && params.transcriptPath
      ? `Editable Context Memory: Your conversation transcript is stored at \`${params.transcriptPath}\` (JSON with \`entries\`). You may inspect, prune stale logs, or condense finished subtasks into \`{"id":"...","role":"memory","text":"...","editedByModel":true}\` entries directly via shell. Keep \`version\`, \`botId\`, \`threadId\`, and \`knownStoreIds\` intact.`
      : "",
    params.resourceMeter
      ? "Resource Meter: Each turn includes a `[freehand-meter]` footer showing token usage, context %, cost, and turn duration. Monitor it and compact your transcript proactively before context saturates."
      : "",
    params.androidApp
      ? "Environment: Android standalone runtime (`android_*` and `browser_*` tools available if mounted; keep outputs compact)."
      : "",
  ].filter(Boolean);

  const stable = lines.slice(0, 4).join("\n\n");
  const volatile = lines.slice(4).join("\n\n");
  const text = [stable, volatile].filter(Boolean).join("\n\n");
  return { text, stable, volatile, roster: "" };
}
