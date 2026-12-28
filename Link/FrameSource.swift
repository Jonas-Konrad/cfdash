// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import CoreVideo

/// Source of the picture sent to the bike: the app's own drawing or the iPhone screen
/// (broadcast extension). Delivers BGRA frames of the requested size to `sink`.
protocol FrameSource: AnyObject {
    func start()
    func stop()
}

typealias FrameSourceFactory = (_ width: Int, _ height: Int, _ fps: Int, _ sink: @escaping (CVPixelBuffer) -> Void) -> FrameSource
