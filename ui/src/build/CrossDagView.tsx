import { useEffect, useMemo, useRef, useState } from "react";
import { Badge, Button, Card, CardAction, CardContent, CardDescription, CardHeader, CardTitle, KenseIcons } from "@kense/ui";
import { fmtDur, statusDotClass, statusLabel, statusToBadge, type BuildJob } from "./types";

interface CrossDagViewProps {
  jobs: BuildJob[];
  selectedJob: string;
  onSelectJob: (jobKey: string) => void;
  t: (zh: string, en: string) => string;
}

export function CrossDagView({ jobs, selectedJob, onSelectJob, t }: CrossDagViewProps) {
  const flowRef = useRef<HTMLDivElement>(null);
  const [collapsed, setCollapsed] = useState(false);
  const [edges, setEdges] = useState<Array<{ src: string; dst: string; d: string }>>([]);
  const [svgSize, setSvgSize] = useState({ w: 0, h: 0 });
  const [hoverId, setHoverId] = useState("");

  const { stages, needsMap } = useMemo(() => {
    const byStage = new Map<number, BuildJob[]>();
    const nm = new Map<string, string[]>();
    const byKey = new Map<string, BuildJob>();
    for (const j of jobs) {
      byKey.set(j.jobKey, j);
      const deps = (j.needs || "")
        .split(",")
        .map((x) => x.trim())
        .filter(Boolean);
      nm.set(j.jobKey, deps);
    }
    // Compute 1-based stage from both 0-based backend `j.stage` and topological `needs` depth
    const depthMemo = new Map<string, number>();
    const depthOf = (k: string, seen = new Set<string>()): number => {
      if (depthMemo.has(k)) return depthMemo.get(k)!;
      if (seen.has(k)) return 1;
      seen.add(k);
      const deps = nm.get(k) || [];
      let d = 1;
      for (const dep of deps) {
        if (byKey.has(dep)) d = Math.max(d, depthOf(dep, seen) + 1);
      }
      const rawStage = byKey.get(k)?.stage;
      if (typeof rawStage === "number" && rawStage >= 0) {
        d = Math.max(d, rawStage + 1);
      }
      depthMemo.set(k, d);
      return d;
    };
    for (const j of jobs) {
      const s = depthOf(j.jobKey);
      const arr = byStage.get(s) || [];
      arr.push(j);
      byStage.set(s, arr);
    }
    const keys = Array.from(byStage.keys()).sort((a, b) => a - b);
    return { stages: keys.map((k) => ({ stage: k, items: byStage.get(k) || [] })), needsMap: nm };
  }, [jobs]);

  useEffect(() => {
    if (collapsed) return;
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
        for (const srcId of needsMap.get(dstId) || []) {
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
    const raf = requestAnimationFrame(compute);
    window.addEventListener("resize", compute);
    return () => {
      cancelAnimationFrame(raf);
      window.removeEventListener("resize", compute);
    };
  }, [collapsed, stages, needsMap]);

  const { related, up, dn } = useMemo(() => {
    const r = new Set<string>();
    const u = new Set<string>();
    const d = new Set<string>();
    if (hoverId) {
      u.add(hoverId);
      d.add(hoverId);
      let ch = true;
      while (ch) {
        ch = false;
        for (const e of edges) {
          if (u.has(e.dst) && !u.has(e.src)) {
            u.add(e.src);
            ch = true;
          }
          if (d.has(e.src) && !d.has(e.dst)) {
            d.add(e.dst);
            ch = true;
          }
        }
      }
      u.forEach((x) => r.add(x));
      d.forEach((x) => r.add(x));
    }
    return { related: r, up: u, dn: d };
  }, [hoverId, edges]);

  return (
    <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
      <CardHeader className="border-b border-border-subtle px-4 py-3">
        <div>
          <CardTitle className="text-body font-semibold">
            {t("跨平台编译与原生验证 DAG", "Cross-Compile & Native Verification DAG")}
          </CardTitle>
          <CardDescription className="text-label">
            {t(
              "展示交叉编译阶段与目标架构 QEMU 原生打包验证的依赖链路 · 悬停高亮上下游 · 点击筛选日志",
              "Cross-compile → target QEMU native packaging/test dependencies · Hover to trace · Click to filter logs",
            )}
          </CardDescription>
        </div>
        <CardAction>
          <Button
            variant="ghost"
            size="sm"
            leadingIcon={collapsed ? KenseIcons.arrowRight : KenseIcons.arrowDown}
            onClick={() => setCollapsed((v) => !v)}
          >
            {collapsed ? t("展开 DAG", "Expand DAG") : t("折叠 DAG", "Collapse DAG")}
          </Button>
        </CardAction>
      </CardHeader>
      {!collapsed && (
        <CardContent className="p-0">
          <div className="dag-flow" ref={flowRef}>
            <svg className="dag-svg" width={svgSize.w} height={svgSize.h}>
              <defs>
                <marker id="build-dag-arrow" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="6" markerHeight="6" orient="auto">
                  <path
                    d="M1 1.5L6.5 4 1 6.5"
                    fill="none"
                    stroke="currentColor"
                    strokeWidth="1.5"
                    strokeLinecap="round"
                    strokeLinejoin="round"
                  />
                </marker>
              </defs>
              {edges.map((e) => {
                const hi = hoverId ? (up.has(e.dst) && up.has(e.src)) || (dn.has(e.src) && dn.has(e.dst)) : false;
                const dim = !!hoverId && !hi;
                return (
                  <path
                    key={`${e.src}->${e.dst}`}
                    d={e.d}
                    markerEnd="url(#build-dag-arrow)"
                    className={`dag-edge${hi ? " hi" : dim ? " dim" : ""}`}
                  />
                );
              })}
            </svg>
            {stages.map((col) => (
              <div key={col.stage} className="dag-stage">
                <div className="dag-st-h">
                  {col.stage === 1
                    ? t("阶段 1 · 原生 / 交叉编译", "Stage 1 · Native / Cross Compile")
                    : t(`阶段 ${col.stage} · 目标架构打包验证`, `Stage ${col.stage} · Target Package & Verify`)}
                </div>
                {col.items.map((j) => {
                  const dur = j.finishedAtMs > j.startedAtMs ? j.finishedAtMs - j.startedAtMs : 0;
                  const hi = selectedJob === j.jobKey || (hoverId && related.has(j.jobKey));
                  const dim = !!hoverId && !related.has(j.jobKey);
                  return (
                    <div
                      key={j.jobKey}
                      data-jid={j.jobKey}
                      role="button"
                      tabIndex={0}
                      className={`dag-node${hi ? " hi" : ""}${dim ? " dim" : ""}`}
                      onMouseEnter={() => setHoverId(j.jobKey)}
                      onMouseLeave={() => setHoverId("")}
                      onClick={() => onSelectJob(selectedJob === j.jobKey ? "" : j.jobKey)}
                      onKeyDown={(e) => {
                        if (e.key === "Enter" || e.key === " ") {
                          e.preventDefault();
                          onSelectJob(selectedJob === j.jobKey ? "" : j.jobKey);
                        }
                      }}
                    >
                      <div className="dag-node-t">
                        <span className="inline-flex items-center gap-1.5 min-w-0 truncate">
                          <span className={`sdot ${statusDotClass(j.status)}`} />
                          <span className="truncate">{j.jobKey}</span>
                        </span>
                        <Badge variant="dot" size="sm" status={statusToBadge(j.status)}>
                          {statusLabel(j.status, t)}
                        </Badge>
                      </div>
                      <div className="dag-node-s">
                        {j.runnerId || "auto"} · {j.targetId} · {fmtDur(dur)}
                      </div>
                    </div>
                  );
                })}
              </div>
            ))}
          </div>
        </CardContent>
      )}
    </Card>
  );
}
