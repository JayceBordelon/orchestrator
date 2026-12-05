import Foundation

/// The small script the Preview pane puts into every page of the app it shows. It tells
/// the pane where the page is and what it threw, and after an agent's write it outlines
/// what changed in the page, softly, in a layer of its own that takes no click. It never
/// changes the page's own elements and never blocks it.
enum PreviewScript {
    static let handler = "orchestratorLive"

    /// Runs at the start of every page, in the main frame.
    static let source = #"""
    (() => {
      if (window.__orchestratorLive) return;
      const post = (message) => { try { window.webkit.messageHandlers.orchestratorLive.postMessage(message); } catch (_) {} };
      const text = (value) => {
        try {
          if (value instanceof Error) return value.name + ': ' + value.message;
          if (typeof value === 'string') return value;
          return JSON.stringify(value);
        } catch (_) { return String(value); }
      };
      const stackOf = (value) => (value && value.stack ? String(value.stack).slice(0, 4000) : '');

      // What the page throws, and what it writes to its console as an error.
      window.addEventListener('error', (event) => {
        if (!event.error && !event.message) return;
        post({ kind: 'error', message: text(event.error || event.message).slice(0, 2000), file: event.filename || '', line: event.lineno || 0, stack: stackOf(event.error) });
      }, true);
      window.addEventListener('unhandledrejection', (event) => {
        post({ kind: 'error', message: 'Unhandled promise rejection: ' + text(event.reason).slice(0, 2000), stack: stackOf(event.reason) });
      });
      const consoleError = console.error.bind(console);
      console.error = (...values) => {
        post({ kind: 'console', message: values.map(text).join(' ').slice(0, 2000), stack: stackOf(values.find((v) => v instanceof Error)) });
        consoleError(...values);
      };

      // Where the page is, also when a router moves without loading.
      const say = () => post({ kind: 'route', path: location.pathname + location.search + location.hash, title: document.title || '' });
      for (const name of ['pushState', 'replaceState']) {
        const original = history[name];
        history[name] = function (...args) { const result = original.apply(this, args); setTimeout(say, 0); return result; };
      }
      addEventListener('popstate', say);
      addEventListener('hashchange', say);
      addEventListener('DOMContentLoaded', say);

      // The mark: after arm(), what the page changes is outlined for a moment.
      let armedUntil = 0, ink = null, layer = null, frame = 0, firstAt = 0, holdMs = 1100, fadeMs = 900, most = 8, stroke = 1.5, radius = 6;
      const pending = new Set();
      // What is outlined now, so a hint found again is not outlined twice.
      const drawn = new WeakSet();
      const ensureLayer = () => {
        if (layer && layer.isConnected) return layer;
        layer = document.createElement('div');
        layer.setAttribute('data-orchestrator-live', '');
        layer.style.cssText = 'position:fixed;inset:0;pointer-events:none;z-index:2147483647;contain:strict;';
        (document.body || document.documentElement).appendChild(layer);
        return layer;
      };
      const isOurs = (node) => layer && (node === layer || layer.contains(node));
      // What changed a moment ago: hot reload can land before the app hears of the write.
      const recent = [];
      const remember = (node) => {
        const now = performance.now();
        recent.push([now, node]);
        while (recent.length && (recent.length > 300 || now - recent[0][0] > 1500)) recent.shift();
      };
      const observer = new MutationObserver((list) => {
        const armed = performance.now() <= armedUntil;
        for (const record of list) {
          if (!armed) {
            let node = record.target;
            if (node && node.nodeType !== 1) node = node.parentElement;
            if (node && !isOurs(node)) remember(node);
            if (record.type === 'childList') for (const added of record.addedNodes) if (added.nodeType === 1 && !isOurs(added)) remember(added);
            continue;
          }
          let node = record.target;
          if (node && node.nodeType !== 1) node = node.parentElement;
          if (!node || isOurs(node)) continue;
          if (record.type === 'childList') {
            for (const added of record.addedNodes) {
              if (added.nodeType === 1 && !isOurs(added)) pending.add(added);
              else if (added.nodeType === 3 && added.parentElement) pending.add(added.parentElement);
            }
            if (record.removedNodes.length) pending.add(node);
          } else {
            pending.add(node);
          }
        }
        if (pending.size && !frame) {
          frame = requestAnimationFrame(draw);
          // A page the system holds back (its window covered) gets no frame: a timer draws then.
          setTimeout(() => { if (frame) { cancelAnimationFrame(frame); draw(); } }, 120);
        }
      });
      const visible = (element) => {
        if (!element.getBoundingClientRect) return null;
        const tag = element.tagName;
        if (tag === 'HTML' || tag === 'BODY' || tag === 'HEAD' || tag === 'SCRIPT' || tag === 'STYLE' || tag === 'LINK' || tag === 'META') return null;
        const box = element.getBoundingClientRect();
        if (box.width < 2 || box.height < 2) return null;
        if (box.bottom < 0 || box.right < 0 || box.top > innerHeight || box.left > innerWidth) return null;
        // A change as large as the whole page says nothing about where: it is not outlined.
        if (box.width * box.height > innerWidth * innerHeight * 0.85) return null;
        return box;
      };
      function draw() {
        frame = 0;
        // Only elements that can be outlined (seen, not the whole page), then the outermost
        // of those: a change of <body> (a portal of the dev tools) must not hide the real one.
        const shown = [];
        for (const node of pending) {
          if (!node.isConnected) continue;
          const box = visible(node);
          if (box) shown.push([node, box]);
        }
        pending.clear();
        const outer = shown.filter(([node]) => !shown.some(([other]) => other !== node && other.contains(node))).slice(0, most);
        for (const [node] of outer) { drawn.add(node); setTimeout(() => drawn.delete(node), holdMs + fadeMs); }
        const boxes = outer.map(([, box]) => box);
        if (!boxes.length || !ink) return;
        if (!firstAt) firstAt = performance.timeOrigin + performance.now();
        const host = ensureLayer();
        for (const box of boxes) {
          const mark = document.createElement('div');
          const pad = 3;
          mark.style.cssText = `position:fixed;left:${box.left - pad}px;top:${box.top - pad}px;width:${box.width + pad * 2}px;height:${box.height + pad * 2}px;` +
            `border-radius:${radius}px;box-shadow:0 0 0 ${stroke}px ${ink.line},0 0 14px 2px ${ink.glow};background:${ink.wash};` +
            `opacity:1;transition:opacity ${fadeMs}ms cubic-bezier(0.2,0.7,0.2,1);will-change:opacity;`;
          host.appendChild(mark);
          setTimeout(() => { mark.style.opacity = '0'; }, holdMs);
          setTimeout(() => mark.remove(), holdMs + fadeMs + 50);
        }
        post({ kind: 'marked', count: boxes.length, at: firstAt });
      }
      const start = () => observer.observe(document, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['class', 'src', 'href', 'value', 'hidden', 'open'] });
      start();

      window.__orchestratorLive = {
        arm(options) {
          ink = options.ink; holdMs = options.hold; fadeMs = options.fade; most = options.most; stroke = options.stroke; radius = options.radius;
          const now = performance.now();
          armedUntil = now + options.arm;
          firstAt = 0;
          // Where the page shows the words the write put in, now and as it renders.
          const hints = (options.hints || []).filter((h) => h && h.length >= 3);
          const find = () => {
            if (!hints.length || performance.now() > armedUntil || !document.body) return;
            const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
            let node, found = 0;
            while ((node = walker.nextNode()) && found < most) {
              const text = node.textContent.replace(/\s+/g, ' ');
              if (hints.some((hint) => text.includes(hint)) && node.parentElement && !isOurs(node.parentElement) && !drawn.has(node.parentElement)) {
                pending.add(node.parentElement);
                found += 1;
              }
            }
            if (pending.size && !frame) {
              frame = requestAnimationFrame(draw);
              setTimeout(() => { if (frame) { cancelAnimationFrame(frame); draw(); } }, 120);
            }
          };
          for (const wait of [0, 250, 800]) setTimeout(find, wait);
          // What changed in the moment before counts as this write's.
          for (const [at, node] of recent) if (now - at < options.before && node.isConnected) pending.add(node);
          recent.length = 0;
          if (pending.size && !frame) {
            frame = requestAnimationFrame(draw);
            setTimeout(() => { if (frame) { cancelAnimationFrame(frame); draw(); } }, 120);
          }
          return true;
        },
        // For tests: what the page is and whether marks are up.
        state() {
          return { path: location.pathname, marks: layer ? layer.childElementCount : 0, title: document.title, text: (document.body && document.body.innerText || '').slice(0, 500) };
        },
      };
    })();
    """#

    /// The frameworks' own error screens give way to the pane's, which says it in plain words.
    static let quiet = #"""
    (() => {
      const style = document.createElement('style');
      style.textContent = 'vite-error-overlay, nextjs-portal, astro-dev-overlay, #webpack-dev-server-client-overlay { display: none !important; }';
      (document.head || document.documentElement).appendChild(style);
    })();
    """#
}
