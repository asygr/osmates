import CoreVideo
import OSMatesDomain
import Testing

@testable import OSMatesVideo

// A view shows the machine's sRGB values: its canvas names their curve in both of a capture's formats (ADR-0174).
@Suite struct ViewColorTests {
    @Test(arguments: [CapturePixelFormat.bgra, .yuv420v])
    func aCanvasNamesBT709PixelsWithSRGBsCurve(_ format: CapturePixelFormat) throws {
        let canvas = ViewCanvasBuffer()
        try #require(canvas.reset(to: ViewPixels(width: 320, height: 240), format: format))
        let named = canvas.withCanvas { buffer in
            [
                kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey,
            ].map { CVBufferCopyAttachment(buffer, $0, nil) as? String }
        }
        #expect(
            named == [
                kCVImageBufferColorPrimaries_ITU_R_709_2 as String, kCVImageBufferTransferFunction_sRGB as String,
                kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String,
            ])
    }
}
