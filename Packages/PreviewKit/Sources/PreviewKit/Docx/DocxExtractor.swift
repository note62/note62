import Foundation

/// The script that reads the rendered page of the preview into the model of the Word writer (`DocxExtraction`).
/// It runs in the page of the exporter, after the page is finished, and returns JSON. The page already has what
/// the Markdown means: embedded notes are in it, a `tasks` or `view` block is the table or list the host
/// computed, a diagram is the SVG that was drawn, a formula keeps its TeX in an annotation. Reading it, and not
/// the Markdown, makes the Word file say what the PDF and the HTML say.
enum DocxExtractor {
    static let script = #"""
        const root = document.getElementById('content');
        // the limits bound the work and the size of the answer, whatever the page holds
        let nodes = 0;
        let depth = 0;
        let truncated = false;
        await Promise.race([
          Promise.all(
            Array.from(document.images, (i) => (i.complete ? null : new Promise((r) => { i.onload = i.onerror = r; }))),
          ),
          new Promise((r) => setTimeout(r, 5000)),
        ]);
        const images = [];
        let sequence = 0;
        const GLYPHS = { open: '☐', progress: '◐', done: '☑', cancelled: '☒', postponed: '◌' };
        const SKIP = new Set([
          'SCRIPT', 'STYLE', 'SVG', 'BUTTON', 'NOSCRIPT', 'TEMPLATE', 'INPUT', 'SELECT', 'TEXTAREA', 'AUDIO', 'VIDEO',
          'IFRAME',
        ]);
        const BLOCK = new Set([
          'P', 'DIV', 'SECTION', 'ARTICLE', 'ASIDE', 'HEADER', 'FOOTER', 'MAIN', 'FIGURE', 'FIGCAPTION', 'DETAILS',
          'SUMMARY', 'DL', 'DT', 'DD', 'LI', 'CAPTION', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'UL', 'OL', 'PRE',
          'BLOCKQUOTE', 'TABLE', 'HR',
        ]);

        // `rtl`: the element whose text goes in is right to left (the `dir` the preview gave it, docs/04)
        const isRtl = (el) => getComputedStyle(el).direction === 'rtl';
        const sink = (el) => ({ blocks: [], runs: [], rtl: !!el && isRtl(el) });
        // a paragraph of its own: with the direction of the element it comes from
        const own = (block, rtl) => Object.assign(block, rtl ? { rtl: 1 } : {});
        const endsWithSpace = (runs) => {
          const last = runs[runs.length - 1];
          return !last || last.t === 'br' || (last.t === 'text' && /\s$/.test(last.s));
        };
        function addText(target, text, style) {
          let s = text.replace(/[ \t\r\n\f]+/g, ' ');
          if (endsWithSpace(target.runs)) s = s.replace(/^ /, '');
          if (!s) return;
          target.runs.push(Object.assign({ t: 'text', s }, style));
        }
        function trimRuns(runs) {
          const list = runs.slice();
          while (list.length && list[list.length - 1].t === 'br') list.pop();
          const last = list[list.length - 1];
          if (last && last.t === 'text') {
            last.s = last.s.replace(/ +$/, '');
            if (!last.s) { list.pop(); return trimRuns(list); }
          }
          return list;
        }
        function paragraph(target, extra) {
          const runs = trimRuns(target.runs);
          target.runs = [];
          if (!runs.length) return;
          target.blocks.push(own(Object.assign({ t: 'p', i: runs }, extra || {}), target.rtl));
        }
        function inlineRuns(el, style) {
          const inner = sink(el);
          walkChildren(el, style, inner);
          return trimRuns(inner.runs);
        }
        function blocksOf(el, style) {
          const inner = sink(el);
          walkChildren(el, style, inner);
          paragraph(inner);
          return inner.blocks;
        }
        function walkChildren(el, style, target) {
          if (depth >= limits.maxDepth) { truncated = true; return; }
          depth++;
          for (const child of el.childNodes) {
            if (nodes > limits.maxNodes) break;
            walk(child, style, target);
          }
          depth--;
        }
        function number(value) {
          // a size in pixels: finite, positive, and no larger than anything the page can show
          const n = parseFloat(value);
          return Number.isFinite(n) && n > 0 ? Math.min(n, 20000) : null;
        }
        function fileName(src) {
          try { return decodeURIComponent(src.split('#')[0].split('?')[0].split('/').pop()); } catch (e) { return ''; }
        }
        function alignOf(el) {
          const a = (el.style && el.style.textAlign) || el.getAttribute('align') || '';
          return ['left', 'center', 'right', 'justify'].includes(a) ? a : null;
        }
        function tex(el) {
          const annotation = el.querySelector('annotation[encoding="application/x-tex"]');
          const text = annotation ? annotation.textContent : (el.querySelector('.katex-mathml') || el).textContent;
          return text.trim();
        }
        function textOf(el) {
          return el.textContent.replace(/\s+/g, ' ').trim();
        }
        function snapshotRect(el) {
          const r = el.getBoundingClientRect();
          return [r.left + window.scrollX, r.top + window.scrollY, r.width, r.height];
        }

        const known = new Map();
        function picture(el, target, style) {
          const src = el.getAttribute('src') || '';
          // what stays in the place of a picture that cannot be put in: its description, else its file name
          const alt = el.getAttribute('alt') || (src.startsWith('data:') ? '' : fileName(src));
          if (images.length >= limits.maxImages && !known.has(src)) {
            truncated = true;
            if (alt) addText(target, alt, style);
            return;
          }
          let id = known.get(src);
          if (!id) id = 'i' + (++sequence);
          const rect = el.getBoundingClientRect();
          let w = number(el.getAttribute('width'));
          let h = number(el.getAttribute('height'));
          if (!w && !h && el.complete && el.naturalWidth) {
            // what the page shows (a picture is never wider than the text)
            w = rect.width || null;
            h = rect.height || null;
          }
          if (/^data:image\/svg/i.test(src) || /\.svg(\?|#|$)/i.test(src)) {
            // an SVG that is not there (not loaded, remote) has nothing to take a snapshot of
            const local = /^(note62:\/\/vault\/|data:)/i.test(src);
            if (!local || !el.complete || !el.naturalWidth || !rect.width || !rect.height) {
              if (alt) addText(target, alt, style);
              return;
            }
            images.push({ id, kind: 'snapshot', src: '', rect: snapshotRect(el) });
            target.runs.push({ t: 'img', id, w: rect.width, h: rect.height, alt });
            return;
          }
          if (/^note62:\/\/vault\//.test(src) || /^data:image\//i.test(src)) {
            // a picture is in the file once, however many times the note shows it
            if (!known.has(src)) {
              known.set(src, id);
              images.push({ id, kind: src.startsWith('data:') ? 'data' : 'file', src });
            }
          } else { if (alt) addText(target, alt, style); return; }
          target.runs.push({ t: 'img', id, w, h, alt });
        }

        function diagram(el, target) {
          const svg = el.querySelector('svg');
          const rect = svg ? svg.getBoundingClientRect() : null;
          if (!rect) return false;
          const alt = labels.diagram.replace('%@', el.getAttribute('data-kind') || '');
          if (!rect.width || !rect.height) {
            // a diagram that is not laid out (inside a closed callout) cannot be photographed: its name stands for it
            paragraph(target);
            target.blocks.push(own({ t: 'p', i: [{ t: 'text', s: alt }] }, target.rtl));
            return true;
          }
          if (images.length >= limits.maxImages) {
            truncated = true;
            paragraph(target);
            target.blocks.push(own({ t: 'p', i: [{ t: 'text', s: alt }] }, target.rtl));
            return true;
          }
          const id = 'i' + (++sequence);
          images.push({ id, kind: 'snapshot', src: '', rect: snapshotRect(svg) });
          paragraph(target);
          target.blocks.push(own({ t: 'p', align: 'center', i: [{ t: 'img', id, w: rect.width, h: rect.height, alt }] }, target.rtl));
          return true;
        }

        function listOf(el, style) {
          const items = [];
          for (const li of el.children) {
            if (li.nodeName !== 'LI') continue;
            // past the limit nothing is read, and an item that was cut is not an empty bullet
            if (nodes > limits.maxNodes) { truncated = true; break; }
            const content = blocksOf(li, style);
            if (nodes > limits.maxNodes && !content.length) break;
            // a task of a loose list has its button inside the first paragraph, the item itself says it is a task
            items.push({ task: li.hasAttribute('data-task') || !!li.querySelector(':scope > .task-circle'), b: content });
          }
          // the numbers Word accepts for a start
          const start = el.nodeName === 'OL' ? parseInt(el.getAttribute('start') || '1', 10) : 1;
          return {
            t: 'list', ordered: el.nodeName === 'OL', items,
            start: Number.isFinite(start) ? Math.min(32767, Math.max(0, start)) : 1,
          };
        }

        function tableOf(el, style) {
          const widths = [];
          for (const col of el.querySelectorAll(':scope > colgroup > col')) {
            if (widths.length > limits.maxColumns) break;
            widths.push(parseFloat(col.style.width) || 0);
          }
          const rows = [];
          const held = [];  // by column: how many more rows a cell from above takes
          for (const tr of el.querySelectorAll('tr')) {
            if (tr.closest('table') !== el) continue;
            if (rows.length >= limits.maxRows || nodes > limits.maxNodes) { truncated = true; break; }
            const head = !!tr.closest('thead');
            const cells = [];
            let column = 0;
            // the places a cell of a row above takes (a rowspan) are filled with empty cells, so that the values
            // of the row stay under their headers
            const fill = () => {
              while (column < held.length && held[column] > 0 && cells.length < limits.maxColumns) {
                held[column]--;
                cells.push({ b: [], align: null, th: false, span: 1 });
                column++;
              }
            };
            for (const cell of tr.children) {
              if (cell.nodeName !== 'TD' && cell.nodeName !== 'TH') continue;
              fill();
              if (cells.length >= limits.maxColumns || nodes > limits.maxNodes) { truncated = true; break; }
              const span = Math.min(limits.maxColumns, Math.max(1, parseInt(cell.getAttribute('colspan') || '1', 10) || 1));
              const down = Math.min(limits.maxRows, Math.max(1, parseInt(cell.getAttribute('rowspan') || '1', 10) || 1));
              cells.push({
                b: blocksOf(cell, style),
                align: alignOf(cell),
                th: cell.nodeName === 'TH',
                span,
              });
              for (let k = 0; k < span && column + k < limits.maxColumns; k++) held[column + k] = down - 1;
              column += span;
            }
            fill();
            if (cells.length) rows.push({ head, cells });
          }
          return { t: 'table', widths: widths.every((x) => x > 0) ? widths : [], rows, rtl: isRtl(el) ? 1 : 0 };
        }

        function walk(node, style, target) {
          if (++nodes > limits.maxNodes) { truncated = true; return; }
          if (node.nodeType === 3) { addText(target, node.data, style); return; }
          if (node.nodeType !== 1) return;
          const tag = node.nodeName.toUpperCase();
          const cls = node.classList;
          if (SKIP.has(tag) && !cls.contains('task-circle')) return;
          if (node.hidden || cls.contains('footnote-backref') || cls.contains('callout-icon') || cls.contains('view-open')) return;

          if (cls.contains('embed-pdf')) {
            // a PDF has no place in the document: its file name stays
            const path = node.getAttribute('data-path') || textOf(node);
            const name = path.split('/').pop();
            paragraph(target);
            if (name) target.blocks.push(own({ t: 'p', i: [{ t: 'text', s: name }] }, target.rtl));
            return;
          }
          if (cls.contains('task-circle')) {
            const glyph = GLYPHS[node.getAttribute('data-state')] || GLYPHS.open;
            target.runs.push({ t: 'text', s: glyph + ' ' });
            return;
          }
          if (cls.contains('katex')) {
            const source = tex(node);
            if (source) addText(target, node.closest('.katex-display') ? '$$' + source + '$$' : '$' + source + '$', style);
            return;
          }
          if (tag === 'BR') { target.runs.push({ t: 'br' }); return; }
          if (tag === 'IMG') { picture(node, target, style); return; }
          if (cls.contains('diagram') && !cls.contains('has-error')) {
            if (diagram(node, target)) return;
          }

          if (!BLOCK.has(tag)) {
            const next = Object.assign({}, style);
            if (tag === 'STRONG' || tag === 'B') next.b = 1;
            else if (tag === 'EM' || tag === 'I') next.i = 1;
            else if (tag === 'S' || tag === 'DEL' || tag === 'STRIKE') next.st = 1;
            else if (tag === 'U' || tag === 'INS') next.u = 1;
            else if (tag === 'MARK') next.hl = 1;
            else if (tag === 'CODE' || tag === 'KBD' || tag === 'SAMP') next.c = 1;
            else if (tag === 'SUP') next.sup = 1;
            else if (tag === 'SUB') next.sub = 1;
            else if (cls.contains('chip')) next.mu = 1;
            else if (tag === 'A') {
              const href = node.getAttribute('href') || '';
              if (/^(https?:|mailto:)/i.test(href)) next.link = node.href;
            }
            walkChildren(node, next, target);
            return;
          }

          // block elements
          paragraph(target);
          if (/^H[1-6]$/.test(tag)) {
            const runs = inlineRuns(node, style);
            if (runs.length) target.blocks.push(own({ t: 'h', level: parseInt(tag[1], 10), i: runs }, isRtl(node)));
          } else if (tag === 'P') {
            const runs = inlineRuns(node, style);
            if (runs.length) {
              const align = alignOf(node) || (cls.contains('katex-block') ? 'center' : null);
              target.blocks.push(own(Object.assign({ t: 'p', i: runs }, align ? { align } : {}), isRtl(node)));
            }
          } else if (tag === 'PRE') {
            const language = (node.querySelector('code') || node).className.match(/language-([\w+#-]+)/);
            target.blocks.push({ t: 'code', text: node.textContent.replace(/\n$/, ''), lang: language ? language[1] : '' });
          } else if (tag === 'BLOCKQUOTE') {
            target.blocks.push({ t: 'quote', b: blocksOf(node, style) });
          } else if (tag === 'UL' || tag === 'OL') {
            target.blocks.push(listOf(node, style));
          } else if (tag === 'TABLE') {
            // the caption of a table stands above it, as a paragraph of its own
            const caption = node.querySelector(':scope > caption');
            if (caption) {
              const runs = inlineRuns(caption, style);
              if (runs.length) target.blocks.push(own({ t: 'p', align: 'center', i: runs }, isRtl(caption)));
            }
            target.blocks.push(tableOf(node, style));
          } else if (tag === 'HR') {
            target.blocks.push({ t: 'hr' });
          } else if (cls.contains('callout')) {
            const title = node.querySelector(':scope > .callout-title');
            const content = node.querySelector(':scope > .callout-content');
            target.blocks.push({
              t: 'callout',
              color: node.getAttribute('data-callout-color') || 'blue',
              title: title ? inlineRuns(title, style) : [],
              trtl: title && isRtl(title) ? 1 : 0,
              b: content ? blocksOf(content, style) : [],
            });
          } else if (tag === 'SUMMARY') {
            const runs = inlineRuns(node, Object.assign({}, style, { b: 1 }));
            if (runs.length) target.blocks.push(own({ t: 'p', i: runs }, isRtl(node)));
          } else {
            // a container (a div, an embedded note, a section): its content goes on in the same flow
            const inner = sink(node);
            walkChildren(node, style, inner);
            paragraph(inner);
            target.blocks.push(...inner.blocks);
          }
        }

        // the pictures are measured where the page lays them out (a snapshot is taken from the same layout)
        const out = sink(root);
        if (root) walkChildren(root, {}, out);
        paragraph(out);
        return JSON.stringify({ blocks: out.blocks, images, truncated, lang: document.documentElement.getAttribute('lang') || '' });
        """#
}
