/// Helpers installed in the EPUB viewer's page (epub.js, with its `book`
/// and `rendition` globals). They describe spots in a chapter by the index
/// of a letter or digit in the chapter's text (lowercased, the same "key"
/// as `TextKey`), which the app maps to the stored chapter text.
///
/// * `bbSpine()`: the book's files, in reading order: `[{index, url}]`.
/// * `bbChapterKey(index)`: the key of spine item `index`.
/// * `bbPageStart()`: where the page on screen starts:
///   `{index, keyIndex}`, or null.
/// * `bbDisplay(index, keyIndex)`: shows the page holding that spot.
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
      return {
        index: section.index,
        keyIndex: keyAt(w, range.startContainer, range.startOffset)
      };
    });
  };

  window.bbDisplay = function (index, keyIndex) {
    var section = book.spine.get(index);
    return walk(section).then(function (w) {
      var i = w.nodes.length - 1;
      while (i > 0 && w.starts[i] > keyIndex) i--;
      // Skip nodes with no letters or digits of their own.
      while (i + 1 < w.nodes.length && w.starts[i + 1] <= keyIndex) i++;
      var node = w.nodes[i];
      if (!node) return rendition.display(section.href);
      var text = node.nodeValue, offset = 0, seen = w.starts[i], m;
      KEY.lastIndex = 0;
      while ((m = KEY.exec(text))) {
        if (seen >= keyIndex) break;
        seen += m[0].toLowerCase().length;
        offset = m.index + m[0].length;
      }
      if (seen >= keyIndex && m) offset = m.index;
      var range = w.doc.createRange();
      range.setStart(node, Math.min(offset, text.length));
      range.collapse(true);
      var cfi = new ePub.CFI(range, section.cfiBase).toString();
      return rendition.display(cfi).then(function () { return cfi; });
    });
  };
})();
''';
