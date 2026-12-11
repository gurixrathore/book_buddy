import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';

/// One PDF page at a time: pages sit side by side, each in a slot with the
/// view's shape, so at the "fit" zoom exactly one page fills the view and a
/// flick moves by one view width (one page).
class PagedPdfLayout {
  PagedPdfLayout({this.marginFraction = 0.015});

  /// Space kept around a page, as a share of the slot's height.
  final double marginFraction;

  /// The viewer's current size, updated by the screen before each layout.
  Size viewSize = Size.zero;

  /// Slot size for pages of [pageSizes] in a view of [view]'s shape.
  Size slotSize(List<Size> pageSizes, Size view) {
    final aspect = view.width > 0 && view.height > 0
        ? view.width / view.height
        : 1.0;
    var height = 1.0;
    for (final p in pageSizes) {
      height = math.max(height, math.max(p.height, p.width / aspect));
    }
    height *= 1 + 2 * marginFraction;
    return Size(height * aspect, height);
  }

  /// Page rectangles, each centred in its slot, for [pageSizes].
  PdfPageLayout layoutSizes(List<Size> pageSizes) {
    final slot = slotSize(pageSizes, viewSize);
    return PdfPageLayout(
      pageLayouts: [
        for (final (i, p) in pageSizes.indexed)
          Rect.fromCenter(
            center: Offset(slot.width * (i + 0.5), slot.height / 2),
            width: p.width,
            height: p.height,
          ),
      ],
      documentSize: Size(slot.width * pageSizes.length, slot.height),
    );
  }

  /// For [PdfViewerParams.layoutPages].
  PdfPageLayout layoutPages(List<PdfPage> pages, PdfViewerParams params) =>
      layoutSizes([for (final p in pages) Size(p.width, p.height)]);

  /// Zoom at which one slot exactly fills [view].
  static double fitZoom(PdfPageLayout layout, Size view) =>
      layout.documentSize.height > 0
      ? view.height / layout.documentSize.height
      : 1.0;

  /// Width of one slot in document units.
  static double slotWidth(PdfPageLayout layout) =>
      layout.pageLayouts.isEmpty
      ? layout.documentSize.width
      : layout.documentSize.width / layout.pageLayouts.length;

  /// The transform that shows page [pageNumber] (1-based) filling [view].
  static Matrix4 matrixForPage(
    PdfPageLayout layout,
    Size view,
    int pageNumber,
  ) {
    final zoom = fitZoom(layout, view);
    final index = (pageNumber - 1).clamp(0, layout.pageLayouts.length - 1);
    return Matrix4.diagonal3Values(zoom, zoom, zoom)
      ..setTranslationRaw(-index * slotWidth(layout) * zoom, 0, 0);
  }

  /// The page whose slot holds the middle of the view under [matrix].
  static int pageAt(PdfPageLayout layout, Size view, Matrix4 matrix) {
    final zoom = matrix.getMaxScaleOnAxis();
    final left = -matrix.getTranslation().x / zoom;
    final middle = left + view.width / zoom / 2;
    final count = layout.pageLayouts.length;
    return ((middle / slotWidth(layout)).floor() + 1).clamp(1, count);
  }

  /// Whether [zoom] is (about) the fit zoom, where pages turn by flicking;
  /// zoomed in further, dragging pans around the page instead.
  static bool isFitted(PdfPageLayout layout, Size view, double zoom) =>
      zoom <= fitZoom(layout, view) * 1.02;
}

/// Opens at the requested page filling the view, never zooms out past one
/// page, and refits the current page when the view changes shape.
class PagedSizeDelegateProvider extends PdfViewerSizeDelegateProvider {
  const PagedSizeDelegateProvider({required this.currentPage});

  /// The page the reader is on, to keep after a rotation.
  final int? Function() currentPage;

  @override
  PdfViewerSizeDelegate create() => _PagedSizeDelegate(currentPage);

  @override
  bool operator ==(Object other) =>
      other is PagedSizeDelegateProvider && other.currentPage == currentPage;

  @override
  int get hashCode => currentPage.hashCode;
}

class _PagedSizeDelegate implements PdfViewerSizeDelegate {
  _PagedSizeDelegate(this._currentPage);

  final int? Function() _currentPage;
  PdfViewerController? _controller;

  @override
  void init(PdfViewerController controller) => _controller = controller;

  @override
  void dispose() => _controller = null;

  @override
  double get onePassRenderingScaleThreshold => 200 / 72;

  @override
  PdfViewerLayoutMetrics calculateMetrics({
    required Size viewSize,
    required PdfPageLayout? layout,
    required int? pageNumber,
    required double pageMargin,
    required EdgeInsets? boundaryMargin,
  }) {
    final fit = layout == null ? 1.0 : PagedPdfLayout.fitZoom(layout, viewSize);
    return PdfViewerLayoutMetrics(
      minScale: fit,
      maxScale: math.max(8.0, fit * 4),
      coverScale: fit,
      alternativeFitScale: fit,
    );
  }

  void _show(PdfPageLayout? layout, Size view, int? page) {
    final controller = _controller;
    if (controller == null || layout == null || page == null) return;
    controller.stopInteractiveViewerAnimation();
    controller.value = PagedPdfLayout.matrixForPage(layout, view, page);
  }

  @override
  void onLayoutInitialized({
    required PdfViewerLayoutSnapshot state,
    required int initialPageNumber,
    required double coverScale,
    required double? alternativeFitScale,
    required PdfPageLayout layout,
    required PdfDocument document,
  }) => _show(layout, state.viewSize, initialPageNumber);

  @override
  void onLayoutUpdate({
    required PdfViewerLayoutSnapshot oldState,
    required PdfViewerLayoutSnapshot newState,
    required double currentZoom,
    required Rect oldVisibleRect,
    required int? anchorPageNumber,
    required bool isLayoutChanged,
    required bool isViewSizeChanged,
  }) => _show(
    newState.layout,
    newState.viewSize,
    _currentPage() ?? anchorPageNumber,
  );
}

/// Flicks turn whole pages while a page fills the view; zoomed in, panning
/// is free.
class PagedScrollPhysics extends ScrollPhysics {
  const PagedScrollPhysics({required this.isFitted, super.parent});

  /// Whether a page currently fills the view.
  final bool Function() isFitted;

  static const _pages = PageScrollPhysics(parent: ClampingScrollPhysics());
  static const _free = ClampingScrollPhysics();

  ScrollPhysics get _active => isFitted() ? _pages : _free;

  @override
  PagedScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      PagedScrollPhysics(isFitted: isFitted, parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) =>
      _active.applyPhysicsToUserOffset(position, offset);

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) =>
      _active.applyBoundaryConditions(position, value);

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) => _active.createBallisticSimulation(position, velocity);
}
