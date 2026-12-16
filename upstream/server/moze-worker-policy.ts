import {
  isLoopbackOrLanHost, LOCAL_LLM_INSTANCE_ID, LocalLlmError, needsAgentWorker,
  type LocalLlmConfig, type ResolvedLocalWorker,
} from "./moze-local-llm.ts";

type Selection = { instanceId: string; model: string };
export type LocalExecution = Selection & { mode: "local" | "auto" | "pinned" };

function paused(reason: string): never {
  throw new LocalLlmError(409, reason);
}

/** Four recent lines classify a follow-up. They are NOT a limit on the worker's context. */
export function planLocalTurn(
  config: LocalLlmConfig, text: string, history: string,
  choose: () => ResolvedLocalWorker | null,
) {
  if (config.mode !== "chat" && config.mode !== "both") paused("本地聊天已关闭，请在本地模型设置中启用。");
  const task = needsAgentWorker(text, history);
  const worker = task && config.delegateTasks ? choose() : null;
  if (task && config.delegateTasks && config.workerInstanceId && !worker) {
    paused("指定的协同引擎或模型不可用，请检查登录状态或重新选择引擎。");
  }
  if (worker) {
    const grant = config.workerConsent;
    if (!grant || grant.instanceId !== worker.instanceId || grant.model !== worker.model ||
      (config.workerInstanceId && (worker.instanceId !== config.workerInstanceId ||
        (config.workerModel && worker.model !== config.workerModel)))) {
      paused("协同执行已暂停。请在本地模型设置中确认目标引擎、模型和分享范围。");
    }
  } else if (!isLoopbackOrLanHost(new URL(config.endpoint).hostname) && config.allowRemoteEndpoint !== true) {
    paused("本机聊天需要本机地址，请将模型地址设为 localhost、回环/局域网 IP，或明确启用远程模型地址。");
  }
  const execution: LocalExecution = worker
    ? { mode: config.workerInstanceId ? "pinned" : "auto", instanceId: worker.instanceId, model: worker.model }
    : { mode: "local", instanceId: LOCAL_LLM_INSTANCE_ID, model: config.model };
  return { worker, execution, offlineTask: task && !worker };
}

/** Recheck after asynchronous turn setup, including consent revoked before dispatch. */
export function assertLocalDispatch(
  expected: LocalExecution, current: LocalExecution, selected: Selection,
  runtimeEndpoint: unknown, configuredEndpoint: string,
) {
  if (current.mode !== expected.mode || [current, selected].some(row =>
    row.instanceId !== expected.instanceId || row.model !== expected.model) ||
    (expected.mode === "local" && runtimeEndpoint !== configuredEndpoint)) {
    paused("模型或授权已变化，请确认本地模型设置后重试。");
  }
}

export function executionForReply(execution?: LocalExecution, actualInstanceId?: string) {
  if (!execution) return undefined;
  // Never attach one provider's model label to another provider's reply.
  if (actualInstanceId && actualInstanceId !== execution.instanceId) {
    return { instanceId: actualInstanceId, mode: "other" as const };
  }
  return execution;
}
