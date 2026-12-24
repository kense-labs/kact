import { useEffect, useRef, useState } from "react";
import { Badge, Card, CardContent, CardDescription, CardHeader, CardTitle } from "@kense/ui";
import { fmtDur, type ResourceGraph, type ResourceItem, resState } from "./utils";

interface DagViewProps {
  graph: ResourceGraph;
  selected: string;
  onSelect: (name: string) => void;
  statusLabel: (r: ResourceItem) => string;
  t: (zh: string, en: string) => string;
}

export function DagView({ graph, selected, onSelect, statusLabel, t }: DagViewProps) {
  const flowRef = useRef<HTMLDivElement>(null);
  const [edges, setEdges] = useState<Array<{ src: string; dst: string; d: string }>>([]);
  const [svgSize, setSvgSize] = useState({ w: 0, h: 0 });
  const [hoverId, setHoverId] = useState("");

  useEffect(() => {
    const compute = () => {
      const flow = flowRef.current;
      if (!flow) return;
      const fr = flow.getBoundingClientRect();
      const nodes = new Map<string, HTMLElement>();
      flow.querySelectorAll<HTMLElement>("[data-jid]").forEach((el) => {
        if (el.dataset.jid) nodes.set(el.dataset.jid, el);
      });
      const next: Array<{ src: string; dst: string; d: string }> = [];
      for (const [dstId, dstEl] of nodes) {
        const dr = dstEl.getBoundingClientRect();
        const x2 = dr.left - fr.left + flow.scrollLeft - 2;
        const y2 = dr.top - fr.top + dr.height / 2;
        for (const srcId of graph.needs.get(dstId) || []) {
          const srcEl = nodes.get(srcId);
          if (!srcEl) continue;
          const sr = srcEl.getBoundingClientRect();
          const x1 = sr.right - fr.left + flow.scrollLeft;
          const y1 = sr.top - fr.top + sr.height / 2;
          const cx = (x1 + x2) / 2;
          next.push({
            src: srcId,
            dst: dstId,
            d: `M${x1.toFixed(1)},${y1.toFixed(1)} C${cx.toFixed(1)},${y1.toFixed(1)} ${cx.toFixed(1)},${y2.toFixed(1)} ${x2.toFixed(1)},${y2.toFixed(1)}`,
          });
        }
      }
      setSvgSize({ w: flow.scrollWidth, h: flow.scrollHeight });
      setEdges(next);
    };
    const t0 = window.setTimeout(compute, 0);
    const t1 = window.setTimeout(compute, 120);
    const raf = requestAnimationFrame(compute);
    const ro = typeof ResizeObserver !== "undefined" && flowRef.current ? new ResizeObserver(compute) : null;
    if (ro && flowRef.current) ro.observe(flowRef.current);
    window.addEventListener("resize", compute);
    return () => {
      window.clearTimeout(t0);
      window.clearTimeout(t1);
      cancelAnimationFrame(raf);
      ro?.disconnect();
      window.removeEventListener("resize", compute);
    };
  }, [graph]);

  const related = new Set<string>();
  const up = new Set<string>();
  const dn = new Set<string>();
  if (hoverId) {
    up.add(hoverId);
    dn.add(hoverId);
    let ch = true;
    while (ch) {
      ch = false;
      for (const e of edges) {
        if (up.has(e.dst) && !up.has(e.src)) {
          up.add(e.src);
          ch = true;
        }
        if (dn.has(e.src) && !dn.has(e.dst)) {
          dn.add(e.dst);
          ch = true;
        }
      }
    }
    for (const id of up) related.add(id);
    for (const id of dn) related.add(id);
  }

  return (
    <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
      <CardHeader className="border-b border-border-subtle px-4 py-3">
        <CardTitle className="text-body font-semibold">{t("资源依赖拓扑 (DAG)", "Resource Dependency Graph (DAG)")}</CardTitle>
        <CardDescription className="text-label">
          {t("悬停查看上下游 · 点击跳转资源", "Hover for dependencies · Click to inspect")}
        </CardDescription>
      </CardHeader>
      <CardContent className="p-0">
        <div className="dag-flow" ref={flowRef}>
          <svg className="dag-svg" width={svgSize.w} height={svgSize.h}>
            <defs>
              <marker id="dag-arrow" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="6" markerHeight="6" orient="auto">
                <path d="M1 1.5L6.5 4 1 6.5" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" />
              </marker>
            </defs>
            {edges.map((e) => {
              const hi = hoverId ? (up.has(e.dst) && up.has(e.src)) || (dn.has(e.src) && dn.has(e.dst)) : false;
              const dim = !!hoverId && !hi;
              return (
                <path
                  key={e.src + "->" + e.dst}
                  d={e.d}
                  markerEnd="url(#dag-arrow)"
                  className={"dag-edge" + (hi ? " hi" : dim ? " dim" : "")}
                />
              );
            })}
          </svg>
          {graph.stages.map((col, ci) => (
            <div key={ci} className="dag-stage">
              <div className="dag-st-h">
                {col === graph.blocked ? t("未解析依赖", "Unresolved") : t(`阶段 ${ci + 1}`, `Stage ${ci + 1}`)}
              </div>
              {col.map((r) => {
                const st = resState(r);
                const hi = selected === r.name || (hoverId && related.has(r.name));
                const dim = !!hoverId && !related.has(r.name);
                const badgeStatus = st === "ok" ? "success" : st === "error" ? "danger" : st === "pending" ? "warning" : "neutral";
                return (
                  <div
                    key={r.name}
                    data-jid={r.name}
                    role="button"
                    tabIndex={0}
                    className={"dag-node" + (hi ? " hi" : "") + (dim ? " dim" : "")}
                    onMouseEnter={() => setHoverId(r.name)}
                    onMouseLeave={() => setHoverId("")}
                    onClick={() => onSelect(r.name)}
                    onKeyDown={(e) => {
                      if (e.key === "Enter" || e.key === " ") {
                        e.preventDefault();
                        onSelect(r.name);
                      }
                    }}
                  >
                    <div className="dag-node-t">
                      <span className="inline-flex items-center gap-1.5 min-w-0 truncate">
                        <span className={"sdot " + st} />
                        <span className="truncate">{r.name}</span>
                      </span>
                      <Badge variant="dot" size="sm" status={badgeStatus}>
                        {statusLabel(r)}
                      </Badge>
                    </div>
                    <div className="dag-node-s">
                      {r.kind === "local" ? t("本地进程", "Local") : "K8s"} · {fmtDur(r.lastDurationMs)}
                    </div>
                  </div>
                );
              })}
            </div>
          ))}
        </div>
      </CardContent>
    </Card>
  );
}
