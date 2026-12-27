import CoreGraphics
import Testing
@testable import TapsCore

struct CameraFormatTests {
    @Test func nextCyclesThroughTheFormats() {
        #expect(CameraFormat.fourThree.next == .square)
        #expect(CameraFormat.square.next == .sixteenNine)
        #expect(CameraFormat.sixteenNine.next == .fourThree)
    }

    @Test func titles() {
        #expect(CameraFormat.fourThree.title == "4:3")
        #expect(CameraFormat.square.title == "square")
        #expect(CameraFormat.sixteenNine.title == "16:9")
    }

    @Test func portraitCropsAreCentredAndOriented() {
        let fourThree = CameraFormat.fourThree.cropRect(width: 300, height: 400)
        #expect(abs(fourThree.minX) < 0.001)
        #expect(abs(fourThree.minY) < 0.001)
        #expect(abs(fourThree.width - 300) < 0.001)
        #expect(abs(fourThree.height - 400) < 0.001)

        let square = CameraFormat.square.cropRect(width: 300, height: 400)
        #expect(abs(square.minX) < 0.001)
        #expect(abs(square.minY - 50) < 0.001)
        #expect(abs(square.width - 300) < 0.001)
        #expect(abs(square.height - 300) < 0.001)

        let wide = CameraFormat.sixteenNine.cropRect(width: 300, height: 400)
        #expect(abs(wide.width - 225) < 0.001)
        #expect(abs(wide.height - 400) < 0.001)
        #expect(abs(wide.midX - 150) < 0.001)
        #expect(abs(wide.midY - 200) < 0.001)
    }

    @Test func landscapeCropsAreCentredAndOriented() {
        let fourThree = CameraFormat.fourThree.cropRect(width: 400, height: 300)
        #expect(abs(fourThree.minX) < 0.001)
        #expect(abs(fourThree.minY) < 0.001)
        #expect(abs(fourThree.width - 400) < 0.001)
        #expect(abs(fourThree.height - 300) < 0.001)

        let square = CameraFormat.square.cropRect(width: 400, height: 300)
        #expect(abs(square.minX - 50) < 0.001)
        #expect(abs(square.minY) < 0.001)
        #expect(abs(square.width - 300) < 0.001)
        #expect(abs(square.height - 300) < 0.001)

        let wide = CameraFormat.sixteenNine.cropRect(width: 400, height: 300)
        #expect(abs(wide.width - 400) < 0.001)
        #expect(abs(wide.height - 225) < 0.001)
        #expect(abs(wide.midX - 200) < 0.001)
        #expect(abs(wide.midY - 150) < 0.001)
    }

    @Test func emptySizesGiveEmptyRect() {
        #expect(CameraFormat.square.cropRect(width: 0, height: 100) == .zero)
        #expect(CameraFormat.square.cropRect(width: -1, height: 100) == .zero)
    }
}
