//
//  AttentionFeatures.swift
//  Glance
//
//  Face features for one webcam frame, measured with Apple Vision. The app uses
//  them live; the vision_features tool in eval/attention runs the same code over
//  recorded sessions to make the training CSVs, so training and the app always
//  see identical numbers.
//
//  Columns match eval/attention/README.md. Geometry follows features_mp.py:
//  image coordinates with y pointing down, "l" is the subject's left eye (the
//  one on the image's right).
//

import CoreGraphics
import CoreVideo
import Vision

struct AttentionFeatures {
    /// Feature columns, in CSV order.
    static let columns = [
        "face_present", "yaw", "pitch", "roll",
        "face_x", "face_y", "face_w", "face_h",
        "pupil_lx", "pupil_ly", "pupil_rx", "pupil_ry",
        "eye_open_l", "eye_open_r",
    ]

    var facePresent = false
    var yaw: Double?
    var pitch: Double?
    var roll: Double?
    var faceX: Double?
    var faceY: Double?
    var faceW: Double?
    var faceH: Double?
    var pupilLX: Double?
    var pupilLY: Double?
    var pupilRX: Double?
    var pupilRY: Double?
    var eyeOpenL: Double?
    var eyeOpenR: Double?

    /// Values in `columns` order. Nil means missing (no face, or that part wasn't found).
    var values: [Double?] {
        [facePresent ? 1 : 0, yaw, pitch, roll,
         faceX, faceY, faceW, faceH,
         pupilLX, pupilLY, pupilRX, pupilRY,
         eyeOpenL, eyeOpenR]
    }

    /// Value of one column by name, e.g. "yaw".
    func value(_ column: String) -> Double? {
        guard let index = Self.columns.firstIndex(of: column) else { return nil }
        return values[index]
    }
}

enum AttentionFeatureExtractor {
    static func features(in pixelBuffer: CVPixelBuffer) -> AttentionFeatures {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        return run(handler, width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
    }

    static func features(in image: CGImage) -> AttentionFeatures {
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        return run(handler, width: image.width, height: image.height)
    }

    private static func run(_ handler: VNImageRequestHandler, width: Int, height: Int) -> AttentionFeatures {
        // Revision 3 of the rectangles request gives continuous yaw, pitch and roll.
        let rectangles = VNDetectFaceRectanglesRequest()
        rectangles.revision = VNDetectFaceRectanglesRequestRevision3
        let landmarks = VNDetectFaceLandmarksRequest()
        landmarks.revision = VNDetectFaceLandmarksRequestRevision3
        do {
            try handler.perform([rectangles, landmarks])
        } catch {
            return AttentionFeatures()
        }

        // The user is the largest face in view.
        func area(_ face: VNFaceObservation) -> CGFloat { face.boundingBox.width * face.boundingBox.height }
        guard let face = (landmarks.results ?? []).max(by: { area($0) < area($1) })
            ?? (rectangles.results ?? []).max(by: { area($0) < area($1) })
        else { return AttentionFeatures() }
        // Angles from the rectangles request's matching face (the one overlapping most).
        let angles = (rectangles.results ?? []).max {
            $0.boundingBox.intersection(face.boundingBox).area < $1.boundingBox.intersection(face.boundingBox).area
        } ?? face

        var features = AttentionFeatures()
        features.facePresent = true
        features.yaw = (angles.yaw ?? face.yaw)?.doubleValue
        features.pitch = (angles.pitch ?? face.pitch)?.doubleValue
        features.roll = (angles.roll ?? face.roll)?.doubleValue

        // Vision's box has its origin at the bottom left; the CSVs use the top left.
        let box = face.boundingBox
        features.faceX = box.minX
        features.faceY = 1 - box.maxY
        features.faceW = box.width
        features.faceH = box.height

        guard let marks = face.landmarks else { return features }
        let size = CGSize(width: width, height: height)
        func points(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
            // Flip to y-down image coordinates, like features_mp.py.
            (region?.pointsInImage(imageSize: size) ?? []).map { CGPoint(x: $0.x, y: size.height - $0.y) }
        }

        // Pair each eye outline with its pupil, then name them by image position.
        var eyes: [(contour: [CGPoint], pupil: CGPoint?)] = [
            (points(marks.leftEye), points(marks.leftPupil).first),
            (points(marks.rightEye), points(marks.rightPupil).first),
        ].filter { $0.contour.count >= 4 }
        eyes.sort { meanX($0.contour) < meanX($1.contour) }
        guard eyes.count == 2 else { return features }

        // Image-right eye is the subject's left ("l").
        if let right = eyeFeatures(contour: eyes[0].contour, pupil: eyes[0].pupil) {
            features.pupilRX = right.0
            features.pupilRY = right.1
            features.eyeOpenR = right.2
        }
        if let left = eyeFeatures(contour: eyes[1].contour, pupil: eyes[1].pupil) {
            features.pupilLX = left.0
            features.pupilLY = left.1
            features.eyeOpenL = left.2
        }
        return features
    }

    /// (pupil_x, pupil_y, openness) for one eye, as in features_mp.eye_features: the
    /// pupil's position along and across the corner-to-corner axis, and the outline's
    /// height across that axis, all divided by the eye's width.
    static func eyeFeatures(contour: [CGPoint], pupil: CGPoint?) -> (Double?, Double?, Double)? {
        guard let left = contour.min(by: { $0.x < $1.x }), let right = contour.max(by: { $0.x < $1.x }) else { return nil }
        let width = hypot(right.x - left.x, right.y - left.y)
        guard width > 1e-6 else { return nil }
        let u = CGPoint(x: (right.x - left.x) / width, y: (right.y - left.y) / width)
        let v = CGPoint(x: -u.y, y: u.x) // perpendicular, pointing down in the image
        let centre = CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2)
        func dot(_ a: CGPoint, _ b: CGPoint) -> CGFloat { a.x * b.x + a.y * b.y }

        let across = contour.map { dot(CGPoint(x: $0.x - centre.x, y: $0.y - centre.y), v) }
        let openness = Double(((across.max() ?? 0) - (across.min() ?? 0)) / width)
        guard let pupil else { return (nil, nil, openness) }
        let px = Double(dot(CGPoint(x: pupil.x - left.x, y: pupil.y - left.y), u) / width)
        let py = Double(dot(CGPoint(x: pupil.x - centre.x, y: pupil.y - centre.y), v) / width)
        return (px, py, openness)
    }

    private static func meanX(_ points: [CGPoint]) -> CGFloat {
        points.reduce(0) { $0 + $1.x } / CGFloat(max(points.count, 1))
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
