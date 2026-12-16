// What the model is told and listed for Moze boards: the three tools only while the harness says boards are on, and
// the guidance part in the same turn's prompt, on a person's own turn and on a routine run alike.
import { createHash } from "node:crypto";
import { expect, describe, it } from "vitest";
import { agentsMcp } from "./agents-mcp.ts";
import { availableTools } from "./agents-catalog.ts";
import { catalogProfileFromEnv } from "./agents-catalog-profile.ts";
import { MOZE_BOARD_TOOL_DEFINITIONS, MOZE_BOARD_TOOL_NAMES, MOZE_BOARDS_PROMPT, mozeBoardsPromptPart } from "./agents-moze-board-tools.ts";
import { agentsServerEnv, type AgentsConversation, type AgentsTurn } from "../agents-turn.ts";
import { buildSystemPrompt } from "../system-prompt.ts";

const BOARD_TOOLS = ["moze_board_create", "moze_board_list", "moze_board_put"];

const boardNames = (env: NodeJS.ProcessEnv) =>
  availableTools(catalogProfileFromEnv(env)).map((tool) => tool.name).filter((name) => name.startsWith("moze_board_")).sort();

const listedNames = async (env: NodeJS.ProcessEnv) => {
  const answer = await agentsMcp(env)({ jsonrpc: "2.0", id: 1, method: "tools/list" }) as { result: { tools: Array<{ name: string }> } };
  return answer.result.tools.map((tool) => tool.name).filter((name) => name.startsWith("moze_board_")).sort();
};

describe("Moze board tools", () => {
  it("mounts exactly the three board tools while the harness says boards are on, and none when off", () => {
    expect(boardNames({ OMB_MOZE_BOARD: "1", OMB_BOT_ID: "bot-1" })).toEqual(BOARD_TOOLS);
    expect(boardNames({ OMB_BOT_ID: "bot-1" })).toEqual([]);
    expect(boardNames({ OMB_MOZE_BOARD: "0", OMB_BOT_ID: "bot-1" })).toEqual([]);
    expect([...MOZE_BOARD_TOOL_NAMES].sort()).toEqual(BOARD_TOOLS);
    expect(MOZE_BOARD_TOOL_DEFINITIONS.map((tool) => tool.name).sort()).toEqual(BOARD_TOOLS);
    const put = MOZE_BOARD_TOOL_DEFINITIONS.find((tool) => tool.name === "moze_board_put")!;
    expect(put.inputSchema.required).toEqual(["board_id", "block_id", "block"]);
  });

  it("adds the boards guidance to the prompt only where the tools are listed", () => {
    const built = buildSystemPrompt("You are Kiwi.", "", [mozeBoardsPromptPart(true)]);
    expect(built.sections.find((section) => section.id === "moze-boards")?.text).toBe(MOZE_BOARDS_PROMPT);
    expect(built.text).toContain("moze_board_list");
    const off = buildSystemPrompt("You are Kiwi.", "", [mozeBoardsPromptPart(false)]);
    expect(off.sections.some((section) => section.id === "moze-boards")).toBe(false);
    expect(off.text).not.toContain(MOZE_BOARDS_PROMPT);
  });

  it("keeps the guidance short, names every tool, and every JSON example in it parses", () => {
    expect(Buffer.byteLength(MOZE_BOARDS_PROMPT, "utf8")).toBeLessThanOrEqual(1_800);
    for (const name of BOARD_TOOLS) expect(MOZE_BOARDS_PROMPT).toContain(name);
    expect(MOZE_BOARDS_PROMPT).toContain("block_id");
    expect(MOZE_BOARDS_PROMPT).toContain("attach_file");
    expect(MOZE_BOARDS_PROMPT).toContain('"type":"opencode-go"');
    const examples = MOZE_BOARDS_PROMPT.split("\n")
      .filter((line) => line.includes('{"board_id"'))
      .map((line) => JSON.parse(line.slice(line.indexOf("{"), line.lastIndexOf("}") + 1)) as { board_id: string; block_id: string; block: { type: string; content: unknown } });
    expect(examples.length).toBeGreaterThanOrEqual(3);
    for (const example of examples) {
      expect(example.board_id).toEqual(expect.any(String));
      expect(example.block_id).toEqual(expect.any(String));
      expect(example.block.type).toEqual(expect.any(String));
      expect(example.block.content).toEqual(expect.any(Object));
    }
    expect(examples.map((example) => example.block.type)).toEqual(expect.arrayContaining(["markdown", "table", "attachment", "opencode-go", "usage"]));
    expect(MOZE_BOARD_TOOL_DEFINITIONS.find((tool) => tool.name === "moze_board_put")?.inputSchema.properties.block?.properties.type.enum)
      .toEqual(expect.arrayContaining(["usage", "status", "kv", "progress"]));
  });
});

describe("board tools on the App's turns", () => {
  const HOST: AgentsConversation["host"] = {
    skillAuthoring: true, sharedComputers: false, cloudHome: false, team: false, voiceNotes: false,
    x: false, research: false, imageGeneration: false, localVm: true, mozeBoard: true,
  };
  const CHAT: AgentsConversation = { threadId: "thread-1", bot: { id: "bot-1", chiefOfStaff: false }, room: false, teamComputer: false, host: HOST };
  const bearer = (turn: AgentsTurn) => createHash("sha256").update(JSON.stringify(turn)).digest("hex").slice(0, 48);
  const envFor = (turn: AgentsTurn, conversation: AgentsConversation = CHAT) =>
    agentsServerEnv(conversation, turn, bearer, "http://127.0.0.1:9");

  it("hands a direct chat's own-message turn the flag, the tools and the prompt", async () => {
    const env = envFor({ generation: "person", depth: 0, skillAuthoring: true });
    expect(env.OMB_MOZE_BOARD).toBe("1");
    expect(await listedNames(env)).toEqual(BOARD_TOOLS);
    expect(env.OMB_THREAD_ID).toBe(CHAT.threadId);
  });

  it("hands a routine run the same flag, tools and prompt, and keeps them when only automation drives the conversation", async () => {
    const routineConversation: AgentsConversation = { ...CHAT, botDriven: true };
    const env = envFor({ generation: "routine-run", depth: 0, skillAuthoring: true }, routineConversation);
    expect(env.OMB_MOZE_BOARD).toBe("1");
    expect(await listedNames(env)).toEqual(BOARD_TOOLS);
    // botDriven only takes away the computer pick (agents-catalog.ts), never the boards
    expect(env.OMB_COMPUTER_SELECTION).toBe("0");
  });

  it("advertises no board tools to either turn when the host has no boards", async () => {
    const without = { ...CHAT, host: { ...HOST, mozeBoard: undefined } };
    const person = envFor({ generation: "person", depth: 0, skillAuthoring: true }, without);
    const routine = envFor({ generation: "routine-run", depth: 0, skillAuthoring: true }, { ...without, botDriven: true });
    for (const env of [person, routine]) {
      expect(env.OMB_MOZE_BOARD).toBe("0");
      expect(await listedNames(env)).toEqual([]);
    }
  });
});
