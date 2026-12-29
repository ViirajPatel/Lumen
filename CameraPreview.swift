import SwiftUI
import UIKit

final class CameraPreviewModel: ObservableObject {
    @Published var image: UIImage?
}

struct CameraPreview: View {
    @ObservedObject var model: CameraPreviewModel

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                if let image = model.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }
}
