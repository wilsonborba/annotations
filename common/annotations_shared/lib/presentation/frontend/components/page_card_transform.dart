import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Lays out a card in page units, then applies the canvas scale to its entire
/// surface, semantics and hit targets. Zoom never changes its internal width.
class PageCardTransform extends SingleChildRenderObjectWidget {
  const PageCardTransform({
    super.key,
    required this.width,
    required this.height,
    required this.zoom,
    this.fixedHeight = true,
    required super.child,
  });
  final double width, height, zoom;
  final bool fixedHeight;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderPageCardTransform(
        width: width,
        height: height,
        zoom: zoom,
        fixedHeight: fixedHeight,
      );
  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderPageCardTransform renderObject,
  ) => renderObject.update(width, height, zoom, fixedHeight);
}

class RenderPageCardTransform extends RenderTransform {
  RenderPageCardTransform({
    required double width,
    required double height,
    required double zoom,
    required bool fixedHeight,
  }) : _width = width,
       _height = height,
       _zoom = zoom,
       _fixedHeight = fixedHeight,
       super(transform: Matrix4.diagonal3Values(zoom, zoom, 1));
  double _width, _height, _zoom;
  bool _fixedHeight;
  void update(double width, double height, double zoom, bool fixedHeight) {
    if (_width == width &&
        _height == height &&
        _zoom == zoom &&
        _fixedHeight == fixedHeight) {
      return;
    }
    _width = width;
    _height = height;
    _zoom = zoom;
    _fixedHeight = fixedHeight;
    transform = Matrix4.diagonal3Values(zoom, zoom, 1);
    markNeedsLayout();
  }

  BoxConstraints get _pageConstraints => BoxConstraints(
    minWidth: _width,
    maxWidth: _width,
    minHeight: _height,
    maxHeight: _fixedHeight ? _height : double.infinity,
  );
  @override
  void performLayout() {
    child?.layout(_pageConstraints, parentUsesSize: true);
    size = constraints.constrain(
      (child?.size ?? Size(_width, _height)) * _zoom,
    );
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.constrain(
    (child?.getDryLayout(_pageConstraints) ?? Size(_width, _height)) * _zoom,
  );
}
