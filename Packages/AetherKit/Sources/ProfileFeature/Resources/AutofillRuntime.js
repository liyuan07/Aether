// Aether host adapter. Executed in a private closure around the upstream engine.
const previous = window.__AETHER_AUTOFILL__;
if (previous && !previous.done && !previous.cancelled) throw new Error("本页已有填写任务");
previous?.dispose();
document.getElementById("ojaf-floating-status")?.remove();
const aetherSession = {
  run: AETHER_RUN_ID, cancelled: false, done: false, result: null, requests: [], pending: new Map(),
  state: null, releaseProfile: () => {},
  reply(id, response) { const handler = this.pending.get(id); if (handler) { this.pending.delete(id); handler(response); } },
  dispose() {
    this.cancelled = true; this.done = true;
    for (const handler of this.pending.values()) handler({ ok: false, error: "已停止填写" });
    this.pending.clear(); this.requests = []; this.releaseProfile(); profile = null;
  },
  poll() {
    window.__OJAF_AUTOFILL_MESSAGE_HANDLER__({type:"OJAF_GET_RUNTIME_STATE"}, null, response => { this.state = response.data; });
    // That callback resolves on a microtask. The last state is sufficient for progress.
    return JSON.stringify({run:this.run, done:this.done, result:this.result, state:this.state, requests:this.requests.splice(0)});
  }
};
window.__AETHER_AUTOFILL__ = aetherSession;
let profile = AETHER_PROFILE;
function metadataOnly(value) {
  const privateValues = [];
  for (const section of Object.values(profile?.sections || {})) {
    for (const item of section.items || []) {
      if (item.title !== section.title) privateValues.push(item.title);
      for (const row of item.custom || []) privateValues.push(row.value);
    }
  }
  for (const input of document.querySelectorAll("input,textarea,select")) {
    if (!["button", "submit", "checkbox", "radio"].includes(input.type)) privateValues.push(input.value);
  }
  const secrets = [...new Set(privateValues.filter(v => typeof v === "string" && v.length >= 2))].sort((a,b) => b.length-a.length);
  function scrub(item) {
    if (typeof item === "string") { for (const secret of secrets) item = item.split(secret).join("【本机资料值】"); return item; }
    if (Array.isArray(item)) return item.map(scrub);
    if (item && typeof item === "object") return Object.fromEntries(Object.entries(item).map(([k,v]) => [k,scrub(v)]));
    return item;
  }
  return scrub(value);
}
const aetherRuntime = {
  runtime: {
    onMessage: {addListener() {}, removeListener() {}},
    sendMessage(message, callback) {
      (async () => {
        if (aetherSession.cancelled) throw new Error("已停止填写");
        if (message.type === "OJAF_GET_SETTINGS") return {profileV2:profile, apiConfig:{}};
        if (message.type === "OJAF_GET_PROFILE_PANEL_STATE") return null;
        if (message.type === "OJAF_SAVE_PROFILE_PANEL_STATE") return {};
        if (!["OJAF_MAP_FIELDS", "OJAF_ANALYZE_PAGE_STRUCTURE"].includes(message.type)) throw new Error("请在 Aether 中管理资料");
        if (!AETHER_USE_AI) throw new Error("当前使用本地规则");
        const scan = metadataOnly({fields:(message.payload.scan.fields || []).map(compactField)});
        const catalog = metadataOnly(normalizeProvidedProfileCatalog(message.payload.profileCatalog));
        const messages = message.type === "OJAF_MAP_FIELDS" ? buildMessages(catalog, scan) : buildPageStructureMessages(scan);
        const response = await new Promise((resolve,reject) => {
          const id = crypto.randomUUID();
          aetherSession.pending.set(id, result => result.ok ? resolve(result.content) : reject(new Error(result.error || "AI 请求失败")));
          aetherSession.requests.push({id,messages});
        });
        const parsed = parseJsonFromText(response);
        if (message.type === "OJAF_ANALYZE_PAGE_STRUCTURE") return normalizePageStructureAnalysis(parsed,scan.fields);
        // All values must come from the local profile, never from generated AI literals.
        return {mappings:annotateMappingsWithCatalog(normalizeAiMappings(parsed,scan.fields).filter(m => catalog.fields.some(f => f.path === m.sourcePath)), catalog),notes:[]};
      })().then(data => callback({ok:true,data})).catch(() => callback({ok:false,error:"字段识别不可用，继续使用本地规则"}));
    }
  },
  storage: {onChanged:{addListener() {}}}
};
// The native host never injects an API key or endpoint into the page.
