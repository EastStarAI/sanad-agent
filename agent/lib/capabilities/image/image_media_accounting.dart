/// Model-facing token accounting for images (Task 635, extracted from the
/// compaction token estimator so the image owner and estimator share one
/// pricing formula).
abstract final class ImageMediaAccounting {
  /// Model-facing image accounting (tile class used by OpenAI-compatible
  /// vision pricing): a base charge per image plus a charge per 512x512 tile
  /// after the image is fitted to the model's maximum edge and its shortest
  /// side is scaled to the model's minimum short side.
  static const int imageBaseTokens = 85;
  static const int imageTileTokens = 170;
  static const int imageTileEdge = 512;
  static const int imageMaxEdge = 2048;
  static const int imageMinShortSide = 768;

  /// Upper bound for one image whose dimensions are not known: the largest
  /// supported model-facing image (2048x2048) at the high-detail tile grid.
  static const int maxImageTokensPerImage =
      imageBaseTokens + imageTileTokens * 16;

  /// Model-facing cost of one image at the requested detail.
  static int estimateImageTokens({
    required int width,
    required int height,
    bool lowDetail = false,
  }) {
    if (width <= 0 || height <= 0) {
      return 0;
    }
    if (lowDetail) {
      return imageBaseTokens;
    }
    var scaledWidth = width;
    var scaledHeight = height;
    final longest = width > height ? width : height;
    if (longest > imageMaxEdge) {
      final scale = imageMaxEdge / longest;
      scaledWidth = _scaledPixels(width * scale);
      scaledHeight = _scaledPixels(height * scale);
    }
    final shortest = scaledWidth < scaledHeight ? scaledWidth : scaledHeight;
    if (shortest < imageMinShortSide) {
      final scale = imageMinShortSide / shortest;
      scaledWidth = _scaledPixels(scaledWidth * scale);
      scaledHeight = _scaledPixels(scaledHeight * scale);
    }
    final tilesWide = (scaledWidth / imageTileEdge).ceil();
    final tilesHigh = (scaledHeight / imageTileEdge).ceil();
    final tiled = imageBaseTokens + imageTileTokens * tilesWide * tilesHigh;
    return tiled > maxImageTokensPerImage ? maxImageTokensPerImage : tiled;
  }

  static int _scaledPixels(double value) {
    final rounded = value.round();
    return rounded < 1 ? 1 : rounded;
  }
}
