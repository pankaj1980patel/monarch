import Foundation
import OCRKit

// Monarch OCR: the text reader Monarch and Monarch Shot share (see OCRWorker). Background only:
// started by whichever app reads text first, and gone after half an hour without a read.
TextRecognitionChild.runIfRequested()
OCRWorker.serve()
