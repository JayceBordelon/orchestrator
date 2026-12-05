// The editor page: Monaco, driven only through messages. `EditorBridge` in the app is
// the other end and nothing else crosses. Every message is JSON with a version field.
// File contents are text and are never put into the page as HTML.
(function () {
  'use strict';

  var VERSION = 1;
  var STEPS = 16;

  var monaco = null, editor = null, compare = null;
  var files = new Map();
  var active = null;
  var ready = false;
  var config = { autosave: 1000, hold: 5600, wash: 2400, hunk: 400, panel: 220, quick: 120, rest: 1000, reduced: false, ease: [0.2, 0.7, 0.2, 1] };
  var follow = { on: true };
  var flag = { id: null, line: 0, name: '' };
  var typing = [];
  var washTimer = null;
  var measure = null;
  var registry = null;

  function post(type, body) {
    var message = { v: VERSION, type: type };
    if (body) { for (var key in body) { message[key] = body[key]; } }
    try { window.webkit.messageHandlers.orchestrator.postMessage(JSON.stringify(message)); } catch (error) { /* no app behind the page */ }
  }

  function log(text) { post('log', { text: String(text) }); }

  window.addEventListener('error', function (event) { log('error: ' + event.message + ' at ' + event.filename + ':' + event.lineno); });
  window.addEventListener('unhandledrejection', function (event) { log('rejection: ' + (event.reason && event.reason.message || event.reason)); });

  // MARK: The curve, the same one as the app's

  function ease(t) {
    // cubic-bezier(x1, y1, x2, y2), solved for x by bisection.
    var x1 = config.ease[0], y1 = config.ease[1], x2 = config.ease[2], y2 = config.ease[3];
    function at(a, b, s) { var u = 1 - s; return 3 * u * u * s * a + 3 * u * s * s * b + s * s * s; }
    var low = 0, high = 1, s = t;
    for (var i = 0; i < 20; i++) {
      s = (low + high) / 2;
      if (at(x1, x2, s) < t) { low = s; } else { high = s; }
    }
    return at(y1, y2, s);
  }

  // MARK: Theme

  var styleSheet = null;

  function setTheme(m) {
    monaco.editor.defineTheme('orchestrator', { base: m.dark ? 'vs-dark' : 'vs', inherit: false, rules: m.rules || [], colors: m.colors || {} });
    monaco.editor.setTheme('orchestrator');
    var root = document.documentElement.style;
    var marks = m.marks || {};
    for (var name in marks) { root.setProperty('--oc-' + name, marks[name]); }
    if (m.motion) {
      ['autosave', 'hold', 'wash', 'hunk', 'panel', 'quick', 'rest'].forEach(function (key) { if (typeof m.motion[key] === 'number') { config[key] = m.motion[key]; } });
      if (Array.isArray(m.motion.ease) && m.motion.ease.length === 4) { config.ease = m.motion.ease; }
      config.reduced = !!m.motion.reduced;
      root.setProperty('--oc-quick', config.quick + 'ms');
      root.setProperty('--oc-panel', config.panel + 'ms');
      root.setProperty('--oc-ease', 'cubic-bezier(' + config.ease.join(',') + ')');
      document.body.classList.toggle('reduced', config.reduced);
    }
    if (!styleSheet) {
      styleSheet = document.createElement('style');
      document.head.appendChild(styleSheet);
    }
    var rules = '';
    for (var step = 0; step < STEPS; step++) {
      rules += '.oc-s' + step + ' { --oc-step: ' + (1 - ease(step / STEPS)).toFixed(3) + '; }\n';
    }
    styleSheet.textContent = rules;
    if (m.font && editor) {
      var options = { fontFamily: m.font.family, fontSize: m.font.size, lineHeight: m.font.line };
      editor.updateOptions(options);
      if (compare) { compare.updateOptions(options); }
      fontOptions = options;
    }
    if (editor) { editor.updateOptions({ smoothScrolling: !config.reduced, cursorSmoothCaretAnimation: config.reduced ? 'off' : 'on' }); }
    return { ok: true };
  }

  var fontOptions = {};

  // MARK: Files

  function isDirty(file) { return file.model.getAlternativeVersionId() !== file.saved; }

  function open(m) {
    var file = files.get(m.id);
    var started = performance.now();
    if (!file) {
      var model = monaco.editor.createModel(m.text, undefined, monaco.Uri.file(m.path));
      file = {
        id: m.id, model: model, view: null, saved: model.getAlternativeVersionId(), dirty: false,
        washes: [], marks: [], seen: [], ours: false, timer: null, readOnly: !!m.readOnly
      };
      model.onDidChangeContent(function () { contentChanged(file); });
      files.set(m.id, file);
    }
    if (m.show !== false) { show({ id: m.id, line: m.line, focus: m.focus }); }
    return { ok: true, lines: file.model.getLineCount(), language: file.model.getLanguageId(), ms: performance.now() - started };
  }

  function show(m) {
    var file = files.get(m.id);
    if (!file) { return { ok: false, reason: 'closed' }; }
    endCompare();
    if (active !== file) {
      if (active) { active.view = editor.saveViewState(); }
      finishTyping();
      active = file;
      // Folding is found anew from every line after each change, which in a very
      // large file takes longer than a frame. There it is left out.
      var folds = file.model.getLineCount() <= foldingMost;
      // Without folding the gutter keeps the width that folding has, so the text
      // stands at the same place in every file.
      editor.updateOptions({ folding: folds, lineDecorationsWidth: folds ? decorationsWidth : decorationsWidth + foldWidth });
      editor.setModel(file.model);
      // Text in an encoding the app does not write is shown and can not be typed in.
      editor.updateOptions({ readOnly: file.readOnly });
      if (file.view) { editor.restoreViewState(file.view); }
      placeFlag(true);
    }
    if (typeof m.line === 'number') {
      var line = clampLine(file, m.line);
      editor.setPosition({ lineNumber: line, column: 1 });
      glideTo(line);
    }
    if (m.focus) { editor.focus(); }
    return { ok: true };
  }

  function close(m) {
    var file = files.get(m.id);
    if (!file) { return { ok: true }; }
    if (file.timer) { clearTimeout(file.timer); }
    if (active === file) {
      finishTyping();
      endCompare();
      active = null;
      editor.setModel(null);
    }
    if (flag.id === file.id) { flag.id = null; placeFlag(true); }
    file.model.dispose();
    files.delete(m.id);
    return { ok: true };
  }

  function clampLine(file, line) { return Math.min(Math.max(1, line), file.model.getLineCount()); }

  function contentChanged(file) {
    if (file.ours) { return; }
    var dirty = isDirty(file);
    if (dirty !== file.dirty) {
      file.dirty = dirty;
      post('dirty', { id: file.id, dirty: dirty });
    }
    busy = performance.now();
    file.typed = busy;
    if (measure && measure.key !== null) {
      var pressed = measure.key, tick = measure.tick;
      measure.key = null;
      measure.handled.push(busy - pressed);
      requestAnimationFrame(function (now) {
        if (!measure) { return; }
        measure.keys.push(now - pressed);
        measure.waited.push(measure.tick - tick);
      });
    }
    if (file.timer) { clearTimeout(file.timer); }
    if (dirty && config.autosave > 0) {
      file.timer = setTimeout(function () { file.timer = null; save(file, 'idle'); }, config.autosave);
    }
  }

  // His text goes to the app, which writes it. It is clean again when the app says so.
  function save(file, why) {
    if (!isDirty(file) && why === 'idle') { return; }
    post('save', { id: file.id, text: file.model.getValue(), version: file.model.getAlternativeVersionId(), why: why });
  }

  function saved(m) {
    var file = files.get(m.id);
    if (!file) { return { ok: false, reason: 'closed' }; }
    file.saved = m.version;
    var dirty = isDirty(file);
    if (dirty !== file.dirty) {
      file.dirty = dirty;
      post('dirty', { id: file.id, dirty: dirty });
    }
    return { ok: true, dirty: dirty };
  }

  // MARK: An agent's change

  // Hunks are in lines of the text before the change, in order, never overlapping:
  // { start, remove, lines }. A model's lines are the text split at its line ends.
  function apply(m) {
    var file = files.get(m.id);
    if (!file) { return { ok: false, reason: 'closed' }; }
    if (window.__ocOff && window.__ocOff.apply) { return { ok: true, ms: 0, last: 1, lines: file.model.getLineCount() }; }
    if (isDirty(file) && !m.force) { return { ok: false, reason: 'dirty' }; }
    var model = file.model;
    if (typeof m.base === 'number' && m.base !== model.getLineCount()) { return { ok: false, reason: 'stale' }; }
    var began = performance.now();
    var edits = m.edits || [];
    var count = model.getLineCount();
    var eol = model.getEOL();
    var operations = [];
    for (var i = 0; i < edits.length; i++) {
      var edit = edits[i], start = edit.start, remove = edit.remove, lines = edit.lines || [];
      if (start < 0 || remove < 0 || start + remove > count) { return { ok: false, reason: 'stale' }; }
      var range, text;
      if (remove > 0 && lines.length > 0) {
        range = new monaco.Range(start + 1, 1, start + remove, model.getLineMaxColumn(start + remove));
        text = lines.join(eol);
      } else if (remove === 0) {
        if (lines.length === 0) { continue; }
        if (start < count) {
          range = new monaco.Range(start + 1, 1, start + 1, 1);
          text = lines.join(eol) + eol;
        } else {
          range = new monaco.Range(count, model.getLineMaxColumn(count), count, model.getLineMaxColumn(count));
          text = eol + lines.join(eol);
        }
      } else if (start + remove < count) {
        range = new monaco.Range(start + 1, 1, start + remove + 1, 1);
        text = '';
      } else if (start > 0) {
        range = new monaco.Range(start, model.getLineMaxColumn(start), count, model.getLineMaxColumn(count));
        text = '';
      } else {
        range = new monaco.Range(1, 1, count, model.getLineMaxColumn(count));
        text = '';
      }
      operations.push({ range: range, text: text, forceMoveMarkers: false });
    }
    var isActive = active === file && !comparing;
    var top = 0, first = 1, removedText = [];
    if (isActive) {
      finishTyping();
      top = editor.getScrollTop();
      var visible = editor.getVisibleRanges();
      first = visible.length ? visible[0].startLineNumber : 1;
      if (m.animate && !config.reduced) {
        for (var k = 0; k < edits.length; k++) {
          if (edits[k].remove > 0) { removedText.push(model.getValueInRange(new monaco.Range(edits[k].start + 1, 1, edits[k].start + Math.min(edits[k].remove, 40), model.getLineMaxColumn(edits[k].start + Math.min(edits[k].remove, 40))))); } else { removedText.push(null); }
        }
      }
    }
    // The lines that come and go above what he sees move his view by as much.
    var above = 0;
    for (var j = 0; j < edits.length; j++) {
      if (edits[j].start + edits[j].remove < first) { above += (edits[j].lines || []).length - edits[j].remove; }
    }
    var clean = !isDirty(file);
    file.ours = true;
    if (model.canUndo() || model.canRedo()) {
      // He has typed in this file: the change is one step of its history, under which
      // his own steps stay.
      model.pushStackElement();
      model.pushEditOperations(null, operations, function () { return null; });
      model.pushStackElement();
    } else {
      // A file he never typed in keeps no history of what agents write. It would grow
      // for as long as they work.
      model.applyEdits(operations);
    }
    file.ours = false;
    // Forced over his text (he took theirs): what is here now is what is on disk.
    if (clean || m.force) { file.saved = model.getAlternativeVersionId(); }
    if (m.force && file.dirty) {
      file.dirty = false;
      if (file.timer) { clearTimeout(file.timer); file.timer = null; }
      post('dirty', { id: file.id, dirty: false });
    }
    if (isActive && above !== 0) {
      editor.setScrollTop(Math.max(0, top + above * editor.getOption(monaco.editor.EditorOption.lineHeight)), 1);
    }
    // Where the new lines are now.
    var delta = 0, washed = [], hunks = [], last = 1, begins = 0;
    for (var h = 0; h < edits.length; h++) {
      var added = (edits[h].lines || []).length, from = edits[h].start + delta + 1;
      if (added > 0) {
        washed.push({ from: from, to: from + added - 1 });
        last = from + added - 1;
      } else {
        last = clampLine(file, from);
      }
      if (!begins) { begins = clampLine(file, from); }
      hunks.push({ from: from, added: added, removed: removedText[h] || null, who: m.agent ? String(m.agent) : null });
      delta += added - edits[h].remove;
    }
    // The flag stands at the last line of the change that has text.
    last = settle(file, last, hunks.length ? clampLine(file, hunks[hunks.length - 1].from) : last);
    file.span = { from: begins || last, to: last };
    var off = window.__ocOff || {};
    if (!off.wash) { wash(file, washed, hunks); }
    if (off.flag) { m.agent = null; }
    if (off.animate) { m.animate = false; }
    if (m.agent) {
      flag.id = file.id;
      flag.line = last;
      flag.name = String(m.agent);
      if (isActive) { placeFlag(false); }
    }
    if (isActive) {
      if (m.follow && mayFollow()) { glideSpan(file.span.from, last); }
      if (m.animate && !config.reduced) { animate(file, hunks); }
    }
    var took = performance.now() - began;
    if (measure) { measure.applies.push(took); }
    return { ok: true, ms: took, first: file.span.from, last: last, lines: model.getLineCount() };
  }

  // A change that ends with an empty line has its flag at the line before it.
  function settle(file, line, floor) {
    line = clampLine(file, line);
    while (line > floor && file.model.getLineLength(line) === 0) { line -= 1; }
    return line;
  }

  // The whole text at once, where hunks do not fit what is here.
  function replace(m) {
    var file = files.get(m.id);
    if (!file) { return { ok: false, reason: 'closed' }; }
    if (isDirty(file) && !m.force) { return { ok: false, reason: 'dirty' }; }
    var model = file.model;
    file.ours = true;
    model.pushStackElement();
    model.pushEditOperations(null, [{ range: model.getFullModelRange(), text: m.text }], function () { return null; });
    model.pushStackElement();
    file.ours = false;
    file.saved = model.getAlternativeVersionId();
    if (file.dirty) {
      file.dirty = false;
      post('dirty', { id: file.id, dirty: false });
    }
    if (file.timer) { clearTimeout(file.timer); file.timer = null; }
    return { ok: true, lines: model.getLineCount() };
  }

  // MARK: The wash on what changed, and the marks beside it

  function washOptions(step) {
    return { isWholeLine: true, className: 'oc-wash oc-s' + step, linesDecorationsClassName: 'oc-changed oc-s' + step };
  }

  function wash(file, ranges, hunks) {
    var model = file.model;
    var fresh = ranges.map(function (range) {
      return { range: new monaco.Range(range.from, 1, range.to, 1), options: washOptions(0) };
    });
    if (fresh.length) {
      file.washes.push({ ids: model.deltaDecorations([], fresh), born: performance.now(), step: 0 });
    }
    mark(file, hunks);
    if (!washTimer && file.washes.length) { washTimer = setTimeout(tick, config.wash / STEPS); }
  }

  // What changed since he looked stays marked beside the line, quietly: a bar beside
  // lines that came or changed, a notch where lines went. Marks that touch are one,
  // so a file an agent writes for an hour has few of them, and each says who wrote.
  function markOptions(entry) {
    var words = entry.cut ? (entry.who ? entry.who + ' removed lines here' : 'Lines were removed here') : (entry.who ? entry.who + ' changed this' : 'Changed since you looked');
    return { isWholeLine: true, linesDecorationsClassName: entry.cut ? 'oc-seen oc-cut' : 'oc-seen', linesDecorationsTooltip: words, zIndex: -1 };
  }

  function markEntries(file) {
    var out = [];
    file.marks.forEach(function (held) {
      var range = file.model.getDecorationRange(held.id);
      if (range) { out.push({ from: range.startLineNumber, to: range.endLineNumber, cut: held.cut, who: held.who }); }
    });
    return out;
  }

  function setMarks(file, entries) {
    entries.sort(function (a, b) { return a.from - b.from; });
    var merged = [];
    entries.forEach(function (entry) {
      var before = merged[merged.length - 1];
      if (before && entry.from <= before.to + 1 && before.who === entry.who && !before.cut && !entry.cut) {
        before.to = Math.max(before.to, entry.to);
      } else if (before && before.cut && !entry.cut && entry.from <= before.from) {
        // Lines went and others came in their place: one mark of a change.
        merged[merged.length - 1] = entry;
      } else if (before && entry.cut && entry.from >= before.from && entry.from <= before.to) {
        // A notch inside a marked change says nothing more.
      } else {
        merged.push({ from: entry.from, to: entry.to, cut: entry.cut, who: entry.who });
      }
    });
    if (merged.length > marksMost) { merged = merged.slice(merged.length - marksMost); }
    var ids = file.model.deltaDecorations(file.marks.map(function (held) { return held.id; }), merged.map(function (entry) {
      return { range: new monaco.Range(entry.from, 1, entry.to, 1), options: markOptions(entry) };
    }));
    file.marks = merged.map(function (entry, index) { return { id: ids[index], cut: entry.cut, who: entry.who }; });
  }

  function mark(file, hunks) {
    var entries = markEntries(file);
    hunks.forEach(function (hunk) {
      var from = clampLine(file, hunk.from);
      var to = hunk.added > 0 ? hunk.from + hunk.added - 1 : from;
      // What is written over what was marked takes its place.
      entries = entries.filter(function (entry) { return entry.to < from || entry.from > to || (entry.cut !== (hunk.added === 0) && entry.from !== from); });
      entries.push({ from: from, to: to, cut: hunk.added === 0, who: hunk.who || null });
    });
    setMarks(file, entries);
  }

  function nameMarks(file, span, name) {
    var entries = markEntries(file), changed = false;
    entries.forEach(function (entry) {
      if (!entry.who && entry.to >= span.from && entry.from <= span.to + 1) { entry.who = name; changed = true; }
    });
    if (changed) { setMarks(file, entries); }
  }

  function tick() {
    washTimer = null;
    var now = performance.now(), left = 0;
    files.forEach(function (file) {
      file.washes = file.washes.filter(function (batch) {
        var age = now - batch.born - config.hold;
        var step = age <= 0 ? 0 : Math.floor(age / (config.wash / STEPS));
        if (step >= STEPS) {
          file.model.deltaDecorations(batch.ids, []);
          return false;
        }
        if (step !== batch.step) {
          batch.step = step;
          var next = [];
          batch.ids.forEach(function (id) {
            var range = file.model.getDecorationRange(id);
            if (range) { next.push({ range: range, options: washOptions(step) }); }
          });
          batch.ids = file.model.deltaDecorations(batch.ids, next);
        }
        return true;
      });
      left += file.washes.length;
    });
    if (left > 0) { washTimer = setTimeout(tick, config.wash / STEPS); }
  }

  function seen(m) {
    var file = files.get(m.id);
    if (!file) { return { ok: false, reason: 'closed' }; }
    file.model.deltaDecorations(file.marks.map(function (held) { return held.id; }), []);
    file.marks = [];
    return { ok: true };
  }

  // MARK: Lines that type in, and lines that fade out

  function animate(file, hunks) {
    var visible = editor.getVisibleRanges();
    if (!visible.length) { return; }
    var top = visible[0].startLineNumber, bottom = visible[visible.length - 1].endLineNumber;
    var model = file.model;
    hunks.forEach(function (hunk) {
      var to = hunk.from + Math.max(hunk.added, 1) - 1;
      if (to < top || hunk.from > bottom) { return; }
      if (hunk.removed !== null) { ghost(hunk.from, hunk.removed); }
      if (hunk.added === 0) { return; }
      var end = Math.min(to, bottom);
      var begin = model.getOffsetAt({ lineNumber: hunk.from, column: 1 });
      var finish = model.getOffsetAt({ lineNumber: end, column: model.getLineMaxColumn(end) });
      if (finish <= begin) { return; }
      typing.push({
        file: file, begin: begin, finish: finish, born: performance.now(),
        length: Math.min(config.hunk, Math.max(config.quick, (finish - begin) * 4)), ids: [], version: model.getVersionId()
      });
    });
    if (typing.length) { requestAnimationFrame(type); }
  }

  function type(now) {
    typing = typing.filter(function (run) {
      var model = run.file.model;
      var t = (now - run.born) / run.length;
      if (t >= 1 || run.file !== active || model.isDisposed() || model.getVersionId() !== run.version) {
        if (!model.isDisposed()) { model.deltaDecorations(run.ids, []); }
        return false;
      }
      var at = run.begin + Math.floor((run.finish - run.begin) * ease(Math.max(t, 0)));
      var from = model.getPositionAt(at), to = model.getPositionAt(run.finish);
      run.ids = model.deltaDecorations(run.ids, [{
        range: new monaco.Range(from.lineNumber, from.column, to.lineNumber, to.column), options: { inlineClassName: 'oc-untyped' }
      }]);
      return true;
    });
    if (typing.length) { requestAnimationFrame(type); }
  }

  function finishTyping() {
    typing.forEach(function (run) { if (!run.file.model.isDisposed()) { run.file.model.deltaDecorations(run.ids, []); } });
    typing = [];
    var ghosts = document.querySelectorAll('.oc-gone');
    for (var i = 0; i < ghosts.length; i++) { ghosts[i].remove(); }
  }

  // What went stands over its place for a moment and fades. Nothing is laid out anew.
  function ghost(line, text) {
    var place = editor.getScrolledVisiblePosition({ lineNumber: clampLine(active, line), column: 1 });
    if (!place) { return; }
    var layout = editor.getLayoutInfo();
    var node = document.createElement('div');
    node.className = 'oc-gone';
    node.textContent = text;
    node.style.position = 'absolute';
    node.style.top = place.top + 'px';
    node.style.left = layout.contentLeft + 'px';
    node.style.width = layout.contentWidth + 'px';
    if (fontOptions.fontSize) {
      node.style.fontFamily = fontOptions.fontFamily;
      node.style.fontSize = fontOptions.fontSize + 'px';
      node.style.lineHeight = fontOptions.lineHeight + 'px';
    }
    document.getElementById('over').appendChild(node);
    node.addEventListener('animationend', function () { node.remove(); });
    setTimeout(function () { node.remove(); }, config.panel + 100);
  }

  // MARK: The flag of who wrote last

  function placeFlag(still) {
    var node = document.getElementById('flag');
    if (!editor || !active || comparing || flag.id !== active.id) {
      node.classList.remove('shown');
      return;
    }
    var line = clampLine(active, flag.line);
    var visible = editor.getVisibleRanges();
    var inside = visible.some(function (range) { return line >= range.startLineNumber && line <= range.endLineNumber; });
    var place = inside ? editor.getScrolledVisiblePosition({ lineNumber: line, column: active.model.getLineMaxColumn(line) }) : null;
    if (!place) {
      node.classList.remove('shown');
      return;
    }
    if (node.textContent !== flag.name) { node.textContent = flag.name; }
    var layout = editor.getLayoutInfo();
    var most = layout.width - layout.verticalScrollbarWidth - node.offsetWidth - 16;
    var x = Math.max(layout.contentLeft, Math.min(place.left + 16, most));
    node.classList.toggle('still', !!still || config.reduced || !node.classList.contains('shown'));
    node.style.transform = 'translate(' + Math.round(x) + 'px,' + Math.round(place.top) + 'px)';
    node.classList.add('shown');
  }

  // Who wrote is known a moment after the change: the flag comes then.
  function setFlag(m) {
    var file = files.get(m.id);
    if (!file) { return { ok: false, reason: 'closed' }; }
    flag.id = file.id;
    var span = file.span && m.line >= file.span.from && m.line <= file.span.to + 1 ? file.span : null;
    flag.line = span ? settle(file, m.line, span.from) : clampLine(file, m.line);
    flag.name = String(m.name);
    // The marks of the change that had no name yet are this one's.
    if (span) { nameMarks(file, span, flag.name); }
    if (active === file && !comparing) {
      placeFlag(false);
      if (m.follow && mayFollow()) { if (span) { glideSpan(span.from, flag.line); } else { glideTo(flag.line); } }
    }
    return { ok: true };
  }

  function clearFlag() {
    flag.id = null;
    placeFlag(true);
    return { ok: true };
  }

  // MARK: Following

  function setFollow(m) {
    follow.on = !!m.on;
    return { ok: true };
  }

  // Following is never switched off by what he does in the editor. His hand wins
  // over a glide on its way, and after his wheel or click the view is his for a
  // moment: the next change that lands after it is gone to again.
  var hand = -Infinity, handSaid = -Infinity;

  function pause(why) {
    stopGlide();
    var now = performance.now();
    if (why !== 'key') { hand = now; }
    // The app hears of his hand, at most twice a second: it does not take the editor
    // to another file while he is at work in this one.
    if (now - handSaid >= 500) { handSaid = now; post('hand', { why: why }); }
  }

  function mayFollow() {
    return follow.on && performance.now() - hand >= config.rest;
  }

  // MARK: Gliding to a line

  // Following goes to a line that is out of view on the app's curve in the time of a
  // panel, as everything else moves. Monaco's own smooth scroll has a curve and a time
  // of its own. A line in view already is not moved to, and with motion reduced the
  // view is there at once.
  var glide = null, lastGlide = null;

  function stopGlide() {
    if (glide) { cancelAnimationFrame(glide.frame); glide = null; }
  }

  function glideTo(line) {
    if (!active) { return false; }
    line = clampLine(active, line);
    var visible = editor.getVisibleRanges();
    var inside = visible.some(function (range) { return line >= range.startLineNumber && line <= range.endLineNumber; });
    if (inside) { return false; }
    var layout = editor.getLayoutInfo();
    var height = editor.getOption(monaco.editor.EditorOption.lineHeight);
    return glideTop(editor.getTopForLineNumber(line) - layout.height / 2 + height / 2, line);
  }

  // To a change of several lines. One that fits is brought into view whole, in the
  // middle. One larger than the view is shown from its start, with two lines before.
  function glideSpan(first, last) {
    if (!active) { return false; }
    first = clampLine(active, first);
    last = clampLine(active, Math.max(first, last));
    if (first === last) { return glideTo(last); }
    var layout = editor.getLayoutInfo();
    var height = editor.getOption(monaco.editor.EditorOption.lineHeight);
    var top = editor.getTopForLineNumber(first), bottom = editor.getTopForLineNumber(last) + height;
    var at = glide ? glide.to : editor.getScrollTop();
    if (top >= at && bottom <= at + layout.height) { return false; }
    var fits = bottom - top <= layout.height - 4 * height;
    // Its start is in the upper half already: as much of it as fits is in view.
    if (!fits && top >= at && top <= at + layout.height / 2) { return false; }
    return glideTop(fits ? top - (layout.height - (bottom - top)) / 2 : top - 2 * height, first);
  }

  function glideTop(wanted, line) {
    var layout = editor.getLayoutInfo();
    var most = Math.max(0, editor.getScrollHeight() - layout.height);
    var to = Math.round(Math.min(most, Math.max(0, wanted)));
    var from = glide ? glide.at : editor.getScrollTop();
    stopGlide();
    // A way of many screens is not flown over: the view starts two screens before
    // its end and comes in from there, so the eye sees it arrive and no blur.
    var far = layout.height * 2, leapt = false;
    if (!config.reduced && Math.abs(to - from) > far) {
      from = to - (to > from ? far : -far);
      editor.setScrollTop(from, 1);
      leapt = true;
    }
    lastGlide = { line: line, from: from, to: to, duration: config.reduced ? 0 : config.panel, ease: config.ease.slice(), frames: [], leapt: leapt };
    if (config.reduced || Math.abs(to - from) < 1) {
      editor.setScrollTop(to, 1);
      lastGlide.frames.push(to);
      return true;
    }
    if (leapt) { arrive(); }
    var began = null, record = lastGlide;
    glide = { at: from, to: to, frame: 0 };
    function step(now) {
      if (began === null) { began = now; }
      // Tests hold it at a share of its time to look at the frame in the middle.
      var held = typeof window.__ocHeld === 'number';
      var t = held ? window.__ocHeld : Math.min((now - began) / config.panel, 1);
      var at = from + (to - from) * ease(t);
      editor.setScrollTop(at, 1);
      record.frames.push(Math.round(editor.getScrollTop()));
      if ((t < 1 || held) && glide) { glide.at = at; glide.frame = requestAnimationFrame(step); } else { glide = null; }
    }
    glide.frame = requestAnimationFrame(step);
    return true;
  }

  // The text comes up from a little less than full strength while it arrives.
  function arrive() {
    var node = document.getElementById('stage');
    node.classList.remove('oc-arrive');
    void node.offsetWidth;
    node.classList.add('oc-arrive');
  }

  function reveal(m) {
    var file = files.get(m.id);
    if (!file || file !== active) { return { ok: false, reason: 'closed' }; }
    var line = clampLine(file, m.line);
    glideTo(line);
    if (m.select) { editor.setPosition({ lineNumber: line, column: 1 }); }
    return { ok: true };
  }

  // MARK: What changed since he looked

  var comparing = false, compareModels = null;

  function showCompare(m) {
    var file = files.get(m.id);
    if (!file) { return { ok: false, reason: 'closed' }; }
    if (!compare) {
      compare = monaco.editor.createDiffEditor(document.getElementById('compare'), Object.assign({
        automaticLayout: true, readOnly: false, originalEditable: false, renderSideBySide: true, minimap: { enabled: false },
        // Side by side down to a narrow editor, and nothing in the gutter that asks to be pressed.
        useInlineViewWhenSpaceIsLimited: true, renderSideBySideInlineBreakpoint: 520, renderMarginRevertIcon: false, renderIndicators: false, renderGutterMenu: false,
        lineNumbersMinChars: 5, lineDecorationsWidth: decorationsWidth,
        scrollBeyondLastLine: false, renderOverviewRuler: false, contextmenu: false
      }, fontOptions));
    }
    endCompare();
    var original = monaco.editor.createModel(m.original, file.model.getLanguageId());
    compareModels = original;
    compare.setModel({ original: original, modified: file.model });
    comparing = true;
    // Whose text each side is, in words over it.
    document.getElementById('side-left').textContent = String(m.left || '');
    document.getElementById('side-right').textContent = String(m.right || '');
    document.body.classList.toggle('theirs', !!m.theirs);
    document.body.classList.toggle('labeled', !!(m.left || m.right));
    document.body.classList.add('comparing');
    placeFlag(true);
    compare.getModifiedEditor().focus();
    return { ok: true };
  }

  function endCompare() {
    if (!comparing) { return { ok: true }; }
    comparing = false;
    document.body.classList.remove('comparing');
    document.body.classList.remove('theirs');
    document.body.classList.remove('labeled');
    compare.setModel(null);
    if (compareModels) { compareModels.dispose(); compareModels = null; }
    if (active) { editor.focus(); }
    return { ok: true };
  }

  // MARK: What the app can ask

  function state(m) {
    var file = m && m.id ? files.get(m.id) : active;
    if (!file) { return { ok: true, active: null, ready: ready }; }
    var model = file.model;
    var decorations = model.getAllDecorations().filter(function (d) {
      var o = d.options;
      return /oc-/.test((o.className || '') + (o.linesDecorationsClassName || '') + (o.inlineClassName || ''));
    }).map(function (d) {
      return {
        from: d.range.startLineNumber, to: d.range.endLineNumber,
        line: d.options.className || null, margin: d.options.linesDecorationsClassName || null, inline: d.options.inlineClassName || null
      };
    });
    var isActive = file === active;
    var selection = isActive ? editor.getSelection() : null;
    var visible = isActive ? editor.getVisibleRanges() : [];
    var node = document.getElementById('flag');
    return {
      ok: true, ready: ready, active: active ? active.id : null, id: file.id, text: model.getValue(), lines: model.getLineCount(),
      language: model.getLanguageId(), dirty: isDirty(file), version: model.getAlternativeVersionId(), eol: model.getEOL(),
      canUndo: model.canUndo(), canRedo: model.canRedo(),
      scrollTop: isActive ? editor.getScrollTop() : null,
      firstLine: visible.length ? visible[0].startLineNumber : null, lastLine: visible.length ? visible[visible.length - 1].endLineNumber : null,
      selection: selection ? [selection.startLineNumber, selection.startColumn, selection.endLineNumber, selection.endColumn] : null,
      decorations: decorations, follow: follow.on, comparing: comparing, glide: lastGlide, gliding: !!glide, original: comparing && compareModels ? compareModels.getValue() : null,
      sides: comparing ? [document.getElementById('side-left').textContent, document.getElementById('side-right').textContent] : null,
      sideBySide: comparing ? document.querySelector('#compare .monaco-diff-editor.side-by-side') !== null : null,
      contentLeft: isActive ? editor.getLayoutInfo().contentLeft : null, span: file.span || null,
      marks: file.marks.map(function (held) { var r = model.getDecorationRange(held.id); return r ? { from: r.startLineNumber, to: r.endLineNumber, cut: held.cut, who: held.who } : null; }),
      flag: flag.id === file.id ? { line: flag.line, name: flag.name, shown: node.classList.contains('shown'), text: node.textContent } : null,
      focused: isActive ? editor.hasTextFocus() : false, open: Array.from(files.keys())
    };
  }

  function text(m) {
    var file = files.get(m.id);
    if (!file) { return { ok: false, reason: 'closed' }; }
    return { ok: true, text: file.model.getValue(), version: file.model.getAlternativeVersionId(), dirty: isDirty(file) };
  }

  // Every color Monaco knows, what it draws with now, and which of them the theme
  // of the app did not name (those would be Monaco's own defaults).
  function colors() {
    var theme = editor._themeService.getColorTheme();
    var ids = registry ? registry.getColors().map(function (color) { return color.id; }) : [];
    var drawn = {}, missing = [];
    ids.forEach(function (id) {
      var color = theme.getColor(id);
      if (color) { drawn[id] = String(color); }
      if (!theme.defines(id)) { missing.push(id); }
    });
    return { ok: true, ids: ids, drawn: drawn, missing: missing, given: Object.keys(theme.themeData.colors || {}).length };
  }

  // Frames, for the tests of smoothness: how long each took, how long the page worked
  // in it (its scripts, style, layout and paint, until the next task runs), and how
  // long a key took to be on screen. With `scroll` the view moves that many points a frame.
  function startMeasure(m) {
    var channel = new MessageChannel();
    measure = {
      frames: [], work: [], keys: [], waited: [], handled: [], applies: [], key: null, last: null, on: true, began: 0, tick: 0,
      scroll: (m && m.scroll) || 0, way: 1
    };
    channel.port1.onmessage = function () { if (measure && measure.on) { measure.work.push(performance.now() - measure.began); } };
    function frame(now) {
      if (!measure || !measure.on) { return; }
      measure.began = performance.now();
      measure.tick += 1;
      if (measure.last !== null) { measure.frames.push(now - measure.last); }
      measure.last = now;
      if (measure.scroll && editor.getModel()) {
        var top = editor.getScrollTop(), most = editor.getScrollHeight() - editor.getLayoutInfo().height;
        if (top >= most) { measure.way = -1; } else if (top <= 0) { measure.way = 1; }
        editor.setScrollTop(top + measure.way * measure.scroll, 1);
        busy = measure.began;
      }
      channel.port2.postMessage(0);
      requestAnimationFrame(frame);
    }
    requestAnimationFrame(frame);
    return { ok: true };
  }

  function decorationCount() {
    var all = 0;
    files.forEach(function (file) { all += file.model.getAllDecorations().length; });
    return all;
  }

  function endMeasure() {
    var found = measure || { frames: [], work: [], keys: [], waited: [], handled: [], applies: [] };
    if (measure) { measure.on = false; }
    measure = null;
    var heap = window.performance && performance.memory ? performance.memory.usedJSHeapSize : null;
    return {
      ok: true, frames: found.frames, work: found.work, keys: found.keys, waited: found.waited, handled: found.handled,
      applies: found.applies, heap: heap, decorations: decorationCount(), over: document.getElementById('over').childNodes.length,
      typing: typing.length,
      models: monaco.editor.getModels().length, nodes: document.getElementsByTagName('*').length
    };
  }

  // Keys typed by a test, as the keyboard would send them.
  function typeText(m) {
    if (measure) { measure.key = performance.now(); }
    // As a real key does: what he types himself stops the editor from following an agent.
    pause('key');
    editor.trigger('keyboard', 'type', { text: m.text });
    return { ok: true };
  }

  var handlers = {
    theme: setTheme, open: open, show: show, close: close, apply: apply, replace: replace, saved: saved, seen: seen,
    follow: setFollow, reveal: reveal, compare: showCompare, endCompare: endCompare, clearFlag: clearFlag, flag: setFlag,
    state: state, text: text, colors: colors, startMeasure: startMeasure, endMeasure: endMeasure, type: typeText,
    focus: function () { if (comparing) { compare.getModifiedEditor().focus(); } else { editor.focus(); } return { ok: true }; },
    blur: function () { if (document.activeElement) { document.activeElement.blur(); } return { ok: true }; },
    undo: function () { editor.trigger('app', 'undo', null); return { ok: true }; },
    redo: function () { editor.trigger('app', 'redo', null); return { ok: true }; },
    select: function (m) { editor.setSelection(new monaco.Range(m.range[0], m.range[1], m.range[2], m.range[3])); return { ok: true }; },
    // A place that is set wins over a glide on its way there.
    scroll: function (m) { stopGlide(); editor.setScrollTop(m.top, 1); return { ok: true }; },
    find: function () { editor.getAction('actions.find').run(); return { ok: true }; },
    save: function (m) { var file = m.id ? files.get(m.id) : active; if (file) { save(file, 'key'); } return { ok: !!file }; },
    // The app asks now and then while he has unsaved text: a timer of a page nobody
    // looks at may be held back by the system, and his text must not wait for that.
    idle: function () {
      var now = performance.now(), count = 0;
      files.forEach(function (file) {
        if (config.autosave > 0 && isDirty(file) && now - (file.typed || 0) >= config.autosave && file.asked !== file.model.getAlternativeVersionId()) {
          file.asked = file.model.getAlternativeVersionId();
          if (file.timer) { clearTimeout(file.timer); file.timer = null; }
          save(file, 'idle');
          count += 1;
        }
      });
      return { ok: true, saved: count };
    }
  };

  function receive(raw) {
    var message;
    try { message = typeof raw === 'string' ? JSON.parse(raw) : raw; } catch (error) { log('a message that is no JSON was refused'); return { ok: false, reason: 'json' }; }
    if (!message || message.v !== VERSION) {
      log('a message of version ' + (message && message.v) + ' was refused, this page speaks ' + VERSION);
      return { ok: false, reason: 'version' };
    }
    var handler = handlers[message.type];
    if (!handler) { return { ok: false, reason: 'unknown' }; }
    if (!ready) { return { ok: false, reason: 'loading' }; }
    try {
      return handler(message);
    } catch (error) {
      log(message.type + ' failed: ' + (error && error.stack || error));
      return { ok: false, reason: 'failed', error: String(error) };
    }
  }

  window.orchestratorEditor = { receive: receive, version: VERSION };

  // MARK: Keys that are the app's

  function keys(event) {
    if (event.key === 'Escape' && !event.metaKey && !event.ctrlKey && !event.altKey) {
      if (comparing) { event.preventDefault(); event.stopPropagation(); post('key', { key: 'escape' }); }
      return;
    }
    if (!event.metaKey || event.ctrlKey || event.altKey) { return; }
    var key = event.key.toLowerCase();
    var name = null;
    if (!event.shiftKey) {
      name = { l: 'reference', p: 'quickOpen', s: 'save', w: 'closeTab', d: 'compare', o: 'openFolder', k: 'palette', b: 'tree' }[key] || null;
    } else {
      name = { f: 'follow', '[': 'previousTab', ']': 'nextTab', '{': 'previousTab', '}': 'nextTab' }[key] || null;
    }
    if (!name) { return; }
    event.preventDefault();
    event.stopPropagation();
    if (name === 'save') {
      if (active) { save(active, 'key'); }
      return;
    }
    if (name === 'reference') {
      var body = { key: name };
      var source = comparing ? compare.getModifiedEditor() : editor;
      var selection = source.getSelection();
      if (active && selection && !selection.isEmpty()) {
        var end = selection.endColumn === 1 && selection.endLineNumber > selection.startLineNumber ? selection.endLineNumber - 1 : selection.endLineNumber;
        body.id = active.id;
        body.from = selection.startLineNumber;
        body.to = end;
        body.text = active.model.getValueInRange(selection).slice(0, 20000);
      }
      post('key', body);
      return;
    }
    post('key', { key: name });
  }

  // MARK: Work that can wait

  // Monaco does what can wait (coloring the lines far from view) when the page is idle.
  // Where the browser has no idle callback, Monaco takes 15 ms at a time, which is two
  // frames lost. So the page gives it one of its own: a short slice after each frame.
  var idleSlice = 2.5;
  var idleQuiet = 48;
  var busy = 0;
  var foldingMost = 5000;
  var decorationsWidth = 12, foldWidth = 0;
  var marksMost = 200;

  function installIdle() {
    if (typeof window.requestIdleCallback === 'function' && typeof window.cancelIdleCallback === 'function') { return; }
    var waiting = new Map(), next = 1, scheduled = false;
    var channel = new MessageChannel();
    function run() {
      scheduled = false;
      var began = performance.now();
      // His keys and his scrolling come first: what can wait waits for a quiet frame.
      if (began - busy < idleQuiet) { return schedule(); }
      var slice = idleSlice;
      var deadline = { didTimeout: false, timeRemaining: function () { return Math.max(0, slice - (performance.now() - began)); } };
      var ids = Array.from(waiting.keys());
      for (var i = 0; i < ids.length; i++) {
        var work = waiting.get(ids[i]);
        if (!work) { continue; }
        waiting.delete(ids[i]);
        try { work(deadline); } catch (error) { log('idle work failed: ' + error); }
        if (performance.now() - began >= slice) { break; }
      }
      if (waiting.size) { schedule(); }
    }
    channel.port1.onmessage = run;
    function schedule() {
      if (scheduled) { return; }
      scheduled = true;
      var fired = false;
      function fire() { if (!fired) { fired = true; channel.port2.postMessage(0); } }
      // After the frame is drawn. A page nobody sees gets no frames, so a timer stands in.
      requestAnimationFrame(fire);
      setTimeout(fire, 100);
    }
    window.requestIdleCallback = function (work) {
      var id = next++;
      waiting.set(id, work);
      schedule();
      return id;
    };
    window.cancelIdleCallback = function (id) { waiting.delete(id); };
  }

  // MARK: Start

  function start() {
    installIdle();
    require.config({ paths: { vs: 'vs' } });
    window.MonacoEnvironment = {
      getWorkerUrl: function () { return new URL('vs/base/worker/workerMain.js', document.baseURI).href; }
    };
    require(['vs/editor/editor.main', 'vs/platform/theme/common/colorUtils', 'vs/platform/registry/common/platform'], function (main, utils, platform) {
      monaco = window.monaco;
      try { registry = platform.Registry.as(utils.Extensions.ColorContribution); } catch (error) { log('the color registry was not found: ' + error); }
      // What a file means across the project is the language server's to say, later.
      // Until then no language service runs at all: each would keep a copy of every open
      // file in a worker of its own and be told of every change an agent makes.
      var quiet = { noSemanticValidation: true, noSyntaxValidation: true, noSuggestionDiagnostics: true };
      var none = {
        completionItems: false, hovers: false, documentSymbols: false, definitions: false, references: false, documentHighlights: false,
        rename: false, diagnostics: false, documentRangeFormattingEdits: false, documentFormattingEdits: false, signatureHelp: false,
        onTypeFormattingEdits: false, codeActions: false, inlayHints: false, colors: false, foldingRanges: false, selectionRanges: false,
        links: false, tokens: true
      };
      [monaco.languages.typescript.typescriptDefaults, monaco.languages.typescript.javascriptDefaults].forEach(function (defaults) {
        defaults.setDiagnosticsOptions(quiet);
        defaults.setModeConfiguration(none);
        defaults.setEagerModelSync(false);
      });
      [monaco.languages.json.jsonDefaults, monaco.languages.css.cssDefaults, monaco.languages.css.scssDefaults, monaco.languages.css.lessDefaults,
        monaco.languages.html.htmlDefaults, monaco.languages.html.handlebarDefaults, monaco.languages.html.razorDefaults].forEach(function (defaults) {
        if (defaults && defaults.setModeConfiguration) { defaults.setModeConfiguration(none); }
      });
      editor = monaco.editor.create(document.getElementById('stage'), {
        model: null, automaticLayout: true, minimap: { enabled: false }, smoothScrolling: true, scrollBeyondLastLine: false,
        renderLineHighlight: 'none', cursorSmoothCaretAnimation: 'on', cursorBlinking: 'solid',
        contextmenu: false, links: false, padding: { top: 8, bottom: 8 }, lineNumbersMinChars: 5, lineDecorationsWidth: decorationsWidth,
        glyphMargin: false, folding: true, showFoldingControls: 'mouseover', overviewRulerBorder: false, hideCursorInOverviewRuler: true,
        guides: { indentation: true }, stickyScroll: { enabled: false }, occurrencesHighlight: 'off', unicodeHighlight: { ambiguousCharacters: false },
        scrollbar: { verticalScrollbarSize: 10, horizontalScrollbarSize: 10, useShadows: false }, wordWrap: 'off', tabSize: 4,
        fixedOverflowWidgets: true, accessibilitySupport: 'auto', ariaLabel: 'Editor',
        // Nothing that works on every key or every frame without a language server
        // behind it: a key is on screen in the next frame, also in a very large file.
        quickSuggestions: false, wordBasedSuggestions: 'off', suggestOnTriggerCharacters: false, parameterHints: { enabled: false },
        bracketPairColorization: { enabled: false }, codeLens: false, colorDecorators: false, inlayHints: { enabled: 'off' },
        selectionHighlight: false, matchBrackets: 'near', lightbulb: { enabled: 'off' }, dropIntoEditor: { enabled: false }
      });
      // What folding adds to the gutter, measured once.
      var withFolds = editor.getLayoutInfo().contentLeft;
      editor.updateOptions({ folding: false });
      foldWidth = Math.max(0, withFolds - editor.getLayoutInfo().contentLeft);
      editor.updateOptions({ folding: true });
      var node = document.getElementById('stage');
      // Only what he does himself stops the editor from following an agent.
      node.addEventListener('wheel', function () { busy = performance.now(); pause('scroll'); }, { passive: true, capture: true });
      node.addEventListener('mousedown', function () { pause('click'); }, { capture: true });
      node.addEventListener('keydown', function (event) {
        if (measure) { measure.key = performance.now(); }
        if (!event.metaKey && event.key.length === 1 || /^(Arrow|Page|Home|End|Backspace|Delete|Enter)/.test(event.key)) { pause('key'); }
      }, { capture: true });
      window.addEventListener('keydown', keys, { capture: true });
      editor.onDidScrollChange(function () { placeFlag(true); });
      editor.onDidLayoutChange(function () { placeFlag(true); });
      editor.onDidFocusEditorText(function () { post('focus', { on: true }); });
      editor.onDidBlurEditorText(function () { post('focus', { on: false }); });
      editor.onDidChangeCursorSelection(function (event) {
        // Only what he does himself with the keys or the pointer: a file that is shown, a
        // view that is restored or a change of an agent moves the cursor too.
        if (!active || (event.source !== 'keyboard' && event.source !== 'mouse')) { return; }
        var s = event.selection;
        post('cursor', { id: active.id, line: s.positionLineNumber, column: s.positionColumn, selected: !s.isEmpty() });
      });
      ready = true;
      post('ready', { monaco: '0.52.2' });
    }, function (error) {
      log('Monaco did not load: ' + (error && error.message || error));
      post('failed', { text: 'The editor could not be loaded.' });
    });
  }

  start();
})();
