import Foundation
import Vision
import CoreImage
import UIKit

// 1. Data model to hold the text and its position on the card
struct RecognizedBlock {
    let text: String
    let boundingBox: CGRect // Normalized: (0.0, 0.0) is bottom-left, (1.0, 1.0) is top-right
}

class OCRService {
    // 2. The missing async function called by CameraManager
    func extractText(from image: UIImage) async -> [RecognizedBlock] {
        guard let cgImage = image.cgImage else { return [] }
        
        return await withCheckedContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                guard error == nil,
                      let observations = request.results as? [VNRecognizedTextObservation] else {
                    continuation.resume(returning: [])
                    return
                }
                
                let blocks = observations.compactMap { observation -> RecognizedBlock? in
                    guard let topCandidate = observation.topCandidates(1).first else { return nil }
                    return RecognizedBlock(
                        text: topCandidate.string,
                        boundingBox: observation.boundingBox
                    )
                }
                
                continuation.resume(returning: blocks)
            }
            
            // Text recognition settings for card scans
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false // Preserves card numbers and stylized names
            
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            do {
                try handler.perform([request])
            } catch {
                print("Vision text extraction failed: \(error)")
                continuation.resume(returning: [])
            }
        }
    }
}
