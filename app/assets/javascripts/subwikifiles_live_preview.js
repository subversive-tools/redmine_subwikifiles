/* Subwikifiles: HedgeDoc-style live split preview for Redmine's jsToolBar */
(function () {
  'use strict';

  var STORAGE_KEY = 'swf-editor-mode'; // 'split' | 'edit'
  var RATIO_KEY = 'swf-editor-split-ratio'; // percentage 20..80
  var DEBOUNCE_MS = 280;

  function initBlock(block, cfg) {
    if (!block || block.getAttribute('data-swf-live')) return;
    var tabsUl = block.querySelector('.jstTabs > ul');
    var editTab = tabsUl && tabsUl.querySelector('a.tab-edit');
    var previewTab = tabsUl && tabsUl.querySelector('a.tab-preview');
    var toolbar = block.querySelector('.jstElements');
    var editor = block.querySelector('.jstEditor');
    var textarea = editor && editor.querySelector('textarea.wiki-edit');
    var preview = editor && editor.querySelector('.wiki-preview:not(.wysiwyg-editor-preview)');
    if (!tabsUl || !textarea || !preview) return;

    var previewUrl = (previewTab && previewTab.getAttribute('data-url')) || block.getAttribute('data-swf-preview-url');
    if (!previewUrl) return;
    block.setAttribute('data-swf-live', '1');
    preview.classList.add('swf-split-preview');

    // Create draggable split handle between textarea and preview
    var divider = document.createElement('div');
    divider.className = 'swf-split-divider';
    if (cfg && cfg.dividerTip) divider.title = cfg.dividerTip;
    editor.insertBefore(divider, preview);

    function setRatio(pct, save) {
      var clamped = Math.max(20, Math.min(80, pct));
      editor.style.setProperty('--swf-split-ratio', clamped.toFixed(1) + '%');
      if (save) {
        try { localStorage.setItem(RATIO_KEY, clamped.toFixed(1)); } catch (e) { }
      }
    }

    try {
      var savedRatio = parseFloat(localStorage.getItem(RATIO_KEY));
      if (!isNaN(savedRatio) && savedRatio >= 20 && savedRatio <= 80) {
        setRatio(savedRatio, false);
      }
    } catch (e) { }

    divider.addEventListener('mousedown', function (e) {
      if (e.button !== 0) return;
      e.preventDefault();
      block.classList.add('swf-dragging');
      var lastPct = 50;

      function onMove(ev) {
        var rect = editor.getBoundingClientRect();
        if (rect.width <= 0) return;
        lastPct = ((ev.clientX - rect.left) / rect.width) * 100;
        setRatio(lastPct, false);
        syncHeight();
      }

      function onUp() {
        document.removeEventListener('mousemove', onMove);
        document.removeEventListener('mouseup', onUp);
        block.classList.remove('swf-dragging');
        setRatio(lastPct, true);
      }

      document.addEventListener('mousemove', onMove);
      document.addEventListener('mouseup', onUp);
    });

    divider.addEventListener('dblclick', function () {
      setRatio(50, true);
      syncHeight();
    });

    var timer = null;
    var ctrl = null;
    var lastSent = null;
    var syncingScroll = false;
    var syncingSelection = false;
    var highlightMarks = [];
    var HIGHLIGHT_NAME = 'swf-sel-highlight';
    var replaceEdit = !!(cfg && cfg.replaceEdit);
    var replacePreview = !!(cfg && cfg.replacePreview);
    var tabLabel = replaceEdit ? ((cfg && cfg.editLabel) || 'Bearbeiten') : ((cfg && cfg.label) || 'Splitview');
    var userShowPreviewTab = false;

    // Floating toggle button (top-right of preview/editor) to switch between live splitview and separate preview
    var toggleBtn = document.createElement('button');
    toggleBtn.type = 'button';
    toggleBtn.className = 'swf-split-toggle swf-hidden';
    editor.appendChild(toggleBtn);

    function clearPreviewHighlight() {
      if (typeof CSS !== 'undefined' && CSS.highlights) {
        CSS.highlights.delete(HIGHLIGHT_NAME);
      }
      if (highlightMarks.length > 0) {
        highlightMarks.forEach(function (mark) {
          var parent = mark.parentNode;
          if (!parent) return;
          while (mark.firstChild) parent.insertBefore(mark.firstChild, mark);
          parent.removeChild(mark);
          parent.normalize();
        });
        highlightMarks = [];
      }
    }

    // Strip common Markdown syntax while keeping a character map back to raw indices
    function stripMarkdownWithMap(md) {
      var chars = [];
      var map = [];
      var len = md.length;
      var i = 0;
      var atLineStart = true;

      while (i < len) {
        var ch = md[i];
        if (ch === '\r') { i++; continue; }

        if (atLineStart) {
          atLineStart = false;
          var lineRest = md.slice(i);
          var prefixMatch = lineRest.match(/^(?:#{1,6}[ \t]+|>[ \t]?|[*+-][ \t]+|\d+\.[ \t]+)/);
          if (prefixMatch) {
            i += prefixMatch[0].length;
            continue;
          }
        }

        if (ch === '\n') {
          chars.push('\n');
          map.push(i);
          i++;
          atLineStart = true;
          continue;
        }

        // Links & images: [text](url) or ![alt](url)
        if ((ch === '[' || (ch === '!' && md[i + 1] === '['))) {
          var labelStart = ch === '!' ? i + 2 : i + 1;
          var closeBracket = md.indexOf(']', labelStart);
          if (closeBracket !== -1 && md[closeBracket + 1] === '(') {
            var closeParen = md.indexOf(')', closeBracket + 2);
            if (closeParen !== -1 && md.slice(labelStart, closeBracket).indexOf('\n') === -1) {
              for (var k = labelStart; k < closeBracket; k++) {
                chars.push(md[k]);
                map.push(k);
              }
              i = closeParen + 1;
              continue;
            }
          }
        }

        // Inline emphasis / strike / code markers
        if (md.slice(i, i + 2) === '**' || md.slice(i, i + 2) === '__' || md.slice(i, i + 2) === '~~') {
          i += 2;
          continue;
        }
        if (ch === '`' || ((ch === '*' || ch === '_') && (md[i - 1] !== '\\'))) {
          i += 1;
          continue;
        }

        chars.push(ch);
        map.push(i);
        i++;
      }

      return { text: chars.join(''), map: map };
    }

    function collectPreviewText(root) {
      var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
        acceptNode: function (node) {
          var p = node.parentNode;
          if (!p) return NodeFilter.FILTER_REJECT;
          var tag = p.nodeName;
          if (tag === 'SCRIPT' || tag === 'STYLE') return NodeFilter.FILTER_REJECT;
          return node.nodeValue ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT;
        }
      });
      var parts = [];
      var segments = [];
      var pos = 0;
      var node;
      while ((node = walker.nextNode())) {
        var val = node.nodeValue;
        segments.push({
          node: node,
          textStart: pos,
          textEnd: pos + val.length
        });
        parts.push(val);
        pos += val.length;
      }
      return { text: parts.join(''), segments: segments };
    }

    function normalizeWithMap(str) {
      var chars = [];
      var map = [];
      var inWs = false;
      for (var i = 0; i < str.length; i++) {
        if (/\s/.test(str[i])) {
          if (!inWs && chars.length > 0) {
            chars.push(' ');
            map.push(i);
          }
          inWs = true;
        } else {
          chars.push(str[i]);
          map.push(i);
          inWs = false;
        }
      }
      if (chars.length > 0 && chars[chars.length - 1] === ' ') {
        chars.pop();
        map.pop();
      }
      return { text: chars.join(''), map: map };
    }

    function findBestMatch(haystack, needle, targetRatio) {
      if (!haystack || !needle) return null;
      var best = null;
      var bestDist = Infinity;
      var idx = 0;
      while ((idx = haystack.indexOf(needle, idx)) !== -1) {
        var dist = Math.abs((idx / Math.max(1, haystack.length)) - targetRatio);
        if (dist < bestDist) {
          bestDist = dist;
          best = { start: idx, end: idx + needle.length };
        }
        idx += 1;
      }
      if (best) return best;

      // Fallback: whitespace-normalized match (handles multi-line / block boundaries)
      var normHay = normalizeWithMap(haystack);
      var normNeedle = normalizeWithMap(needle).text;
      if (!normNeedle || normNeedle.length < 2) return null;

      idx = 0;
      while ((idx = normHay.text.indexOf(normNeedle, idx)) !== -1) {
        var nDist = Math.abs((idx / Math.max(1, normHay.text.length)) - targetRatio);
        if (nDist < bestDist) {
          bestDist = nDist;
          var origStart = normHay.map[idx];
          var origEnd = normHay.map[idx + normNeedle.length - 1] + 1;
          best = { start: origStart, end: origEnd };
        }
        idx += 1;
      }
      return best;
    }

    function scrollPreviewToRect(rect) {
      if (!rect) return;
      var prevRect = preview.getBoundingClientRect();
      if (rect.top < prevRect.top + 8 || rect.bottom > prevRect.bottom - 8) {
        syncingScroll = true;
        preview.scrollTop += (rect.top - prevRect.top) - (preview.clientHeight * 0.35);
        window.requestAnimationFrame(function () { syncingScroll = false; });
      }
    }

    function highlightPreviewRange(segments, start, end) {
      clearPreviewHighlight();
      var startSeg = null;
      var endSeg = null;
      var touched = [];

      for (var i = 0; i < segments.length; i++) {
        var seg = segments[i];
        if (seg.textEnd <= start || seg.textStart >= end) continue;
        var localStart = Math.max(0, start - seg.textStart);
        var localEnd = Math.min(seg.node.nodeValue.length, end - seg.textStart);
        if (localStart < localEnd) {
          touched.push({ node: seg.node, start: localStart, end: localEnd });
          if (!startSeg) startSeg = { node: seg.node, offset: localStart };
          endSeg = { node: seg.node, offset: localEnd };
        }
      }
      if (!startSeg || !endSeg) return;

      if (typeof CSS !== 'undefined' && CSS.highlights && typeof Highlight !== 'undefined') {
        var range = document.createRange();
        range.setStart(startSeg.node, startSeg.offset);
        range.setEnd(endSeg.node, endSeg.offset);
        CSS.highlights.set(HIGHLIGHT_NAME, new Highlight(range));
        scrollPreviewToRect(range.getBoundingClientRect());
        return;
      }

      // Fallback for browsers without CSS Custom Highlight API
      var firstMark = null;
      for (var j = touched.length - 1; j >= 0; j--) {
        var item = touched[j];
        var r = document.createRange();
        r.setStart(item.node, item.start);
        r.setEnd(item.node, item.end);
        var mark = document.createElement('mark');
        mark.className = HIGHLIGHT_NAME;
        r.surroundContents(mark);
        highlightMarks.push(mark);
        firstMark = mark;
      }
      if (firstMark) scrollPreviewToRect(firstMark.getBoundingClientRect());
    }

    function syncSelectionFromEditor() {
      if (!block.classList.contains('swf-split') || syncingSelection) return;
      var selStart = textarea.selectionStart;
      var selEnd = textarea.selectionEnd;
      if (typeof selStart !== 'number' || typeof selEnd !== 'number' || selStart === selEnd) {
        clearPreviewHighlight();
        return;
      }
      var rawSel = textarea.value.slice(selStart, selEnd);
      var needle = stripMarkdownWithMap(rawSel).text.trim();
      if (!needle) {
        clearPreviewHighlight();
        return;
      }
      var prevData = collectPreviewText(preview);
      var ratio = selStart / Math.max(1, textarea.value.length);
      var match = findBestMatch(prevData.text, needle, ratio);
      if (match) {
        highlightPreviewRange(prevData.segments, match.start, match.end);
      } else {
        clearPreviewHighlight();
      }
    }

    function getPreviewCharOffset(segments, node, offset) {
      for (var i = 0; i < segments.length; i++) {
        if (segments[i].node === node) return segments[i].textStart + offset;
      }
      // If container is an element node, find first text node at or after offset
      if (node && node.nodeType === 1) {
        var target = node.childNodes[offset] || node;
        for (var j = 0; j < segments.length; j++) {
          if (target.contains(segments[j].node)) return segments[j].textStart;
        }
      }
      return 0;
    }

    var editorMirror = document.createElement('div');
    editorMirror.className = 'swf-textarea-mirror';
    editorMirror.setAttribute('aria-hidden', 'true');
    editor.insertBefore(editorMirror, textarea.nextSibling);

    function clearEditorHighlight() {
      editorMirror.classList.remove('swf-active');
      editorMirror.textContent = '';
    }

    function syncEditorMirrorGeometry() {
      var cs = window.getComputedStyle(textarea);
      var props = [
        'fontFamily', 'fontSize', 'fontWeight', 'fontStyle', 'lineHeight',
        'letterSpacing', 'wordSpacing', 'textIndent', 'tabSize', 'boxSizing',
        'paddingTop', 'paddingRight', 'paddingBottom', 'paddingLeft',
        'borderTopWidth', 'borderRightWidth', 'borderBottomWidth', 'borderLeftWidth',
        'borderTopStyle', 'borderRightStyle', 'borderBottomStyle', 'borderLeftStyle'
      ];
      for (var i = 0; i < props.length; i++) {
        editorMirror.style[props[i]] = cs[props[i]];
      }
      editorMirror.style.top = textarea.offsetTop + 'px';
      editorMirror.style.left = textarea.offsetLeft + 'px';
      editorMirror.style.width = textarea.offsetWidth + 'px';
      editorMirror.style.height = textarea.offsetHeight + 'px';
      editorMirror.scrollTop = textarea.scrollTop;
    }

    function highlightEditorRange(mdStart, mdEnd) {
      var val = textarea.value;
      if (mdStart < 0 || mdEnd <= mdStart || mdEnd > val.length) {
        clearEditorHighlight();
        return;
      }
      syncEditorMirrorGeometry();
      editorMirror.textContent = '';
      editorMirror.appendChild(document.createTextNode(val.slice(0, mdStart)));
      var mark = document.createElement('mark');
      mark.className = HIGHLIGHT_NAME;
      mark.textContent = val.slice(mdStart, mdEnd);
      editorMirror.appendChild(mark);
      editorMirror.appendChild(document.createTextNode(val.slice(mdEnd) + '\n'));
      editorMirror.classList.add('swf-active');
      editorMirror.scrollTop = textarea.scrollTop;
    }

    function scrollTextareaToOffset(charOffset) {
      var val = textarea.value;
      var totalLines = val.split('\n').length;
      if (totalLines <= 1) return;
      var targetLine = val.slice(0, charOffset).split('\n').length - 1;
      var approxY = (targetLine / totalLines) * textarea.scrollHeight;
      if (approxY < textarea.scrollTop + 16 || approxY > textarea.scrollTop + textarea.clientHeight - 24) {
        syncingScroll = true;
        textarea.scrollTop = Math.max(0, approxY - textarea.clientHeight * 0.35);
        window.requestAnimationFrame(function () { syncingScroll = false; });
      }
    }

    function syncSelectionFromPreview() {
      if (!block.classList.contains('swf-split') || syncingSelection) return;
      var sel = window.getSelection();
      if (!sel || sel.rangeCount === 0 || sel.isCollapsed) {
        clearEditorHighlight();
        return;
      }
      var range = sel.getRangeAt(0);
      if (!preview.contains(range.startContainer) || !preview.contains(range.endContainer)) return;

      var selectedText = sel.toString().trim();
      if (!selectedText) {
        clearEditorHighlight();
        return;
      }

      clearPreviewHighlight();
      var prevData = collectPreviewText(preview);
      var prevOffset = getPreviewCharOffset(prevData.segments, range.startContainer, range.startOffset);
      var ratio = prevOffset / Math.max(1, prevData.text.length);

      var mdStripped = stripMarkdownWithMap(textarea.value);
      var match = findBestMatch(mdStripped.text, selectedText, ratio);
      if (!match || match.start >= mdStripped.map.length || match.end - 1 >= mdStripped.map.length) {
        clearEditorHighlight();
        return;
      }

      var mdStart = mdStripped.map[match.start];
      var mdEnd = mdStripped.map[match.end - 1] + 1;

      syncingSelection = true;
      try {
        scrollTextareaToOffset(mdStart);
        highlightEditorRange(mdStart, mdEnd);
      } finally {
        window.requestAnimationFrame(function () { syncingSelection = false; });
      }
    }

    // Tab references for the three possible tab bars:
    // 1) standard Redmine .jstTabs (edit | split | preview)
    // 2) redmine_wysiwyg_editor top tabs (rwe-text | split | rwe-visual | rwe-preview)
    // 3) redmine_wysiwyg_editor bottom tabs (text | split | visual | preview)
    var stdSplitLink = null;
    var rweTop = null;
    var rweBottom = null;

    function syncHeight() {
      if (!block.classList.contains('swf-split')) {
        preview.style.height = '';
        preview.style.maxHeight = '';
        preview.style.minHeight = '';
        return;
      }
      var h = textarea.offsetHeight;
      if (h > 80) {
        preview.style.height = h + 'px';
        preview.style.maxHeight = h + 'px';
        preview.style.minHeight = h + 'px';
      }
    }

    function syncScrollFromEditor() {
      if (!block.classList.contains('swf-split') || syncingScroll) return;
      var maxEdit = textarea.scrollHeight - textarea.clientHeight;
      var maxPrev = preview.scrollHeight - preview.clientHeight;
      if (maxEdit <= 0 || maxPrev <= 0) return;
      syncingScroll = true;
      preview.scrollTop = (textarea.scrollTop / maxEdit) * maxPrev;
      window.requestAnimationFrame(function () { syncingScroll = false; });
    }

    function syncScrollFromPreview() {
      if (!block.classList.contains('swf-split') || syncingScroll) return;
      var maxEdit = textarea.scrollHeight - textarea.clientHeight;
      var maxPrev = preview.scrollHeight - preview.clientHeight;
      if (maxEdit <= 0 || maxPrev <= 0) return;
      syncingScroll = true;
      textarea.scrollTop = (preview.scrollTop / maxPrev) * maxEdit;
      window.requestAnimationFrame(function () { syncingScroll = false; });
    }

    function serializeAttachments() {
      var form = block.closest('form');
      if (!form) return '';
      var inputs = form.querySelectorAll('.attachments_fields input, .attachments_form input');
      var parts = [];
      Array.prototype.forEach.call(inputs, function (inp) {
        if (inp.name && !inp.disabled && inp.type !== 'file') {
          parts.push(encodeURIComponent(inp.name) + '=' + encodeURIComponent(inp.value));
        }
      });
      return parts.join('&');
    }

    function renderPreview(force) {
      if (!block.classList.contains('swf-split')) return;
      var text = textarea.value;
      if (!force && text === lastSent) return;
      lastSent = text;

      if (ctrl && typeof ctrl.abort === 'function') ctrl.abort();
      ctrl = typeof AbortController !== 'undefined' ? new AbortController() : null;

      var tokenMeta = document.querySelector('meta[name="csrf-token"]');
      var token = (cfg && cfg.token) || (tokenMeta && tokenMeta.content) || '';
      var body = 'text=' + encodeURIComponent(text);
      var att = serializeAttachments();
      if (att) body += '&' + att;

      preview.classList.add('swf-updating');
      fetch(previewUrl, {
        method: 'POST',
        credentials: 'same-origin',
        signal: ctrl ? ctrl.signal : undefined,
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
          'X-CSRF-Token': token,
          'X-Requested-With': 'XMLHttpRequest'
        },
        body: body
      })
        .then(function (r) { if (!r.ok) throw new Error(r.status); return r.text(); })
        .then(function (html) {
          preview.classList.remove('swf-updating');
          highlightMarks = [];
          preview.innerHTML = html;
          if (typeof window.setupWikiTableSortableHeader === 'function') {
            window.setupWikiTableSortableHeader();
          }
          syncHeight();
          syncScrollFromEditor();
          if (document.activeElement === textarea) {
            syncSelectionFromEditor();
          }
        })
        .catch(function (err) {
          if (err && err.name === 'AbortError') return;
          preview.classList.remove('swf-updating');
        });
    }

    function scheduleRender() {
      if (!block.classList.contains('swf-split')) return;
      if (timer) clearTimeout(timer);
      timer = setTimeout(function () { renderPreview(false); }, DEBOUNCE_MS);
    }

    function applyTabVisibility(isSplit) {
      var hidePreview = isSplit || (replacePreview && !userShowPreviewTab);
      if (stdSplitLink) {
        if (editTab && editTab.parentNode) editTab.parentNode.style.display = replaceEdit ? 'none' : '';
        if (previewTab && previewTab.parentNode) previewTab.parentNode.style.display = hidePreview ? 'none' : '';
      }
      if (rweTop) {
        if (rweTop.textTab && rweTop.textTab.parentNode) rweTop.textTab.parentNode.style.display = replaceEdit ? 'none' : '';
        if (rweTop.previewTab && rweTop.previewTab.parentNode) rweTop.previewTab.parentNode.style.display = hidePreview ? 'none' : '';
      }
      if (rweBottom) {
        if (rweBottom.textTab && rweBottom.textTab.parentNode) rweBottom.textTab.parentNode.style.display = replaceEdit ? 'none' : '';
        if (rweBottom.previewTab && rweBottom.previewTab.parentNode) rweBottom.previewTab.parentNode.style.display = hidePreview ? 'none' : '';
      }
    }

    function isPreviewTabActive() {
      if (previewTab && previewTab.classList.contains('selected')) return true;
      if (rweTop && rweTop.previewTab.classList.contains('selected')) return true;
      if (rweBottom && rweBottom.previewTab.classList.contains('active')) return true;
      return false;
    }

    function updateToggleButton() {
      if (block.classList.contains('swf-split')) {
        toggleBtn.classList.remove('swf-hidden');
        toggleBtn.textContent = '✕';
        toggleBtn.title = (cfg && cfg.closeSplitTip) || 'Live-Vorschau schließen';
      } else if (isPreviewTabActive() || replaceEdit) {
        toggleBtn.classList.remove('swf-hidden');
        toggleBtn.textContent = (cfg && cfg.openSplitLabel) || 'Splitview';
        toggleBtn.title = (cfg && cfg.openSplitTip) || 'Splitview einblenden';
      } else {
        toggleBtn.classList.add('swf-hidden');
      }
    }

    function syncTabSelection(isSplit) {
      if (stdSplitLink) {
        if (isSplit) {
          if (editTab) editTab.classList.remove('selected');
          if (previewTab) previewTab.classList.remove('selected');
          stdSplitLink.classList.add('selected');
        } else if (!replaceEdit || (previewTab && previewTab.classList.contains('selected'))) {
          stdSplitLink.classList.remove('selected');
        }
      }
      if (rweTop) {
        if (isSplit) {
          rweTop.textTab.classList.remove('selected');
          rweTop.visualTab.classList.remove('selected');
          rweTop.previewTab.classList.remove('selected');
          rweTop.splitLink.classList.add('selected');
        } else if (!replaceEdit || rweTop.visualTab.classList.contains('selected') || rweTop.previewTab.classList.contains('selected')) {
          rweTop.splitLink.classList.remove('selected');
        }
      }
      if (rweBottom) {
        if (isSplit) {
          rweBottom.textTab.classList.remove('active');
          rweBottom.visualTab.classList.remove('active');
          rweBottom.previewTab.classList.remove('active');
          rweBottom.splitLink.classList.add('active');
        } else if (!replaceEdit || rweBottom.visualTab.classList.contains('active') || rweBottom.previewTab.classList.contains('active')) {
          rweBottom.splitLink.classList.remove('active');
        }
      }
    }

    function enableSplit(savePref) {
      userShowPreviewTab = false;
      block.classList.add('swf-split');
      if (toolbar) toolbar.classList.remove('hidden');
      textarea.classList.remove('hidden');
      preview.classList.remove('hidden');
      applyTabVisibility(true);
      syncTabSelection(true);
      syncHeight();
      renderPreview(true);
      updateToggleButton();
      if (savePref) {
        try { localStorage.setItem(STORAGE_KEY, 'split'); } catch (e) { }
      }
    }

    function leaveSplit(saveEditPref) {
      if (timer) { clearTimeout(timer); timer = null; }
      if (ctrl && typeof ctrl.abort === 'function') ctrl.abort();
      clearPreviewHighlight();
      clearEditorHighlight();
      block.classList.remove('swf-split');
      applyTabVisibility(false);
      syncTabSelection(false);
      preview.style.height = '';
      preview.style.maxHeight = '';
      preview.style.minHeight = '';
      updateToggleButton();
      if (saveEditPref) {
        try { localStorage.setItem(STORAGE_KEY, 'edit'); } catch (e) { }
      }
    }

    toggleBtn.addEventListener('click', function (e) {
      e.preventDefault();
      e.stopPropagation();
      if (block.classList.contains('swf-split')) {
        userShowPreviewTab = true;
        leaveSplit(true);
        if (toolbar) toolbar.classList.remove('hidden');
        textarea.classList.remove('hidden');
        preview.classList.add('hidden');
        if (!replaceEdit) {
          if (rweBottom) rweBottom.textTab.click();
          else if (rweTop) rweTop.textTab.click();
          else if (editTab) editTab.classList.add('selected');
        }
        updateToggleButton();
        textarea.focus();
      } else {
        userShowPreviewTab = false;
        if (rweBottom && !rweBottom.textTab.classList.contains('active')) {
          rweBottom.textTab.click();
        } else if (rweTop && !rweTop.textTab.classList.contains('selected')) {
          rweTop.textTab.click();
        } else if (stdSplitLink && previewTab && previewTab.classList.contains('selected') && editTab) {
          editTab.click();
        }
        enableSplit(true);
        textarea.focus();
      }
    });

    function makeSplitTab(isRweBottom) {
      var li = document.createElement('li');
      var link = document.createElement('a');
      link.href = '#';
      link.className = 'tab-split';
      if (isRweBottom) link.setAttribute('data-type', 'split');
      link.textContent = tabLabel;
      if (cfg && cfg.tip) link.title = cfg.tip;
      li.appendChild(link);
      return { li: li, link: link };
    }

    function bindRweTabs(tabs, activeCls) {
      tabs.splitLink.addEventListener('click', function (e) {
        e.preventDefault();
        e.stopPropagation();
        if (block.classList.contains('swf-split')) {
          textarea.focus();
          return;
        }
        if (!tabs.textTab.classList.contains(activeCls)) {
          if (document.activeElement && typeof document.activeElement.blur === 'function') {
            document.activeElement.blur();
          }
          tabs.textTab.click();
        }
        enableSplit(true);
        textarea.focus();
      });

      tabs.textTab.addEventListener('click', function () {
        tabs.previewTab.classList.remove(activeCls);
        if (block.classList.contains('swf-split')) {
          leaveSplit(true);
          if (toolbar) toolbar.classList.remove('hidden');
          textarea.classList.remove('hidden');
          preview.classList.add('hidden');
          tabs.textTab.classList.add(activeCls);
        }
        updateToggleButton();
      });

      tabs.visualTab.addEventListener('click', function () {
        tabs.previewTab.classList.remove(activeCls);
        if (block.classList.contains('swf-split')) {
          leaveSplit(false);
          preview.classList.add('hidden');
        }
        updateToggleButton();
      });

      tabs.previewTab.addEventListener('click', function () {
        if (block.classList.contains('swf-split')) {
          leaveSplit(false);
          preview.classList.add('hidden');
        }
        tabs.textTab.classList.remove(activeCls);
        tabs.visualTab.classList.remove(activeCls);
        tabs.splitLink.classList.remove(activeCls);
        tabs.previewTab.classList.add(activeCls);
        updateToggleButton();
      });
    }

    function attachRweBottom(rweTabEl) {
      if (!rweTabEl || rweTabEl.getAttribute('data-swf-rwe-bound')) return;
      var ul = rweTabEl.querySelector('ul');
      var textTab = ul && ul.querySelector('a[data-type="text"]');
      var visualTab = ul && ul.querySelector('a[data-type="visual"]');
      var rwePreviewTab = ul && ul.querySelector('a[data-type="preview"]');
      if (!ul || !textTab || !visualTab || !rwePreviewTab) return;

      rweTabEl.setAttribute('data-swf-rwe-bound', '1');
      var created = makeSplitTab(true);
      // Order: Markdown, Splitview, Visual Editor, Vorschau
      ul.insertBefore(created.li, visualTab.parentNode);

      rweBottom = {
        textTab: textTab,
        visualTab: visualTab,
        previewTab: rwePreviewTab,
        splitLink: created.link
      };
      bindRweTabs(rweBottom, 'active');

      if (block.classList.contains('swf-split')) {
        applyTabVisibility(true);
        syncTabSelection(true);
      } else {
        applyTabVisibility(false);
        if (replaceEdit && textTab.classList.contains('active')) {
          created.link.classList.add('active');
        }
      }
      updateToggleButton();

      // Sync with RWE's async TinyMCE postInit -> _changeMode(defaultMode)
      new MutationObserver(function () {
        if (!block.classList.contains('swf-split')) {
          if (replaceEdit && textTab.classList.contains('active')) {
            created.link.classList.add('active');
          }
          return;
        }
        if (visualTab.classList.contains('active') || rwePreviewTab.classList.contains('active')) {
          leaveSplit(false);
          preview.classList.add('hidden');
        } else if (textTab.classList.contains('active')) {
          syncTabSelection(true);
        }
      }).observe(ul, { attributes: true, attributeFilter: ['class'], subtree: true });
    }

    function attachRweTop() {
      var textTab = tabsUl.querySelector('a.tab-rwe-text');
      var visualTab = tabsUl.querySelector('a.tab-rwe-visual');
      var rwePreviewTab = tabsUl.querySelector('a.tab-rwe-preview');
      if (!textTab || !visualTab || !rwePreviewTab) return;
      if (tabsUl.getAttribute('data-swf-rwe-top-bound')) return;

      tabsUl.setAttribute('data-swf-rwe-top-bound', '1');
      // Remove any earlier standard tabs left behind because RWE only removes the first two <li> children
      ['a.tab-split', 'a.tab-edit', 'a.tab-preview'].forEach(function (sel) {
        var el = tabsUl.querySelector(sel);
        if (el && el.parentNode && el.parentNode.parentNode) {
          el.parentNode.parentNode.removeChild(el.parentNode);
        }
      });
      stdSplitLink = null;

      var created = makeSplitTab(false);
      tabsUl.insertBefore(created.li, visualTab.parentNode);

      rweTop = {
        textTab: textTab,
        visualTab: visualTab,
        previewTab: rwePreviewTab,
        splitLink: created.link
      };
      bindRweTabs(rweTop, 'selected');

      if (block.classList.contains('swf-split')) {
        applyTabVisibility(true);
        syncTabSelection(true);
      } else {
        applyTabVisibility(false);
        if (replaceEdit && textTab.classList.contains('selected')) {
          created.link.classList.add('selected');
        }
      }
      updateToggleButton();

      new MutationObserver(function () {
        if (!block.classList.contains('swf-split')) {
          if (replaceEdit && textTab.classList.contains('selected')) {
            created.link.classList.add('selected');
          }
          return;
        }
        if (visualTab.classList.contains('selected') || rwePreviewTab.classList.contains('selected')) {
          leaveSplit(false);
          preview.classList.add('hidden');
        } else if (textTab.classList.contains('selected')) {
          syncTabSelection(true);
        }
      }).observe(tabsUl, { attributes: true, attributeFilter: ['class'], subtree: true });
    }

    // Standard Redmine tabs (when RWE is not active)
    if (editTab && previewTab) {
      var createdStd = makeSplitTab(false);
      tabsUl.insertBefore(createdStd.li, previewTab.parentNode);
      stdSplitLink = createdStd.link;

      stdSplitLink.addEventListener('click', function (e) {
        e.preventDefault();
        if (block.classList.contains('swf-split')) {
          textarea.focus();
        } else {
          enableSplit(true);
          textarea.focus();
        }
      });

      editTab.addEventListener('click', function () {
        if (block.classList.contains('swf-split')) {
          leaveSplit(true);
          if (toolbar) toolbar.classList.remove('hidden');
          textarea.classList.remove('hidden');
          preview.classList.add('hidden');
          editTab.classList.add('selected');
        }
        updateToggleButton();
      });

      previewTab.addEventListener('click', function () {
        if (block.classList.contains('swf-split')) {
          leaveSplit(false);
          if (toolbar) toolbar.classList.add('hidden');
          textarea.classList.add('hidden');
          preview.classList.remove('hidden');
          previewTab.classList.add('selected');
        } else {
          if (stdSplitLink) stdSplitLink.classList.remove('selected');
        }
        updateToggleButton();
      });

      applyTabVisibility(false);
      if (replaceEdit && editTab.classList.contains('selected')) {
        stdSplitLink.classList.add('selected');
      }
      updateToggleButton();
    }

    // Check if RWE already initialized, and observe for late RWE initialization
    var existingRweTab = block.querySelector('.wysiwyg-editor-tab');
    if (existingRweTab) attachRweBottom(existingRweTab);
    attachRweTop();

    new MutationObserver(function () {
      var rweTabEl = block.querySelector('.wysiwyg-editor-tab');
      if (rweTabEl) attachRweBottom(rweTabEl);
      attachRweTop();
    }).observe(block, { childList: true, subtree: true });

    textarea.addEventListener('input', function () {
      clearEditorHighlight();
      scheduleRender();
    });
    textarea.addEventListener('scroll', function () {
      if (editorMirror.classList.contains('swf-active')) {
        editorMirror.scrollTop = textarea.scrollTop;
      }
      syncScrollFromEditor();
    });
    preview.addEventListener('scroll', syncScrollFromPreview);

    var editorSelRaf = null;
    function scheduleEditorSelSync() {
      if (document.activeElement !== textarea) return;
      clearEditorHighlight();
      if (editorSelRaf) window.cancelAnimationFrame(editorSelRaf);
      editorSelRaf = window.requestAnimationFrame(function () {
        editorSelRaf = null;
        syncSelectionFromEditor();
      });
    }
    textarea.addEventListener('select', scheduleEditorSelSync);
    textarea.addEventListener('mouseup', scheduleEditorSelSync);
    textarea.addEventListener('keyup', scheduleEditorSelSync);
    textarea.addEventListener('focus', clearEditorHighlight);

    var previewSelTimer = null;
    function schedulePreviewSelSync() {
      if (previewSelTimer) clearTimeout(previewSelTimer);
      previewSelTimer = setTimeout(syncSelectionFromPreview, 30);
    }
    preview.addEventListener('mouseup', schedulePreviewSelSync);
    preview.addEventListener('keyup', schedulePreviewSelSync);
    document.addEventListener('selectionchange', function () {
      if (!block.classList.contains('swf-split') || syncingSelection) return;
      if (document.activeElement === textarea) return;
      var sel = window.getSelection();
      if (!sel || sel.rangeCount === 0 || sel.isCollapsed) {
        clearEditorHighlight();
        return;
      }
      if (preview.contains(sel.anchorNode) && preview.contains(sel.focusNode)) {
        schedulePreviewSelSync();
      }
    });

    if (toolbar) {
      toolbar.addEventListener('click', function (e) {
        if (e.target && e.target.closest('button')) {
          setTimeout(scheduleRender, 20);
        }
      });
    }

    if (typeof ResizeObserver !== 'undefined') {
      new ResizeObserver(syncHeight).observe(textarea);
    } else {
      window.addEventListener('resize', syncHeight);
      textarea.addEventListener('mouseup', syncHeight);
    }

    // Restore user preference (default: split on wide screens for the main wiki editor)
    var saved = null;
    try { saved = localStorage.getItem(STORAGE_KEY); } catch (e) { }
    var isMainWikiEditor = textarea.id === 'content_text';
    if ((saved === 'split' || (saved === null && isMainWikiEditor)) && window.innerWidth > 900) {
      enableSplit(false);
    }
  }

  function init() {
    var cfg = window.SWF_LIVE_PREVIEW || {};
    Array.prototype.forEach.call(document.querySelectorAll('.jstBlock'), function (b) {
      initBlock(b, cfg);
    });
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
  else init();
})();
