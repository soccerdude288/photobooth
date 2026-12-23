import Testing
@testable import PhotoboothPOC

@MainActor
struct HDMIPreviewSourceTests {
    @Test func everyScreenSharesOnePreviewView() {
        let source = HDMIPreviewSource(hdmi: HDMICapture(), camera: CameraController())
        let first = source.sharedPreviewView()
        let second = source.sharedPreviewView()
        #expect(first === second)
        #expect((first as? HDMIPreview.PreviewView)?.previewLayer.session === source.hdmi.session)
    }
}
