import Foundation
import OCRKit

// Monarch OCR: the text reader Monarch and Monarch Shot share (see OCRWorker). Background only:
// started by Monarch or Monarch Shot at launch (or by the first read), and gone a couple of
// minutes after both have quit.
TextRecognitionChild.runIfRequested()
OCRWorker.serve()
