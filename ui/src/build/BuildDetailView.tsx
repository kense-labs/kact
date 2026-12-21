import { useEffect, useMemo, useRef, useState } from "react";
import {
  Badge,
  Button,
  Card,
  CardContent,
  CardHeader,
  CardTitle,
  Empty,
  EmptyActions,
  EmptyDescription,
  EmptyHeader,
  EmptyMedia,
  EmptyTitle,
  Input,
  KenseIcons,
  KensePageHeader,
  Switch,
  TabItem,
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
  Tabs,
  TabsList,
} from "@kense/ui";
import { CrossDagView } from "./CrossDagView";
import {
  apiGet,
  apiPost,
  fmtBytes,
  fmtDur,
  fmtTs,
  statusDotClass,
  statusLabel,
  statusToBadge,
  type ArtifactInfo,
  type BuildJob,
  type BuildLogLine,
  type BuildRun,
} from "./types";

interface BuildDetailViewProps {
  runId: number | null;
  ramHistory: Array<{ ts: number; usedMb: number; swapMb: number }>;
  onBack: () => void;
  onSelectRun: (id: number) => void;
  toast: (msg: string) => void;
  t: (zh: string, en: string) => string;
}

export function BuildDetailView({ runId, ramHistory, onBack, onSelectRun, toast, t }: BuildDetailViewProps) {
  const [run, setRun] = useState<BuildRun | null>(null);
  const [jobs, setJobs] = useState<BuildJob[]>([]);
  const [logs, setLogs] = useState<BuildLogLine[]>([]);
  const [artifacts, setArtifacts] = useState<ArtifactInfo[]>([]);
  const [selectedJob, setSelectedJob] = useState("");
  const [tab, setTab] = useState<"logs" | "timeline" | "artifacts" | "cli">("logs");

  const [logQ, setLogQ] = useState("");
  const [errorsOnly, setErrorsOnly] = useState(false);
  const [showTs, setShowTs] = useState(true);
  const [wrap, setWrap] = useState(true);
  const [follow, setFollow] = useState(true);
  const [sseLive, setSseLive] = useState(false);

  const logsRef = useRef<HTMLDivElement>(null);
  const lastSeqRef = useRef(0);
  const errCursorRef = useRef(-1);

  useEffect(() => {
    setLogs([]);
    setJobs([]);
    setRun(null);
    setSelectedJob("");
    lastSeqRef.current = 0;
    errCursorRef.current = -1;
    if (!runId) return;

    let cancelled = false;
    let es: EventSource | null = null;
    let pollTimer: number | undefined;

    const applySnapshot = (data: { run?: BuildRun; jobs?: BuildJob[]; logs?: BuildLogLine[] }) => {
      if (cancelled) return;
      if (data.run) setRun(data.run);
      if (data.jobs) setJobs(data.jobs);
      if (data.logs && data.logs.length > 0) {
        const added: BuildLogLine[] = [];
        for (const l of data.logs) {
          if (l.seq > lastSeqRef.current) {
            lastSeqRef.current = l.seq;
            added.push(l);
          }
        }
        if (added.length > 0) {
          setLogs((prev) => {
            const next = prev.concat(added);
            return next.length > 2000 ? next.slice(-1500) : next;
          });
        }
      }
    };

    const fetchOnce = async () => {
      try {
        const d = await apiGet<{ run?: BuildRun; jobs?: BuildJob[]; logs?: BuildLogLine[] }>(
          `/api/build/run?id=${runId}&after=${lastSeqRef.current}`,
        );
        applySnapshot(d);
      } catch {}
    };

    const fetchArts = async () => {
      try {
        const a = await apiGet<{ artifacts?: ArtifactInfo[] }>(`/api/artifacts?runId=${runId}`);
        if (!cancelled && a.artifacts) setArtifacts(a.artifacts);
      } catch {}
    };

    void fetchOnce();
    void fetchArts();

    // Connect SSE stream for live updates; falls back cleanly to polling
    if (typeof EventSource !== "undefined") {
      try {
        es = new EventSource(`/api/build/stream?id=${runId}&after=0`);
        es.addEventListener("snapshot", (ev) => {
          setSseLive(true);
          try {
            applySnapshot(JSON.parse((ev as MessageEvent).data));
          } catch {}
        });
        es.addEventListener("done", () => {
          setSseLive(false);
          es?.close();
        });
        es.onerror = () => {
          setSseLive(false);
        };
      } catch {}
    }

    pollTimer = window.setInterval(() => {
      if (!document.hidden) {
        void fetchOnce();
        void fetchArts();
      }
    }, 1500);

    return () => {
      cancelled = true;
      es?.close();
      window.clearInterval(pollTimer);
    };
  }, [runId]);

  const filteredLogs = useMemo(() => {
    const q = logQ.trim().toLowerCase();
    return logs.filter((l) => {
      if (selectedJob && l.job !== selectedJob) return false;
      const isErr = l.level === "error" || /error|fail|panic|fatal/i.test(l.line);
      if (errorsOnly && !isErr) return false;
      if (q && !l.line.toLowerCase().includes(q) && !l.job.toLowerCase().includes(q)) return false;
      return true;
    });
  }, [logs, selectedJob, errorsOnly, logQ]);

  const errorCount = useMemo(
    () => logs.filter((l) => (!selectedJob || l.job === selectedJob) && (l.level === "error" || /error|fail|panic|fatal/i.test(l.line))).length,
    [logs, selectedJob],
  );

  useEffect(() => {
    if (follow && logsRef.current) {
      logsRef.current.scrollTop = logsRef.current.scrollHeight;
    }
  }, [filteredLogs.length, follow]);

  const jumpNextError = () => {
    const el = logsRef.current;
    if (!el) return;
    const rows = Array.from(el.querySelectorAll<HTMLElement>(".ll.lv-error"));
    if (rows.length === 0) {
      toast(t("当前筛选下无错误行", "No error lines in current view"));
      return;
    }
    errCursorRef.current = (errCursorRef.current + 1) % rows.length;
    rows[errCursorRef.current].scrollIntoView({ block: "center", behavior: "smooth" });
  };

  const handleRetry = async () => {
    if (!run) return;
    try {
      const res = await apiPost<{ runId?: number }>("/api/build/retry", { id: run.id, dryRun: false });
      toast(t(`已重试失败节点，新任务 #${res.runId ?? run.id}`, `Retried failed jobs as run #${res.runId ?? run.id}`));
      if (res.runId) onSelectRun(res.runId);
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const handleCancel = async () => {
    if (!run) return;
    try {
      await apiPost("/api/build/cancel", { id: run.id });
      toast(t(`已发送取消信号给任务 #${run.id}`, `Cancel requested for run #${run.id}`));
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  if (!runId) {
    return (
      <Empty className="py-16">
        <EmptyHeader>
          <EmptyMedia><KenseIcons.flow size={28} /></EmptyMedia>
          <EmptyTitle>{t("尚未选择构建任务", "No Build Run Selected")}</EmptyTitle>
          <EmptyDescription>
            {t("在跨平台构建中心启动新任务或点击历史构建记录查看 DAG 与实时日志。", "Start a build or pick a run from the Build Center to inspect its DAG and live logs.")}
          </EmptyDescription>
        </EmptyHeader>
        <EmptyActions>
          <Button variant="primary" size="sm" leadingIcon={KenseIcons.arrowLeft} onClick={onBack}>
            {t("前往跨平台构建中心", "Go to Build Center")}
          </Button>
        </EmptyActions>
      </Empty>
    );
  }

  const runDur = run && run.finishedAtMs > run.startedAtMs ? run.finishedAtMs - run.startedAtMs : 0;
  const cliCmd = run
    ? `kact build start --project ${run.project} --version ${run.version} --ref ${run.gitRef} --mode ${run.mode} --targets ${run.targets} --concurrency ${run.concurrency}${run.runTests ? "" : " --no-test"}${run.codeSign ? " --sign" : ""}${run.autoRelease ? " --release" : ""}`
    : "";

  const maxJobEnd = Math.max(1, ...jobs.map((j) => (j.finishedAtMs > j.startedAtMs ? j.finishedAtMs - j.startedAtMs : 100)));

  // Build SVG sparkline for host RAM
  const sparkPts = ramHistory.slice(-24);
  const sparkPath = sparkPts
    .map((pt, i) => {
      const x = sparkPts.length > 1 ? (i / (sparkPts.length - 1)) * 320 : 160;
      const y = 76 - Math.min(1, pt.usedMb / 32768) * 68;
      return `${i === 0 ? "M" : "L"}${x.toFixed(1)},${y.toFixed(1)}`;
    })
    .join(" ");

  return (
    <div className="flex flex-col gap-4">
      <KensePageHeader
        title={
          <span className="inline-flex items-center gap-2.5 flex-wrap">
            <span>{run ? `${run.project} #${run.id}` : `Run #${runId}`}</span>
            {run && (
              <Badge variant="dot" size="sm" status={statusToBadge(run.status)}>
                {statusLabel(run.status, t)}
              </Badge>
            )}
            {sseLive && (
              <Badge variant="solid" size="sm" status="info">
                SSE Live
              </Badge>
            )}
          </span>
        }
        description={
          run
            ? `${run.version} · ${run.gitRef} · ${run.mode} · ${t("耗时", "Duration")} ${fmtDur(runDur)} · ${t("并发", "Concurrency")} ${run.concurrency}`
            : t("加载任务详情…", "Loading run details…")
        }
        extra={
          <div className="flex items-center gap-2">
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.arrowLeft} onClick={onBack}>
              {t("返回列表", "Back")}
            </Button>
            {run && (run.status === "failed" || run.status === "interrupted" || run.status === "cancelled") && (
              <Button variant="primary" size="sm" leadingIcon={KenseIcons.refresh} onClick={() => void handleRetry()}>
                {t("重试失败节点", "Retry Failed")}
              </Button>
            )}
            {run && (run.status === "running" || run.status === "queued") && (
              <Button variant="destructive" size="sm" leadingIcon={KenseIcons.stop} onClick={() => void handleCancel()}>
                {t("取消任务", "Cancel")}
              </Button>
            )}
          </div>
        }
      />

      {jobs.length > 0 && <CrossDagView jobs={jobs} selectedJob={selectedJob} onSelectJob={setSelectedJob} t={t} />}

      <div className="detail-split">
        {/* Left: Job & Step Tree */}
        <Card className="border border-border rounded-xl bg-surface-floating overflow-hidden flex flex-col">
          <CardHeader className="border-b border-border-subtle px-3.5 py-2.5">
            <CardTitle className="text-body font-semibold">
              {t(`任务节点 (${jobs.length})`, `Jobs (${jobs.length})`)}
            </CardTitle>
          </CardHeader>
          <CardContent className="p-2 flex flex-col gap-1 overflow-y-auto max-h-[460px]">
            <button
              type="button"
              className={`job-row${selectedJob === "" ? " active" : ""}`}
              onClick={() => setSelectedJob("")}
            >
              <span className="inline-flex items-center gap-2 truncate">
                <span className="sdot ok" />
                <span>{t("全部节点日志", "All Jobs")}</span>
              </span>
              <span className="font-mono text-label text-fg-subtle">{logs.length}</span>
            </button>
            {jobs.map((j) => {
              const dur = j.finishedAtMs > j.startedAtMs ? j.finishedAtMs - j.startedAtMs : 0;
              return (
                <button
                  key={j.jobKey}
                  type="button"
                  data-job-key={j.jobKey}
                  className={`job-row${selectedJob === j.jobKey ? " active" : ""}`}
                  onClick={() => setSelectedJob(j.jobKey)}
                >
                  <div className="min-w-0 flex-1">
                    <div className="flex items-center gap-2">
                      <span className={`sdot ${statusDotClass(j.status)}`} />
                      <span className="truncate font-medium">{j.jobKey}</span>
                    </div>
                    <div className="text-label text-fg-subtle font-mono pl-4 truncate">
                      S{j.stage} · {j.runnerId || "auto"}
                    </div>
                  </div>
                  <span className="font-mono text-label text-fg-subtle flex-none">{fmtDur(dur)}</span>
                </button>
              );
            })}
          </CardContent>
        </Card>

        {/* Right: 4-Tab Inspector */}
        <Card className="border border-border rounded-xl bg-surface-floating overflow-hidden flex flex-col">
          <div className="px-4 py-2 border-b border-border-subtle flex items-center justify-between gap-2 flex-wrap">
            <Tabs variant="underline" color="brand" value={tab} onValueChange={(v) => setTab(v as typeof tab)}>
              <TabsList>
                <TabItem value="logs" icon={KenseIcons.terminal} label={t("实时日志", "Live Logs")} />
                <TabItem value="timeline" icon={KenseIcons.activity} label={t("时间线与资源", "Timeline & RAM")} />
                <TabItem value="artifacts" icon={KenseIcons.package} label={`${t("产物", "Artifacts")} (${artifacts.length})`} />
                <TabItem value="cli" icon={KenseIcons.file} label={t("等效 CLI", "Equivalent CLI")} />
              </TabsList>
            </Tabs>
            <span className="font-mono text-label text-fg-subtle">
              {filteredLogs.length}/{logs.length} {t("行", "lines")}
            </span>
          </div>

          {tab === "logs" && (
            <div className="flex flex-col flex-1 min-h-0">
              <div className="logs-toolbar">
                <div className="flex items-center gap-2 flex-1 min-w-[200px]">
                  <Input
                    size="sm"
                    variant="outline"
                    className="max-w-xs bg-surface-floating"
                    placeholder={t("搜索日志关键字…", "Search logs…")}
                    value={logQ}
                    onChange={(e) => setLogQ(e.target.value)}
                  />
                  <Button
                    variant={errorsOnly ? "destructive" : "tertiary"}
                    size="xs"
                    onClick={() => setErrorsOnly((v) => !v)}
                  >
                    {t(`仅错误 (${errorCount})`, `Errors (${errorCount})`)}
                  </Button>
                  <Button variant="ghost" size="xs" onClick={jumpNextError}>
                    {t("下个错误", "Next Error")}
                  </Button>
                </div>
                <div className="flex items-center gap-2 flex-wrap">
                  <Switch checked={showTs} onCheckedChange={setShowTs} label={t("时间", "TS")} />
                  <Switch checked={wrap} onCheckedChange={setWrap} label={t("换行", "Wrap")} />
                  <Switch checked={follow} onCheckedChange={setFollow} label={t("跟随", "Follow")} />
                  <Button
                    variant="tertiary"
                    size="xs"
                    leadingIcon={KenseIcons.copy}
                    onClick={() => {
                      navigator.clipboard?.writeText(filteredLogs.map((l) => `[${l.job}] ${l.line}`).join("\n"));
                      toast(t("已复制当前日志", "Copied filtered logs"));
                    }}
                  >
                    {t("复制", "Copy")}
                  </Button>
                </div>
              </div>

              <div ref={logsRef} className={`logs-scroll${wrap ? "" : " nowrap"}${showTs ? "" : " no-ts"}`}>
                {filteredLogs.length === 0 ? (
                  <div className="py-12 text-center text-label text-fg-subtle">
                    {t("暂无匹配的构建日志", "No matching build logs")}
                  </div>
                ) : (
                  filteredLogs.map((l) => {
                    const isErr = l.level === "error" || /error|fail|panic|fatal/i.test(l.line);
                    const isWarn = !isErr && (l.level === "warn" || /warn/i.test(l.line));
                    const isOk = !isErr && !isWarn && (l.level === "ok" || /succeeded|passed|done/i.test(l.line));
                    return (
                      <div key={l.seq} className={`ll${isErr ? " lv-error" : isWarn ? " lv-warn" : isOk ? " lv-ok" : ""}`}>
                        <span className="ll-ts">{fmtTs(l.tsMs)}</span>
                        <span className="ll-job" title={l.job}>{l.job}</span>
                        <span className="ll-msg">{l.line}</span>
                      </div>
                    );
                  })
                )}
              </div>
            </div>
          )}

          {tab === "timeline" && (
            <div className="p-4 flex flex-col gap-5">
              <div>
                <div className="text-body font-semibold mb-2">{t("各架构构建时间线", "Per-Job Execution Timeline")}</div>
                <div className="flex flex-col gap-2">
                  {jobs.map((j) => {
                    const dur = j.finishedAtMs > j.startedAtMs ? j.finishedAtMs - j.startedAtMs : 0;
                    const pct = Math.max(4, Math.round((dur / maxJobEnd) * 100));
                    return (
                      <div key={j.jobKey} className="grid grid-cols-[150px_1fr_72px] items-center gap-3 text-label">
                        <span className="font-mono truncate">{j.jobKey}</span>
                        <div className="h-5 rounded-md bg-surface-base border border-border-subtle overflow-hidden">
                          <div
                            className="h-full transition-all"
                            style={{
                              width: `${pct}%`,
                              background:
                                j.status === "failed"
                                  ? "var(--danger-strong)"
                                  : j.status === "running"
                                    ? "var(--warning-strong)"
                                    : "var(--brand)",
                            }}
                          />
                        </div>
                        <span className="font-mono text-fg-subtle text-right">{fmtDur(dur)}</span>
                      </div>
                    );
                  })}
                </div>
              </div>

              <div>
                <div className="text-body font-semibold mb-2">
                  {t("宿主机内存曲线 (32 GiB Unified Memory)", "Host RAM Telemetry Sparkline (32 GiB)")}
                </div>
                <div className="p-3 rounded-xl border border-border-subtle bg-surface-base">
                  <svg viewBox="0 0 320 84" className="w-full h-24">
                    <line x1="0" y1="24" x2="320" y2="24" stroke="var(--warning-border)" strokeDasharray="4 4" />
                    {sparkPath && (
                      <path d={sparkPath} fill="none" stroke="var(--brand)" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" />
                    )}
                  </svg>
                  <div className="flex items-center justify-between text-label text-fg-subtle font-mono">
                    <span>{t(`采样点：${sparkPts.length}`, `Samples: ${sparkPts.length}`)}</span>
                    <span>
                      {sparkPts.length > 0
                        ? `${Math.round(sparkPts[sparkPts.length - 1].usedMb / 1024 * 10) / 10} GiB / 32 GiB · Swap ${sparkPts[sparkPts.length - 1].swapMb} MB`
                        : "—"}
                    </span>
                  </div>
                </div>
              </div>
            </div>
          )}

          {tab === "artifacts" && (
            <div className="p-3">
              {artifacts.length === 0 ? (
                <div className="py-10 text-center text-label text-fg-subtle">
                  {t("此构建任务尚未登记构建产物", "No artifacts registered for this run yet")}
                </div>
              ) : (
                <Table>
                  <TableHeader>
                    <TableRow>
                      <TableHead>{t("产物", "Artifact")}</TableHead>
                      <TableHead>{t("目标架构", "Target")}</TableHead>
                      <TableHead>{t("大小", "Size")}</TableHead>
                      <TableHead>SHA-256</TableHead>
                      <TableHead>{t("签名", "Sign")}</TableHead>
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {artifacts.map((a, idx) => (
                      <TableRow key={a.id} index={idx}>
                        <TableCell className="font-mono text-label">{a.name}</TableCell>
                        <TableCell><Badge variant="solid" size="sm" color="gray">{a.targetId}</Badge></TableCell>
                        <TableCell className="font-mono text-label">{fmtBytes(a.sizeBytes)}</TableCell>
                        <TableCell className="font-mono text-label text-fg-subtle">{a.sha256.slice(0, 12)}…</TableCell>
                        <TableCell><Badge variant="dot" size="sm" status={statusToBadge(a.signStatus)}>{a.signStatus}</Badge></TableCell>
                      </TableRow>
                    ))}
                  </TableBody>
                </Table>
              )}
            </div>
          )}

          {tab === "cli" && (
            <div className="p-4 flex flex-col gap-3">
              <div className="text-label text-fg-muted">
                {t("Web UI 与 CLI 共享同一套 Pure-K 控制面，可在终端直接复现此构建任务：", "Web UI and CLI share the exact same Pure-K engine. Reproduce this run directly in your terminal:")}
              </div>
              <pre className="code-pre">{cliCmd}</pre>
              <div>
                <Button
                  variant="tertiary"
                  size="sm"
                  leadingIcon={KenseIcons.copy}
                  onClick={() => {
                    navigator.clipboard?.writeText(cliCmd);
                    toast(t("已复制等效 CLI 命令", "Copied equivalent CLI command"));
                  }}
                >
                  {t("复制 CLI 命令", "Copy CLI Command")}
                </Button>
              </div>
            </div>
          )}
        </Card>
      </div>
    </div>
  );
}
