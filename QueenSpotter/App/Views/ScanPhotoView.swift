import QueenCore
import SwiftUI
import UIKit

/// A scan's photo with a box round each candidate and a ring round a paint dot.
///
/// The photo is loaded from the scans folder, shrunk for the screen. Boxes are
/// stored in photo pixels and drawn as fractions of the picture, so they land
/// in the right place at any size.
struct ScanPhotoView: View {
  let record: ScanRecord
  /// Longest side to decode the picture at, in pixels.
  var maxPixelSize = 1600

  @State private var image: UIImage?

  var body: some View {
    Group {
      if let image {
        Image(uiImage: image)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .overlay {
            GeometryReader { geometry in
              marks(in: geometry.size)
            }
          }
      } else {
        RoundedRectangle(cornerRadius: 12)
          .fill(.quaternary)
          .aspectRatio(aspectRatio, contentMode: .fit)
          .overlay {
            Text(record.photoFile == nil ? "Photo not saved" : "Loading")
              .foregroundStyle(.secondary)
          }
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .task(id: record.id) {
      image = await Self.load(record, maxPixelSize: maxPixelSize)
    }
    .accessibilityLabel("Scan photo. \(record.spoken)")
  }

  private var aspectRatio: CGFloat {
    let size = record.result.photoSize
    return CGFloat(max(size.width, 1)) / CGFloat(max(size.height, 1))
  }

  @ViewBuilder
  private func marks(in size: CGSize) -> some View {
    let photo = record.result.photoSize
    let sx = size.width / CGFloat(max(photo.width, 1))
    let sy = size.height / CGFloat(max(photo.height, 1))
    let chosen = record.assessment.candidate?.box

    ForEach(record.result.candidates.indices, id: \.self) { index in
      let candidate = record.result.candidates[index]
      // Padded so the box stays visible around a bee only a few points wide.
      Rectangle()
        .stroke(candidate.box == chosen ? Color.green : Color.yellow, lineWidth: candidate.box == chosen ? 3 : 2)
        .frame(width: candidate.box.width * sx + 12, height: candidate.box.height * sy + 12)
        .position(x: candidate.box.midX * sx, y: candidate.box.midY * sy)
    }
    if let dot = record.result.dot?.dot {
      Circle()
        .stroke(Color.cyan, lineWidth: 3)
        .frame(width: dot.diameter * sx + 24, height: dot.diameter * sy + 24)
        .position(x: dot.x * sx, y: dot.y * sy)
    }
  }

  private static func load(_ record: ScanRecord, maxPixelSize: Int) async -> UIImage? {
    guard let url = ScanStore.photoURL(for: record) else { return nil }
    return await Task.detached(priority: .userInitiated) {
      PixelBridge.thumbnail(at: url, maxPixelSize: maxPixelSize).map { UIImage(cgImage: $0) }
    }.value
  }
}

extension Verdict {
  /// A short title for lists: the verdict without the position.
  var title: String {
    switch self {
    case .markedQueen: return "Marked queen"
    case .queenLikely: return "Queen, likely"
    case .possibleQueen(_, let marked): return marked ? "Possible marked queen" : "Possible queen"
    case .notOnThisSide: return "No queen seen"
    case .cantTell: return "Can't tell"
    }
  }
}
