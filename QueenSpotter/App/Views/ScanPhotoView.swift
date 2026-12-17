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

  /// Pictures already decoded, so scrolling History back and forth does not
  /// read them again. The system empties it when memory is short.
  private static let cache: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.countLimit = 120
    cache.totalCostLimit = 64_000_000
    return cache
  }()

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
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Scan photo. \(record.spoken) \(record.picturedMarks)")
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
      // Numbered as in the list under the photo. Too small to read in a row
      // of the History list, so left out there.
      if maxPixelSize >= 1000 {
        Text("\(index + 1)")
          .font(.caption.bold())
          .foregroundStyle(.white)
          .padding(.horizontal, 4)
          .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
          .position(
            x: candidate.box.midX * sx,
            y: max(candidate.box.minY * sy - 16, 10))
      }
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
    let key = "\(record.id.uuidString) \(maxPixelSize)" as NSString
    if let known = cache.object(forKey: key) { return known }
    let loaded = await Task.detached(priority: .userInitiated) {
      PixelBridge.thumbnail(at: url, maxPixelSize: maxPixelSize).map { UIImage(cgImage: $0) }
    }.value
    if let loaded, let pixels = loaded.cgImage {
      cache.setObject(loaded, forKey: key, cost: pixels.bytesPerRow * pixels.height)
    }
    return loaded
  }
}

/// The photo filling the screen, to pinch larger and drag about: a queen is a
/// few points long when the whole frame is in view.
struct ZoomedPhotoView: View {
  let record: ScanRecord
  @Environment(\.dismiss) private var dismiss
  @State private var zoom: CGFloat = 1
  /// The zoom when the current pinch began.
  @State private var settled: CGFloat = 1

  var body: some View {
    NavigationStack {
      GeometryReader { geometry in
        ScrollView([.horizontal, .vertical]) {
          ScanPhotoView(record: record, maxPixelSize: 4096)
            .frame(width: geometry.size.width * zoom)
        }
        .simultaneousGesture(
          MagnifyGesture()
            .onChanged { zoom = min(max(settled * $0.magnification, 1), 8) }
            .onEnded { _ in settled = zoom })
      }
      .navigationTitle("Photo")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button(zoom > 1 ? "Whole photo" : "Enlarge") {
            zoom = zoom > 1 ? 1 : 4
            settled = zoom
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("Done") { dismiss() }
        }
      }
    }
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
