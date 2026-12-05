import Foundation

/// The reporters the runners load for a run. Each writes one JSON line for each test
/// that begins and each that ends to the file `ORCHESTRATOR_RT_TESTS_EVENTS` names,
/// at once, so the pane follows the run as it goes. Go says it on its own (`-json`) and
/// cargo in its plain lines, which `CargoLines` reads.
///
/// A line: `{"e":"begin"|"end"|"error", "file", "title":[...], "line", "state", "ms",
/// "error":{"message","expected","actual","file","line","column","stack"},
/// "http":[{"method","url","status","statusText","request","response"}]}`.
public enum Reporters {
    public static let eventsVariable = "ORCHESTRATOR_RT_TESTS_EVENTS"

    /// Writes the reporter of a runner into the run's folder and gives its path.
    public static func write(_ kind: TestRunner.Kind, into folder: URL) throws -> URL? {
        let (name, body): (String, String)
        switch kind {
        case .vitest: (name, body) = ("vitest-reporter.mjs", vitest)
        case .jest: (name, body) = ("jest-reporter.cjs", jest)
        case .playwright: (name, body) = ("playwright-reporter.cjs", playwright)
        case .nodeTest: (name, body) = ("node-test-reporter.mjs", nodeTest)
        case .pytest: (name, body) = ("orchestrator_pytest.py", pytest)
        case .goTest, .cargoTest: return nil
        }
        let file = folder.appendingPathComponent(name)
        try Data(body.utf8).write(to: file)
        return file
    }

    static let put = #"""
    const __out = process.env.ORCHESTRATOR_RT_TESTS_EVENTS;
    const __fs = require('node:fs');
    function put(o) { if (!__out) return; try { __fs.appendFileSync(__out, JSON.stringify(o) + '\n'); } catch {} }
    function text(v) { if (v === undefined || v === null) return undefined; if (typeof v === 'string') return v; try { return JSON.stringify(v, null, 2); } catch { return String(v); } }
    function error(e) {
      if (!e) return undefined;
      return { message: String(e.message ?? e), expected: text(e.expected), actual: text(e.actual), stack: e.stack ?? e.stackStr, diff: e.diff,
        file: e.location?.file, line: e.location?.line, column: e.location?.column };
    }
    """#

    static let vitest = #"""
    import { createRequire } from 'node:module';
    const require = createRequire(import.meta.url);
    \#(put)
    function titles(t) {
      const names = [];
      for (let n = t; n && n.type !== 'module' && !n.filepath && n.name !== undefined; n = n.parent ?? n.suite) names.unshift(n.name);
      return names;
    }
    function fileOf(t) {
      if (t.module) return t.module.moduleId;
      for (let n = t; n; n = n.suite ?? n.file) { if (n.filepath) return n.filepath; if (n === n.file) break; }
      return t.file?.filepath;
    }
    function state(s) { return s === 'pass' || s === 'passed' ? 'passed' : s === 'fail' || s === 'failed' ? 'failed' : 'skipped'; }
    export default class OrchestratorReporter {
      ended = new Set(); begun = new Set(); errors = new Set();
      onInit(ctx) { this.ctx = ctx; }
      onTestCaseReady(t) { this.begin(t.id, fileOf(t), titles(t), t.location?.line); }
      onTestCaseResult(t) {
        const r = t.result(); const d = t.diagnostic?.();
        this.end(t.id, fileOf(t), titles(t), t.location?.line, state(r.state), d?.duration, r.errors?.[0]);
      }
      onTaskUpdate(packs) {
        const map = this.ctx?.state?.idMap; if (!map) return;
        for (const [id, result] of packs) {
          const t = map.get(id); if (!t || t.type !== 'test' && t.type !== 'custom') continue;
          if (!result || result.state === 'run') this.begin(id, fileOf(t), titles(t), t.location?.line);
          else if (result.state !== 'queued') this.end(id, fileOf(t), titles(t), t.location?.line, state(result.state), result.duration, result.errors?.[0]);
        }
      }
      onTestRunEnd(modules, unhandled) {
        for (const m of modules ?? []) for (const e of m.errors?.() ?? []) this.fail(m.moduleId, e);
        for (const e of unhandled ?? []) this.fail(undefined, e);
      }
      onFinished(files, errors) {
        const walk = (t) => {
          if (t.type === 'test' || t.type === 'custom') { if (!this.ended.has(t.id)) this.end(t.id, fileOf(t), titles(t), t.location?.line, state(t.result?.state ?? t.mode), t.result?.duration, t.result?.errors?.[0]); }
          for (const c of t.tasks ?? []) walk(c);
        };
        for (const f of files ?? []) {
          walk(f);
          if (f.result?.state === 'fail' && !(f.tasks ?? []).length) for (const e of f.result.errors ?? []) this.fail(f.filepath, e);
        }
        for (const e of errors ?? []) this.fail(undefined, e);
      }
      begin(id, file, title, line) { if (this.begun.has(id)) return; this.begun.add(id); put({ e: 'begin', file, title, line }); }
      end(id, file, title, line, s, ms, e) { if (this.ended.has(id)) return; this.ended.add(id); put({ e: 'end', file, title, line, state: s, ms, error: error(e) }); }
      fail(file, e) { const key = (file ?? '') + String(e?.message ?? e); if (this.errors.has(key)) return; this.errors.add(key); put({ e: 'error', file, error: error(e) }); }
    }
    """#

    static let jest = #"""
    \#(put)
    function details(a) {
      const d = (a.failureDetails ?? [])[0];
      const m = d?.matcherResult;
      const message = (a.failureMessages ?? [])[0];
      if (!d && !message) return undefined;
      return { message: m?.message ?? d?.message ?? message, expected: text(m?.expected), actual: text(m?.actual), stack: d?.stack ?? message };
    }
    class OrchestratorReporter {
      constructor() { this.ended = new Set(); }
      key(path, a) { return path + '\u0000' + [...(a.ancestorTitles ?? []), a.title].join('\u0000'); }
      onTestCaseStart(test, a) { put({ e: 'begin', file: test.path, title: [...(a.ancestorTitles ?? []), a.title], line: a.location?.line }); }
      onTestCaseResult(test, a) { this.ended.add(this.key(test.path, a)); this.result(test.path, a); }
      result(path, a) {
        const s = a.status === 'passed' ? 'passed' : a.status === 'failed' ? 'failed' : 'skipped';
        put({ e: 'end', file: path, title: [...(a.ancestorTitles ?? []), a.title], line: a.location?.line, state: s, ms: a.duration, error: s === 'failed' ? details(a) : undefined });
      }
      onTestResult(test, result) {
        for (const a of result.testResults ?? []) if (!this.ended.has(this.key(test.path, a))) this.result(test.path, a);
        if (result.testExecError) put({ e: 'error', file: test.path, error: error(result.testExecError) });
      }
      getLastError() {}
    }
    module.exports = OrchestratorReporter;
    """#

    static let playwright = #"""
    \#(put)
    const http = /^(?:→|->)\s*(GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS)\s+(\S+)/;
    const back = /^(?:←|<-)\s*(\d{3})\s*(.*)$/;
    function apiSteps(steps, into) {
      for (const s of steps ?? []) {
        const m = /^(GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS)\s+"?([^"\s]+)"?/.exec(s.title ?? '');
        if (m && (s.category === 'pw:api' || s.category === 'test.step' || !s.category)) into.push({ method: m[1], url: m[2] });
        apiSteps(s.steps, into);
      }
    }
    class OrchestratorReporter {
      constructor() { this.logs = new Map(); }
      printsToStdio() { return false; }
      title(test) { return test.titlePath().slice(3); }
      onTestBegin(test) { put({ e: 'begin', file: test.location.file, title: this.title(test), line: test.location.line }); }
      onStdErr(chunk, test) { this.log(chunk, test); }
      onStdOut(chunk, test) { this.log(chunk, test); }
      log(chunk, test) {
        if (!test) return;
        const lines = String(chunk).split('\n');
        const list = this.logs.get(test.id) ?? [];
        for (const raw of lines) {
          const line = raw.replace(/\u001b\[[0-9;]*m/g, '').replace(/^.*pw:api\s+/, '').trim();
          let m = http.exec(line);
          if (m) { list.push({ method: m[1], url: m[2] }); continue; }
          m = back.exec(line);
          if (m && list.length && list[list.length - 1].status === undefined) { list[list.length - 1].status = Number(m[1]); list[list.length - 1].statusText = m[2].replace(/\s*\+\d+(?:\.\d+)?(?:ms|s|m|h)$/, ''); }
        }
        this.logs.set(test.id, list);
      }
      onTestEnd(test, result) {
        const s = result.status === 'passed' ? 'passed' : result.status === 'skipped' ? 'skipped' : 'failed';
        let exchanges = this.logs.get(test.id) ?? [];
        if (!exchanges.length) apiSteps(result.steps, exchanges);
        const e = result.errors?.[0] ?? result.error;
        put({ e: 'end', file: test.location.file, title: this.title(test), line: test.location.line, state: s, ms: result.duration, error: s === 'failed' ? error(e) : undefined, http: exchanges });
      }
      onError(e) { put({ e: 'error', file: e?.location?.file, error: error(e) }); }
    }
    module.exports = OrchestratorReporter;
    """#

    static let nodeTest = #"""
    import { createRequire } from 'node:module';
    const require = createRequire(import.meta.url);
    \#(put)
    export default async function* orchestratorReporter(source) {
      const names = new Map();
      for await (const ev of source) {
        const d = ev.data ?? {};
        const file = d.file;
        const path = names.get(file) ?? [];
        if (ev.type === 'test:start') { path[d.nesting ?? 0] = d.name; path.length = (d.nesting ?? 0) + 1; names.set(file, path); }
        const title = [...path.slice(0, d.nesting ?? 0), d.name];
        if (d.details?.type === 'suite') continue;
        if (ev.type === 'test:start') put({ e: 'begin', file, title, line: d.line });
        else if (ev.type === 'test:pass' || ev.type === 'test:fail') {
          const s = ev.type === 'test:fail' ? 'failed' : d.skip || d.todo ? 'skipped' : 'passed';
          const raw = d.details?.error; const e = raw?.cause ?? raw;
          if (ev.type === 'test:fail' && raw?.failureType === 'testCodeFailure' && !d.name) continue;
          put({ e: 'end', file, title, line: d.line, state: s, ms: d.details?.duration_ms, error: s === 'failed' ? error(e) : undefined });
        }
      }
    }
    """#

    static let pytest = #"""
    import json, os

    _out = os.environ.get("ORCHESTRATOR_RT_TESTS_EVENTS")

    def _put(o):
        if not _out:
            return
        try:
            with open(_out, "a", encoding="utf-8") as f:
                f.write(json.dumps(o) + "\n")
        except Exception:
            pass

    def _split(nodeid):
        parts = nodeid.split("::")
        return parts[0], parts[1:]

    def pytest_runtest_logstart(nodeid, location):
        file, title = _split(nodeid)
        _put({"e": "begin", "file": file, "title": title, "line": (location[1] or 0) + 1 if location and location[1] is not None else None})

    def pytest_runtest_logreport(report):
        if report.when != "call" and not (report.when == "setup" and (report.failed or report.skipped)) and not (report.when == "teardown" and report.failed):
            return
        file, title = _split(report.nodeid)
        state = "passed" if report.passed else "skipped" if report.skipped else "failed"
        error = None
        if report.failed:
            crash = getattr(report.longrepr, "reprcrash", None)
            error = {"message": crash.message if crash else str(report.longrepr), "stack": report.longreprtext}
            if crash:
                error["file"] = str(crash.path)
                error["line"] = crash.lineno
        line = report.location[1] + 1 if report.location and report.location[1] is not None else None
        _put({"e": "end", "file": file, "title": title, "line": line, "state": state, "ms": report.duration * 1000, "error": error})

    def pytest_collectreport(report):
        if report.failed:
            _put({"e": "error", "file": report.nodeid or None, "error": {"message": report.longreprtext}})
    """#
}
