import 'package:book_buddy_app/features/virtual_copy/paged_pdf_layout.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Laying a PDF out one page at a time.
void main() {
  const page = Size(504, 661); // DDIA's page size in points
  final pages = List.filled(5, page);

  PagedPdfLayout laidOut(Size view) =>
      PagedPdfLayout(marginFraction: 0)..viewSize = view;

  test('each page gets a slot of the view\'s shape that holds it', () {
    for (final view in const [Size(800, 1200), Size(1280, 760)]) {
      final layout = laidOut(view).layoutSizes(pages);
      final slot = PagedPdfLayout.slotWidth(layout);
      expect(
        slot / layout.documentSize.height,
        closeTo(view.width / view.height, 1e-9),
      );
      for (final (i, r) in layout.pageLayouts.indexed) {
        expect(r.size, page);
        expect(r.center.dx, closeTo(slot * (i + 0.5), 1e-9));
        expect(r.top, greaterThanOrEqualTo(0));
        expect(r.bottom, lessThanOrEqualTo(layout.documentSize.height));
        expect(r.width, lessThanOrEqualTo(slot + 1e-9));
      }
    }
  });

  test('at the fit zoom one page fills the view, as large as it fits', () {
    // Portrait: the page fits the width; landscape: the height.
    const portrait = Size(800, 1200);
    var layout = laidOut(portrait).layoutSizes(pages);
    var zoom = PagedPdfLayout.fitZoom(layout, portrait);
    expect(page.width * zoom, closeTo(portrait.width, 1e-6));

    const landscape = Size(1280, 760);
    layout = laidOut(landscape).layoutSizes(pages);
    zoom = PagedPdfLayout.fitZoom(layout, landscape);
    expect(page.height * zoom, closeTo(landscape.height, 1e-6));
    expect(PagedPdfLayout.slotWidth(layout) * zoom, closeTo(1280, 1e-6));
  });

  test('a margin keeps the page off the edges', () {
    const view = Size(800, 1200);
    final layout = (PagedPdfLayout(
      marginFraction: 0.02,
    )..viewSize = view).layoutSizes(pages);
    final zoom = PagedPdfLayout.fitZoom(layout, view);
    expect(page.width * zoom, lessThan(view.width));
    expect(page.width * zoom, greaterThan(view.width * 0.9));
  });

  test('going to a page shows it, and the page on screen is found', () {
    const view = Size(1280, 760);
    final layout = laidOut(view).layoutSizes(pages);
    for (var n = 1; n <= pages.length; n++) {
      final m = PagedPdfLayout.matrixForPage(layout, view, n);
      expect(PagedPdfLayout.pageAt(layout, view, m), n);
      // The page's middle is in the middle of the view.
      final centre = MatrixUtils.transformPoint(
        m,
        layout.pageLayouts[n - 1].center,
      );
      expect(centre.dx, closeTo(view.width / 2, 1e-6));
      expect(centre.dy, closeTo(view.height / 2, 1e-6));
      expect(
        PagedPdfLayout.isFitted(layout, view, m.getMaxScaleOnAxis()),
        isTrue,
      );
    }
    // Dragged a bit less than half a page: still page 2; a bit more: page 3.
    final m2 = PagedPdfLayout.matrixForPage(layout, view, 2);
    Matrix4 dragged(double dx) =>
        m2.clone()..setTranslationRaw(m2.getTranslation().x - dx, 0, 0);
    expect(PagedPdfLayout.pageAt(layout, view, dragged(600)), 2);
    expect(PagedPdfLayout.pageAt(layout, view, dragged(700)), 3);
    // Past either end: the first or last page.
    expect(PagedPdfLayout.pageAt(layout, view, dragged(-5000)), 1);
    expect(PagedPdfLayout.pageAt(layout, view, dragged(50000)), 5);
    // Zoomed in is not fitted.
    final zoom = PagedPdfLayout.fitZoom(layout, view);
    expect(PagedPdfLayout.isFitted(layout, view, zoom * 1.5), isFalse);
  });

  group('flicking', () {
    ScrollMetrics at(double pixels) => FixedScrollMetrics(
      pixels: pixels,
      minScrollExtent: 0,
      maxScrollExtent: 4 * 1000,
      viewportDimension: 1000,
      axisDirection: AxisDirection.right,
      devicePixelRatio: 1,
    );

    double settle(ScrollPhysics physics, double pixels, double velocity) {
      final sim = physics.createBallisticSimulation(at(pixels), velocity);
      return sim == null ? pixels : sim.x(10);
    }

    test('a flick turns one whole page while the page fills the view', () {
      final physics = PagedScrollPhysics(isFitted: () => true);
      expect(settle(physics, 1100, 800), closeTo(2000, 1));
      expect(settle(physics, 1900, -800), closeTo(1000, 1));
    });

    test('zoomed in, a flick just glides', () {
      final physics = PagedScrollPhysics(isFitted: () => false);
      final end = settle(physics, 1100, 800);
      expect(end, greaterThan(1100));
      expect(end % 1000, isNot(closeTo(0, 1)));
    });
  });
}
