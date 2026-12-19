export interface ResourceLink {
  name?: string;
  url?: string;
}

export interface PortForward {
  host?: string;
  localPort?: number;
  containerPort?: number;
}

export interface ResourceSpec {
  declarationOrder?: number;
  sidebar?: boolean;
  oneShot?: boolean;
  resourceDeps?: string[];
  labels?: string[];
  links?: ResourceLink[];
  portForwards?: PortForward[];
  readinessUrl?: string;
  watchPaths?: string[];
  dir?: string;
  ns?: string;
  triggerMode?: string;
}

export interface ResourceItem {
  name: string;
  kind: string;
  updateStatus?: string;
  runtimeStatus?: string;
  disabled?: boolean;
  buildCount?: number;
  liveUpdateCount?: number;
  lastDurationMs?: number;
  lastFinishMs?: number;
  podName?: string;
  podIP?: string;
  lastBuildMode?: string;
  imageTag?: string;
  containerId?: string;
  completedGen?: number;
  pendingGen?: number;
  lastError?: string;
  holdReason?: string;
  spec?: ResourceSpec;
}

export interface ArgDef {
  name: string;
  type?: string;
  default?: string;
  usage?: string;
}

export interface SessionInfo {
  workspace?: string;
  mode?: string;
  globalGen?: number;
  shuttingDown?: boolean;
  kclError?: string;
  argDefs?: ArgDef[];
}

export interface LogEntry {
  seq: number;
  tsMs: number;
  resource: string;
  level: string;
  line: string;
}

export interface ViewSnapshot {
  session?: SessionInfo;
  resources?: ResourceItem[];
  logs?: LogEntry[];
}

export type ResState = "ok" | "pending" | "error" | "none";

export function inSidebar(r: ResourceItem): boolean {
  return r.spec?.sidebar !== false;
}

export function isTask(r: ResourceItem): boolean {
  return r.kind === "local" && (r.spec?.oneShot ?? r.runtimeStatus === "not_applicable");
}

export function resState(r: ResourceItem): ResState {
  if (r.disabled) return "none";
  if (r.updateStatus === "error" || r.runtimeStatus === "error") return "error";
  if (
    r.updateStatus === "pending" ||
    r.updateStatus === "in_progress" ||
    r.runtimeStatus === "pending" ||
    r.runtimeStatus === "starting"
  ) {
    return "pending";
  }
  if (r.updateStatus === "ok" && (r.runtimeStatus === "ok" || r.runtimeStatus === "not_applicable" || !r.runtimeStatus)) {
    return "ok";
  }
  return "pending";
}

export function resourceLabels(r: ResourceItem): string[] {
  return [...new Set((r.spec?.labels || []).map((v) => v.trim()).filter(Boolean))];
}

export function fmtDur(ms?: number): string {
  if (!ms || ms <= 0) return "--";
  if (ms < 1000) return `${ms}ms`;
  return `${(ms / 1000).toFixed(1)}s`;
}

export function fmtTs(ms?: number): string {
  if (!ms) return "--:--:--";
  const d = new Date(ms);
  return [d.getHours(), d.getMinutes(), d.getSeconds()].map((n) => String(n).padStart(2, "0")).join(":");
}

export function stripAnsi(s: string): string {
  return String(s || "").replace(/\x1b\[[0-9;]*[A-Za-z]/g, "");
}

export function isErrLog(l: LogEntry): boolean {
  return l.level === "error" || /\b(error|failed|panic|fatal)\b/i.test(stripAnsi(l.line));
}

export function safeHttpUrl(u?: string): string {
  return typeof u === "string" && /^https?:\/\//i.test(u.trim()) ? u.trim() : "";
}

export function declaredLinks(list: ResourceItem[]): Array<{ lbl: string; url: string }> {
  const out: Array<{ lbl: string; url: string }> = [];
  const seen = new Set<string>();
  for (const r of list) {
    for (const lk of r.spec?.links || []) {
      const u = safeHttpUrl(lk?.url);
      if (u && !seen.has(u)) {
        seen.add(u);
        out.push({ lbl: lk.name || u.replace(/^https?:\/\//, ""), url: u });
      }
    }
  }
  return out;
}

export function resEndpoints(r: ResourceItem): Array<{ lbl: string; url: string }> {
  const out = declaredLinks([r]);
  const seen = new Set(out.map((e) => e.url));
  for (const pf of r.spec?.portForwards || []) {
    if (pf.localPort && pf.localPort > 0) {
      const u = `http://${pf.host || "127.0.0.1"}:${pf.localPort}`;
      if (!seen.has(u)) {
        seen.add(u);
        const lbl =
          pf.containerPort && pf.containerPort !== pf.localPort ? `:${pf.localPort}→${pf.containerPort}` : `:${pf.localPort}`;
        out.push({ lbl, url: u });
      }
    }
  }
  const ru = safeHttpUrl(r.spec?.readinessUrl);
  if (ru && !seen.has(ru)) {
    out.push({ lbl: ru.replace(/^https?:\/\/[^/]+/, "") || "health", url: ru });
  }
  return out;
}

export interface ResourceGraph {
  byName: Map<string, ResourceItem>;
  needs: Map<string, string[]>;
  children: Map<string, string[]>;
  stages: ResourceItem[][];
  blocked: ResourceItem[];
}

export function resourceGraph(rs: ResourceItem[]): ResourceGraph {
  const byName = new Map(rs.map((r) => [r.name, r]));
  const children = new Map<string, string[]>(rs.map((r) => [r.name, []]));
  const needs = new Map<string, string[]>();
  const pending = new Map<string, number>();

  for (const r of rs) {
    const deps = [...new Set((r.spec?.resourceDeps || []).filter((d) => byName.has(d)))];
    needs.set(r.name, deps);
    pending.set(r.name, deps.length);
    for (const d of deps) children.get(d)?.push(r.name);
  }

  const stages: ResourceItem[][] = [];
  let frontier = rs.filter((r) => !pending.get(r.name));
  while (frontier.length) {
    frontier.sort((a, b) => (a.spec?.declarationOrder ?? 0) - (b.spec?.declarationOrder ?? 0));
    stages.push(frontier);
    const next: ResourceItem[] = [];
    for (const r of frontier) {
      for (const child of children.get(r.name) || []) {
        const count = (pending.get(child) || 0) - 1;
        pending.set(child, count);
        if (count === 0) {
          const item = byName.get(child);
          if (item) next.push(item);
        }
      }
    }
    frontier = next;
  }

  const blocked = rs.filter((r) => (pending.get(r.name) || 0) > 0);
  if (blocked.length) stages.push(blocked);
  return { byName, needs, children, stages, blocked };
}

export function labelGroups(graph: ResourceGraph): ResourceItem[][] {
  const groups = new Map<string, { rows: ResourceItem[]; needs: Set<string> }>();
  const tasks: ResourceItem[] = [];
  const ancestors = new Map<string, Set<string>>();

  for (const r of graph.stages.flat()) {
    const upstream = new Set<string>();
    for (const dep of graph.needs.get(r.name) || []) {
      for (const key of ancestors.get(dep) || []) upstream.add(key);
    }
    ancestors.set(r.name, upstream);
    if (!inSidebar(r)) continue;
    if (isTask(r)) {
      tasks.push(r);
      continue;
    }
    const key = resourceLabels(r)[0] || "";
    if (!groups.has(key)) groups.set(key, { rows: [], needs: new Set() });
    const g = groups.get(key)!;
    g.rows.push(r);
    for (const other of upstream) if (other !== key) g.needs.add(other);
    upstream.add(key);
  }

  const ordered: ResourceItem[][] = [];
  while (groups.size) {
    const entries = [...groups.entries()];
    const [key, g] = entries.find(([, grp]) => ![...grp.needs].some((dep) => groups.has(dep))) || entries[0];
    ordered.push(g.rows);
    groups.delete(key);
  }
  if (tasks.length) ordered.push(tasks);
  return ordered;
}

function esc(s: string): string {
  return String(s || "").replace(/[&<>"']/g, (c) =>
    ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c] || c,
  );
}

export const RESOURCE_COLOR_COUNT = 12;

export function resourceColorIndex(name: string, indexMap?: ReadonlyMap<string, number>): number {
  const mapped = indexMap?.get(name);
  if (mapped !== undefined) return mapped % RESOURCE_COLOR_COUNT;
  let h = 2166136261;
  for (let i = 0; i < name.length; i++) {
    h ^= name.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return (h >>> 0) % RESOURCE_COLOR_COUNT;
}

export function hlJson(raw: string): string {
  let out = "";
  let i = 0;
  const re = /"(?:\\.|[^"\\])*"(?=\s*:)|"(?:\\.|[^"\\])*"|\b(?:true|false|null)\b|-?\d+(?:\.\d+)?(?:[eE][+-]?[0-9]+)?|[{}\[\],:]/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(raw)) !== null) {
    if (m.index > i) out += esc(raw.slice(i, m.index));
    const tk = m[0];
    let c = "sy-p";
    if (tk[0] === '"') c = /^\s*:/.test(raw.slice(m.index + tk.length)) ? "sy-y" : "sy-s";
    else if (tk === "true" || tk === "false" || tk === "null") c = "sy-k";
    else if (/^-?\d/.test(tk)) c = "sy-n";
    out += `<span class="${c}">${esc(tk)}</span>`;
    i = m.index + tk.length;
  }
  return i < raw.length ? out + esc(raw.slice(i)) : out;
}
