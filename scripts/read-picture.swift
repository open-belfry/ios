// The words on a picture, one line each (scripts/store-check.sh, on the Mac): swift read-picture.swift FILE.png
import AppKit
import Vision

guard CommandLine.arguments.count > 1, let image = NSImage(contentsOfFile: CommandLine.arguments[1]),
      let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { print("no picture"); exit(1) }
let ask = VNRecognizeTextRequest()
ask.recognitionLevel = .accurate
ask.usesLanguageCorrection = false
try VNImageRequestHandler(cgImage: cg).perform([ask])
for line in ask.results ?? [] { print(line.topCandidates(1).first?.string ?? "") }
