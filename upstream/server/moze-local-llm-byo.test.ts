import { createServer } from "node:http";
import { mkdtemp, readFile, writeFile, rm } from "node:fs/promises";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { describe, it, expect, vi } from "vitest";
import { OpenAICompatDriver, type OpenAICompatConfig } from "./drivers/openai-compat.ts";
import { createMozeLocalLlm, normalizeLocalEndpoint } from "./moze-local-llm.ts";

async function fixture(work: (dir: string, endpoint: string, seen: Array<{method:string; path:string; body: string}>, changeModel: (name:string|null)=>void) => Promise<void>) {
  const dir = await mkdtemp(join(tmpdir(),"moze-no-model-fixture-"));
  const seen: Array<{method:string; path:string; body: string}> = [];
  let model: string|null = "synthetic-model";
  const server = createServer((request,response) => {
    let body="";
    request.on("data", (part: Buffer)=> { body+=part.toString("utf8"); });
    request.on("end", ()=> {
      seen.push({method:request.method??"",path:request.url??"",body});
      response.setHeader("Content-Type","application/json");
      if (request.url==="/health") response.end(JSON.stringify({status:"ok"}));
      else if (request.url==="/v1/models") response.end(JSON.stringify({data:model===null ? [] : [null, {id:model}]}));
      else if (request.url==="/v1/chat/completions") response.end(JSON.stringify({
        model: "synthetic-model", choices:[{message:{content:"Synthetic response."}}],
      }));
      else { response.statusCode=404; response.end("{}"); }
    });
  });
  await new Promise<void>((ok)=> server.listen(0,"127.0.0.1",ok));
  const port=server.address();
  if(!port||typeof port==="string") throw Error("loopback fixture binding missing");
  try { await work(dir,`http://127.0.0.1:${port.port}/v1`,seen,(name)=>{ model=name; }); }
  finally {
    await new Promise<void>((ok)=>server.close(()=>ok()));
    await rm(dir,{recursive:true,force:true});
  }
}
describe("Community BYO local model", ()=> {
  it("keeps unconfigured mode off, refuses direct send, ignores legacy default and never probes an override", async ()=> {
    await fixture(async (dir,endpoint,seen)=>{
      const service=createMozeLocalLlm(dir,{byoOnly:true});
      expect(service.getConfig().mode).toBe("off");
      expect(await service.health(endpoint)).toMatchObject({reachable:false,status:"needs_configuration"});
      expect(()=>service.saveConfig({mode:"both"})).toThrow(/Configure/);
      await expect(service.humanizeText({text:"synthetic"})).rejects.toMatchObject({status:409});
      expect(seen).toEqual([]);
      await writeFile(join(dir,"moze-local-llm.json"),JSON.stringify({mode:"both",endpoint,model:"synthetic-model"}));
      const restored=createMozeLocalLlm(dir,{byoOnly:true});
      expect(restored.getConfig()).toMatchObject({mode:"off",externalConfigured:false});
      expect(await restored.health()).toMatchObject({reachable:false,status:"needs_configuration"});
      expect(JSON.parse(await readFile(join(dir,"moze-local-llm.json"),"utf8")).mode).toBe("both");
      expect(seen).toEqual([]);
    });
  });

  it("requires explicit endpoint and exact model; uses standard chat fields only", async ()=> {
    await fixture(async (dir,endpoint,seen,changeModel)=>{
      const service=createMozeLocalLlm(dir,{byoOnly:true});
      expect(()=>service.saveConfig({externalConfigured:true,endpoint})).toThrow(/Configure/);
      const config=service.saveConfig({endpoint,model:"synthetic-model",externalConfigured:true});
      expect(config.mode).toBe("off");
      changeModel(null);
      expect(await service.health()).toMatchObject({reachable:false,models:[]});
      changeModel("another-model");
      expect(await service.health()).toMatchObject({reachable:false,models:["another-model"]});
      changeModel("synthetic-model");
      expect(await service.health()).toMatchObject({reachable:true,models:["synthetic-model"]});
      expect(()=>service.saveConfig({model:"unauthorized-retarget"})).toThrow(/Configure/);
      // External consent is required before any text leaves for a BYO service.
      const probeCount = seen.length;
      await expect(service.humanizeText({text:"synthetic",stream:false})).rejects.toMatchObject({status:409});
      expect(seen).toHaveLength(probeCount);
      service.saveConfig({externalConsent:{endpoint,contextTurns:6,autoHumanize:true}});
      const response=await service.humanizeText({text:"synthetic",stream:false});
      expect(response.text).toBe("Synthetic response.");
      const body=JSON.parse(seen.find((x)=>x.path==="/v1/chat/completions")?.body??"{}");
      expect(body.model).toBe("synthetic-model");
      expect(body).not.toHaveProperty("cache_prompt");
      expect(body).not.toHaveProperty("chat_template_kwargs");
      const written=createMozeLocalLlm(dir,{byoOnly:true});
      expect(written.getConfig()).toMatchObject({endpoint,model:"synthetic-model",externalConfigured:true});
      written.saveConfig({externalConfigured:false});
      seen.length=0;
      expect(await written.health()).toMatchObject({reachable:false,status:"needs_configuration"});
      expect(seen).toEqual([]);
    });
  });

  it("blocks a legacy provider before it can send or probe on the public profile", async () => {
    vi.stubEnv("MOZE_RUNTIME_PROFILE", "community-byo");
    try {
      await fixture(async (_dir, endpoint, seen) => {
        const config: OpenAICompatConfig = {
          url: endpoint, apiKeyEnv: "OPENAI_API_KEY",
          key: "moze-local-gguf", model: "synthetic-model", tools: false, localLlm: true,
        };
        const request = {config, environment: {}} as Parameters<typeof OpenAICompatDriver.create>[0];
        await expect(OpenAICompatDriver.create(request)).rejects.toThrow("explicitly");
        expect(seen).toEqual([]);
      });
    } finally {
      vi.unstubAllEnvs();
    }
  });

  it("does not treat a DNS name beginning with private address digits as a private IP", ()=> {
    expect(()=>normalizeLocalEndpoint("http://10.example.invalid/v1")).toThrow(/https/);
    expect(()=>normalizeLocalEndpoint("http://172.16.example.invalid/v1")).toThrow(/https/);
    expect(()=>normalizeLocalEndpoint("http://192.168.example.invalid/v1")).toThrow(/https/);
    expect(normalizeLocalEndpoint("http://192.168.1.23:8090")).toBe("http://192.168.1.23:8090/v1");
  });
});
