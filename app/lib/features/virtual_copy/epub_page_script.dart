/// Helpers installed in the EPUB viewer's page (epub.js, with its `book`
/// and `rendition` globals). They describe spots in a chapter by the index
/// of a letter or digit in the chapter's text (lowercased, the same "key"
/// as `TextKey`), which the app maps to the stored chapter text.
///
/// * `bbSpine()`: the book's files, in reading order: `[{index, url}]`.
/// * `bbChapterKey(index)`: the key of spine item `index`.
/// * `bbPageStart()`: where the page on screen starts and ends:
///   `{index, keyIndex, endKeyIndex}`, or null.
/// * `bbDisplay(index, keyIndex)`: shows the page holding that spot.
/// * `bbRangeKeys(cfiRange)`: a range as `{index, start, end}` (end
///   exclusive), or null.
/// * `bbRangeCfi(index, start, end)`: the CFI range of key indexes
///   start..end of spine item `index`.
/// * `bbMark(cfiRange, color)` / `bbUnmark(cfiRange)`: draws or removes a
///   highlight; tapping one reports it to the viewer's annotation callback.
/// * `bbSelection()`: the text selected on screen, as
///   `{cfi, text, left, top, width, height}` (the box in the viewer's CSS
///   pixels), or null. On macOS the viewer doesn't report selections, so the
///   app asks for it.
const epubPageScript = r'''
(function () {
  var KEY = /[\p{L}\p{N}]/gu;
  var walks = {};

  function keyOf(text) {
    var out = '';
    var m;
    KEY.lastIndex = 0;
    while ((m = KEY.exec(text))) out += m[0].toLowerCase();
    return out;
  }

  // The chapter's text nodes, in order, and where each starts in its key.
  function walk(section) {
    if (walks[section.index]) return Promise.resolve(walks[section.index]);
    return section.load(book.load.bind(book)).then(function () {
      var doc = section.document;
      var body = doc.body || doc.getElementsByTagName('body')[0] ||
        doc.documentElement;
      var tw = doc.createTreeWalker(body, NodeFilter.SHOW_TEXT, null);
      var nodes = [], starts = [], parts = [], length = 0, n;
      while ((n = tw.nextNode())) {
        var tag = n.parentNode && n.parentNode.nodeName.toLowerCase();
        if (tag === 'script' || tag === 'style') continue;
        var k = keyOf(n.nodeValue);
        nodes.push(n);
        starts.push(length);
        parts.push(k);
        length += k.length;
      }
      var w = { section: section, doc: doc, nodes: nodes, starts: starts,
        key: parts.join('') };
      walks[section.index] = w;
      return w;
    });
  }

  // Key index of the first letter or digit at or after a point.
  function keyAt(w, container, offset) {
    var point = w.doc.createRange();
    point.setStart(container, offset);
    point.collapse(true);
    for (var i = 0; i < w.nodes.length; i++) {
      var node = w.nodes[i];
      if (point.comparePoint(node, node.nodeValue.length) < 0) continue;
      if (node === container) {
        return w.starts[i] + keyOf(node.nodeValue.slice(0, offset)).length;
      }
      return w.starts[i];
    }
    return w.key.length;
  }

  // The text node and offset where key index k starts (or, with after,
  // just past it).
  function letterPoint(w, k, after) {
    var i = w.nodes.length - 1;
    while (i > 0 && w.starts[i] > k) i--;
    // Skip nodes with no letters or digits of their own.
    while (i + 1 < w.nodes.length && w.starts[i + 1] <= k) i++;
    var node = w.nodes[i];
    if (!node) return null;
    var text = node.nodeValue, seen = w.starts[i], m;
    KEY.lastIndex = 0;
    while ((m = KEY.exec(text))) {
      var next = seen + m[0].toLowerCase().length;
      if (next > k) {
        return { node: node, offset: after ? m.index + m[0].length : m.index };
      }
      seen = next;
    }
    return { node: node, offset: text.length };
  }

  // epub.js places a highlight once, when drawn, and again only when the
  // chapter's frame changes size. Pictures and fonts that load later move
  // the text without that, leaving highlights over the wrong lines, so they
  // are placed again then and after each page turn.
  var redrawQueued = false;
  function redrawMarks() {
    if (redrawQueued) return;
    redrawQueued = true;
    setTimeout(function () {
      redrawQueued = false;
      var views = rendition.manager && rendition.manager.views;
      if (!views) return;
      views.all().forEach(function (view) {
        if (view.pane) view.pane.render();
      });
    }, 50);
  }

  function watchLayout(contents) {
    var doc = contents.document;
    if (!doc) return;
    var pictures = doc.querySelectorAll('img, image');
    for (var i = 0; i < pictures.length; i++) {
      pictures[i].addEventListener('load', redrawMarks);
    }
    if (doc.fonts && doc.fonts.ready) doc.fonts.ready.then(redrawMarks);
  }

  // epub.js waits for animation frames to turn pages and to record where it
  // is. In the macOS app those frames can stop coming, which leaves a jump
  // half done (the page stays put, or its new place is never recorded).
  // Each wait now also ends on a timer, whichever comes first.
  var nativeFrame = window.requestAnimationFrame.bind(window);
  function frameOrTimer(cb) {
    var done = false;
    function go(time) {
      if (done) return;
      done = true;
      cb(time === undefined ? performance.now() : time);
    }
    nativeFrame(go);
    setTimeout(go, 100);
    return 0;
  }
  window.requestAnimationFrame = frameOrTimer;
  [rendition.q, rendition.manager && rendition.manager.q].forEach(function (q) {
    if (q) q.tick = frameOrTimer;
  });

  rendition.hooks.content.register(watchLayout);
  rendition.getContents().forEach(watchLayout);
  rendition.on('relocated', redrawMarks);

  window.bbSpine = function () {
    return book.spine.spineItems.map(function (s) {
      return { index: s.index, url: decodeURIComponent(s.url || s.href || '') };
    });
  };

  window.bbChapterKey = function (index) {
    return walk(book.spine.get(index)).then(function (w) { return w.key; });
  };

  window.bbPageStart = function () {
    var loc = rendition.currentLocation();
    var cfi = loc && loc.start && loc.start.cfi;
    if (!cfi) return null;
    var section = book.spine.get(cfi);
    if (!section) return null;
    return walk(section).then(function (w) {
      var range = new ePub.CFI(cfi).toRange(w.doc);
      if (!range) return null;
      var end = loc.end && loc.end.cfi &&
        book.spine.get(loc.end.cfi) === section
        ? new ePub.CFI(loc.end.cfi).toRange(w.doc) : null;
      return {
        index: section.index,
        keyIndex: keyAt(w, range.startContainer, range.startOffset),
        endKeyIndex: end
          ? keyAt(w, end.startContainer, end.startOffset) : w.key.length
      };
    });
  };

  window.bbRangeKeys = function (cfiRange) {
    var section = book.spine.get(cfiRange);
    if (!section) return null;
    return walk(section).then(function (w) {
      var range = new ePub.CFI(cfiRange).toRange(w.doc);
      if (!range) return null;
      return {
        index: section.index,
        start: keyAt(w, range.startContainer, range.startOffset),
        end: keyAt(w, range.endContainer, range.endOffset)
      };
    });
  };

  window.bbRangeCfi = function (index, start, end) {
    var section = book.spine.get(index);
    return walk(section).then(function (w) {
      if (end <= start) return null;
      var a = letterPoint(w, start, false);
      var b = letterPoint(w, end - 1, true);
      if (!a || !b) return null;
      var range = w.doc.createRange();
      range.setStart(a.node, a.offset);
      range.setEnd(b.node, b.offset);
      return new ePub.CFI(range, section.cfiBase).toString();
    });
  };

  window.bbSelection = function () {
    var all = rendition.getContents();
    for (var i = 0; i < all.length; i++) {
      var contents = all[i];
      try {
        var sel = contents.window.getSelection();
        if (!sel || sel.rangeCount === 0) continue;
        var range = sel.getRangeAt(0);
        var text = sel.toString();
        if (!range || range.collapsed || !text.trim()) continue;
        var box = range.getBoundingClientRect();
        var frame = contents.document.defaultView.frameElement;
        var at = frame ? frame.getBoundingClientRect() : { left: 0, top: 0 };
        return {
          cfi: contents.cfiFromRange(range),
          text: text,
          left: at.left + box.left,
          top: at.top + box.top,
          width: box.width,
          height: box.height
        };
      } catch (e) {
        // Look in the next frame.
      }
    }
    return null;
  };

  window.bbMark = function (cfiRange, color) {
    rendition.annotations.remove(cfiRange, 'highlight');
    rendition.annotations.highlight(cfiRange, {}, null, 'bb-mark', {
      'fill': color, 'fill-opacity': '0.45', 'mix-blend-mode': 'multiply'
    });
    redrawMarks();
    return true;
  };

  window.bbUnmark = function (cfiRange) {
    rendition.annotations.remove(cfiRange, 'highlight');
    return true;
  };

  // The viewer reports the book loaded before epub.js has finished showing
  // its first page; a jump made before then is undone when it finishes.
  var firstShown = new Promise(function (resolve) {
    if (rendition.location && rendition.location.start) return resolve();
    rendition.once('relocated', function () { resolve(); });
    setTimeout(resolve, 10000);
  });

  function show(target) {
    return firstShown.then(function () { return rendition.display(target); });
  }

  window.bbDisplay = function (index, keyIndex) {
    var section = book.spine.get(index);
    return walk(section).then(function (w) {
      var p = letterPoint(w, keyIndex, false);
      if (!p) return show(section.href);
      var range = w.doc.createRange();
      range.setStart(p.node, p.offset);
      range.collapse(true);
      var cfi = new ePub.CFI(range, section.cfiBase).toString();
      return show(cfi).then(function () { return cfi; });
    });
  };
})();
''';
