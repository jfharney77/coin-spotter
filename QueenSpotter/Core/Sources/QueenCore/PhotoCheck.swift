import Foundation

/// What the phone makes of a still photo before anything is sent.
public enum PhotoQuality: String, Sendable, Hashable, Codable, CaseIterable {
  case good
  /// Motion or focus blur across the comb.
  case blurred
  case tooDark
  case tooBright
  /// No part of the photo is comb-coloured.
  case notComb
}

/// The photo check's answer and the measurements behind it.
public struct PhotoAssessment: Sendable, Hashable, Codable {
  /// One cell of the grid the photo is cut into.
  public struct Cell: Sendable, Hashable, Codable {
    public var rect: PixelRect
    /// Fraction of the cell that is comb-coloured.
    public var combFraction: Double
    /// Variance of the Laplacian on the patch at the cell's middle; 0 for a
    /// cell that is not comb, which is not measured.
    public var sharpness: Double
    /// Enough of the cell is comb for its sharpness to mean something.
    public var isComb: Bool
    /// A comb cell below `Tuning.photoMinSharpness`.
    public var isSoft: Bool

    public init(rect: PixelRect, combFraction: Double, sharpness: Double, isComb: Bool, isSoft: Bool) {
      self.rect = rect
      self.combFraction = combFraction
      self.sharpness = sharpness
      self.isComb = isComb
      self.isSoft = isSoft
    }
  }

  public var quality: PhotoQuality
  /// The median sharpness over comb cells; 0 when there are none.
  public var sharpness: Double
  public var meanLuma: Double
  /// The grid, row by row.
  public var cells: [Cell]

  public init(quality: PhotoQuality, sharpness: Double, meanLuma: Double, cells: [Cell]) {
    self.quality = quality
    self.sharpness = sharpness
    self.meanLuma = meanLuma
    self.cells = cells
  }

  public var combCells: Int { cells.filter(\.isComb).count }
  public var softCells: Int { cells.filter(\.isSoft).count }

  /// Whether a region of the photo (a tile) lies wholly in soft comb: every
  /// comb cell it covers a real share of is soft, and there is at least one.
  /// Such a tile would cost a request and come back "too blurry".
  public func isSoft(_ rect: PixelRect) -> Bool {
    var covered = 0
    for cell in cells where cell.isComb {
      let overlap = cell.rect.box.intersection(rect.box)?.area ?? 0
      guard overlap >= PhotoCheck.coveredShare * cell.rect.box.area else { continue }
      if !cell.isSoft { return false }
      covered += 1
    }
    return covered > 0
  }
}

/// Judges a still photo on the phone, for free, before it is cut into tiles.
///
/// SceneGate judges the video stream at 320 pixels a side. The photo that
/// follows can still be blurred by a head movement during the shutter, and a
/// blurred photo would otherwise go out as six tiles, cost about 13 cents,
/// take 12 seconds and come back "too blurry".
///
/// Blur is measured per region, at the photo's own resolution, because one
/// figure for the whole photo is swamped by whatever is not comb, and because
/// a photo sharp in the middle and soft at one edge is still worth searching.
/// The photo is cut into a grid; on each cell that is comb, the variance of
/// the Laplacian is taken over a patch at the cell's middle (a patch, not the
/// whole cell, keeps the cost the same whatever the photo's size). The photo
/// fails when the median over comb cells is under `Tuning.photoMinSharpness`.
///
/// The threshold was chosen from `eval/report/sharpness.md`, which measures
/// the same figure on the evaluation images, clean and motion-blurred. Those
/// are not glasses photos: it has to be measured again on real ones.
public enum PhotoCheck {
  /// A tile "covers" a cell when it overlaps at least this share of it.
  static let coveredShare = 0.25

  public static func assess(_ photo: PixelImage) -> PhotoAssessment {
    let grid = max(Tuning.photoCheckGrid, 1)
    var cells: [PhotoAssessment.Cell] = []
    for row in 0..<grid {
      for column in 0..<grid {
        let x0 = photo.width * column / grid, x1 = photo.width * (column + 1) / grid
        let y0 = photo.height * row / grid, y1 = photo.height * (row + 1) / grid
        let rect = PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        let comb = SceneGate.combFraction(of: photo, in: rect)
        let isComb = comb >= Tuning.tileMinCombFraction
        let sharpness = isComb ? patchSharpness(of: photo, in: rect) : 0
        cells.append(
          PhotoAssessment.Cell(
            rect: rect, combFraction: comb, sharpness: sharpness, isComb: isComb,
            isSoft: isComb && sharpness < Tuning.photoMinSharpness))
      }
    }

    let combSharpness = cells.filter(\.isComb).map(\.sharpness).sorted()
    let median = Self.median(ofSorted: combSharpness)
    let luma = sampledMeanLuma(of: photo)

    // Light first, as in SceneGate: a dark or blown-out photo fails the
    // other tests too, and "hold still" would send the wearer the wrong way.
    let quality: PhotoQuality
    if luma < Tuning.tooDarkLuma {
      quality = .tooDark
    } else if luma > Tuning.tooBrightLuma {
      quality = .tooBright
    } else if combSharpness.isEmpty {
      quality = .notComb
    } else if combSharpness.count >= Tuning.photoCheckMinCombCells, median < Tuning.photoMinSharpness {
      // With only a cell or two of comb the median is one patch's word, and a
      // dense dark cluster of bees has little edge detail even when sharp.
      quality = .blurred
    } else {
      quality = .good
    }
    return PhotoAssessment(quality: quality, sharpness: median, meanLuma: luma, cells: cells)
  }

  /// Variance of the Laplacian on a square patch at the middle of `rect`.
  static func patchSharpness(of photo: PixelImage, in rect: PixelRect) -> Double {
    let side = min(Tuning.photoSharpnessPatchSide, rect.width, rect.height)
    guard side >= 3 else { return 0 }
    let patch = PixelRect(
      x: rect.x + (rect.width - side) / 2, y: rect.y + (rect.height - side) / 2, width: side, height: side)
    guard let crop = photo.crop(patch) else { return 0 }
    return SceneGate.laplacianVariance(luma: crop.lumaPlane(), width: crop.width, height: crop.height)
  }

  /// Mean brightness from a regular grid of samples; a photo has millions of
  /// pixels and a mean does not need them all.
  static func sampledMeanLuma(of photo: PixelImage) -> Double {
    let limit = max(Tuning.gateAnalysisMaxSide, 1)
    let step = max((max(photo.width, photo.height) + limit - 1) / limit, 1)
    var sum = 0
    var count = 0
    var y = step / 2
    while y < photo.height {
      var x = step / 2
      while x < photo.width {
        sum += Int(photo.luma(x: x, y: y))
        count += 1
        x += step
      }
      y += step
    }
    return count > 0 ? Double(sum) / Double(count) : 0
  }

  static func median(ofSorted values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let middle = values.count / 2
    return values.count % 2 == 1 ? values[middle] : (values[middle - 1] + values[middle]) / 2
  }
}
