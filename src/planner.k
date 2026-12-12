namespace planner;

import std;
import os;
import .val;
import .yaml;
import .model;
import .schema;

struct Run {
    wf_id: i64 = -1,
    job_id: i64 = -1, // index into model::Store.jobs
}

struct Stage {
    run_start: i64 = 0,
    run_count: i64 = 0,
}

root struct Plan {
    stages: Stage[>..] = [],
    runs: Run[>..] = [],
}

fn load_workflows_from_path(p: val::Pool&, st: model::Store&, path: const u8[:], no_recurse: bool, strict: bool) -> i64[>..], u8[>..] {
    var wf_ids: i64[>..] = [];
    let abs = val::path_abs(path);
    let kind = stat_kind(abs, true);
    if kind == 0 {
        return wf_ids, str("cannot stat workflow path: ", abs);
    }

    var file_buf: u8[>..] = [];
    var file_off: i64[>..] = [];
    var file_len: i64[>..] = [];

    if kind == 1 {
        let o = file_buf.len;
        file_buf.append(abs);
        file_off.push(o);
        file_len.push(abs.len);
    } else if kind == 2 {
        // Walk directory (or shallow list_dir if no_recurse)
        var dir_buf: u8[>..] = [];
        var doff: i64[>..<] = [];
        var dlen: i64[>..<] = [];
        dir_buf.append(abs);
        doff.push(0);
        dlen.push(abs.len);

        while doff.len > 0 {
            let o = doff.pop();
            let l = dlen.pop();
            let dir = dir_buf[o..o + l];
            var listing: u8[>..] = [];
            if !list_dir(dir, listing) { continue; }
            var pos: i64 = 0;
            while pos < listing.len {
                var nl = pos;
                while nl < listing.len && listing[nl] != '\n' { nl += 1; }
                if nl > pos {
                    let name = listing[pos..nl];
                    let child = val::path_join(dir, name);
                    let ck = stat_kind(child, true);
                    if ck == 2 {
                        if !no_recurse {
                            let co = dir_buf.len;
                            dir_buf.append(child);
                            doff.push(co);
                            dlen.push(child.len);
                        }
                    } else if ck == 1 {
                        let ext = val::path_ext(name);
                        if ext == ".yml" || ext == ".yaml" {
                            let fo = file_buf.len;
                            file_buf.append(child);
                            file_off.push(fo);
                            file_len.push(child.len);
                        }
                    }
                }
                pos = nl + 1;
            }
        }
    }

    for i in file_off.len {
        let fpath = file_buf[file_off[i]..file_off[i] + file_len[i]];
        let fname = val::path_base(fpath);
        var content: u8[>..] = [];
        if !read_file(fpath, content) {
            return wf_ids, str("unable to read workflow file: ", fpath);
        }
        let root_id, yerr = yaml::parse(p, content);
        if yerr.len > 0 {
            if yerr == "EOF" {
                return wf_ids, str("unable to read workflow '", fname, "': file is empty: EOF");
            }
            return wf_ids, str("workflow is not valid. '", fname, "': ", yerr);
        }
        if strict {
            let serr = schema::validate_workflow_node(p, root_id, true);
            if serr.len > 0 {
                return wf_ids, str("workflow is not valid. '", fname, "': ", serr);
            }
        }
        let wf_id, merr = model::load_workflow(p, st, root_id, fname, fpath, strict);
        if merr.len > 0 {
            return wf_ids, str("workflow is not valid. '", fname, "': ", merr);
        }
        wf_ids.push(wf_id);
    }

    return wf_ids, str("");
}

// Build topological stages for a set of requested job indices in a single workflow.
fn create_stages_for_workflow(p: const val::Pool&, st: const model::Store&, wf_id: i64,
                              req_job_ids: i64[:], out_stages: Stage[>..]&, out_runs: Run[>..]&) -> u8[>..] {
    let wf = st.workflows[wf_id];
    // Collect closure of all needed jobs in this workflow
    var needed: bool[>..] = [];
    for i in wf.job_count { needed.push(false); }
    var queue: i64[>..<] = [];
    for jid in req_job_ids {
        let rel = jid - wf.job_start;
        if rel >= 0 && rel < wf.job_count && !needed[rel] {
            needed[rel] = true;
            queue.push(jid);
        }
    }
    while queue.len > 0 {
        let jid = queue.pop();
        let deps = model::job_needs(p, st.jobs[jid]);
        for dep in deps {
            let dep_jid = model::workflow_find_job(p, st, wf_id, val::sget(p, dep));
            if dep_jid >= 0 {
                let rel = dep_jid - wf.job_start;
                if !needed[rel] {
                    needed[rel] = true;
                    queue.push(dep_jid);
                }
            }
        }
    }

    var placed: bool[>..] = [];
    var remaining: i64 = 0;
    for i in wf.job_count {
        placed.push(false);
        if needed[i] { remaining += 1; }
    }

    while remaining > 0 {
        let rstart = out_runs.len;
        var stage_rel: i64[>..] = [];
        for rel in wf.job_count {
            if !needed[rel] || placed[rel] { continue; }
            let jid = wf.job_start + rel;
            let deps = model::job_needs(p, st.jobs[jid]);
            var ready = true;
            for dep in deps {
                let dep_jid = model::workflow_find_job(p, st, wf_id, val::sget(p, dep));
                if dep_jid < 0 {
                    ready = false;
                    break;
                }
                if !placed[dep_jid - wf.job_start] {
                    ready = false;
                    break;
                }
            }
            if ready {
                stage_rel.push(rel);
            }
        }
        if stage_rel.len == 0 {
            return str("unable to build dependency graph for ", val::sget(p, wf.name), " (", val::sget(p, wf.file), ")");
        }
        for rel in stage_rel {
            placed[rel] = true;
            remaining -= 1;
            out_runs.push(Run { wf_id: wf_id, job_id: wf.job_start + rel });
        }
        out_stages.push(Stage { run_start: rstart, run_count: out_runs.len - rstart });
    }
    return str("");
}

fn merge_stages_into_plan(plan: Plan&, new_stages: Stage[:], new_runs: Run[:]) {
    let max_s = if plan.stages.len > new_stages.len { plan.stages.len } else { new_stages.len };
    var merged_runs: Run[>..] = [];
    var merged_stages: Stage[>..] = [];
    for i in max_s {
        let rstart = merged_runs.len;
        if i < plan.stages.len {
            let stg = plan.stages[i];
            for k in stg.run_start..stg.run_start + stg.run_count {
                merged_runs.push(plan.runs[k]);
            }
        }
        if i < new_stages.len {
            let stg = new_stages[i];
            for k in stg.run_start..stg.run_start + stg.run_count {
                merged_runs.push(new_runs[k]);
            }
        }
        merged_stages.push(Stage { run_start: rstart, run_count: merged_runs.len - rstart });
    }
    plan.stages.clear();
    for s in merged_stages { plan.stages.push(s); }
    plan.runs.clear();
    for r in merged_runs { plan.runs.push(r); }
}

fn plan_event(p: const val::Pool&, st: const model::Store&, wf_ids: i64[:], event_name: const u8[:], plan: Plan&) -> u8[>..] {
    var last_err: u8[>..] = [];
    for wf_id in wf_ids {
        let wf = st.workflows[wf_id];
        let events = model::workflow_events(p, wf);
        if events.len == 0 { continue; }
        var matched = false;
        for e in events {
            if val::sget(p, e) == event_name { matched = true; break; }
        }
        if !matched { continue; }
        var req: i64[>..] = [];
        for j in wf.job_start..wf.job_start + wf.job_count { req.push(j); }
        var stgs: Stage[>..] = [];
        var rns: Run[>..] = [];
        let err = create_stages_for_workflow(p, st, wf_id, req[..], stgs, rns);
        if err.len > 0 {
            last_err.clear();
            last_err.append(err);
        } else {
            merge_stages_into_plan(plan, stgs[..], rns[..]);
        }
    }
    return last_err;
}

fn plan_job(p: const val::Pool&, st: const model::Store&, wf_ids: i64[:], job_name: const u8[:], plan: Plan&) -> u8[>..] {
    var last_err: u8[>..] = [];
    for wf_id in wf_ids {
        let jid = model::workflow_find_job(p, st, wf_id, job_name);
        if jid < 0 { continue; }
        var req: i64[>..] = [];
        req.push(jid);
        var stgs: Stage[>..] = [];
        var rns: Run[>..] = [];
        let err = create_stages_for_workflow(p, st, wf_id, req[..], stgs, rns);
        if err.len > 0 {
            last_err.clear();
            last_err.append(err);
        } else {
            merge_stages_into_plan(plan, stgs[..], rns[..]);
        }
    }
    return last_err;
}

fn plan_all(p: const val::Pool&, st: const model::Store&, wf_ids: i64[:], plan: Plan&) -> u8[>..] {
    var last_err: u8[>..] = [];
    for wf_id in wf_ids {
        let wf = st.workflows[wf_id];
        var req: i64[>..] = [];
        for j in wf.job_start..wf.job_start + wf.job_count { req.push(j); }
        var stgs: Stage[>..] = [];
        var rns: Run[>..] = [];
        let err = create_stages_for_workflow(p, st, wf_id, req[..], stgs, rns);
        if err.len > 0 {
            last_err.clear();
            last_err.append(err);
        } else {
            merge_stages_into_plan(plan, stgs[..], rns[..]);
        }
    }
    return last_err;
}

fn get_all_events(p: const val::Pool&, st: const model::Store&, wf_ids: i64[:]) -> val::Str[>..] {
    var out: val::Str[>..] = [];
    for wf_id in wf_ids {
        let events = model::workflow_events(p, st.workflows[wf_id]);
        for e in events {
            let es = val::sget(p, e);
            var dup = false;
            for prev in out {
                if val::sget(p, prev) == es { dup = true; break; }
            }
            if !dup { out.push(e); }
        }
    }
    sort(out) { a, b => compare(val::sget(p, a), val::sget(p, b)) < 0 };
    return out;
}
