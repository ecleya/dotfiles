import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
if args.count < 6 {
    exit(1)
}

let inputPath = args[1]
let outputPath = args[2]
let zoom = max(1.0, Double(args[3]) ?? 1.0)
let panX = min(1.0, max(0.0, Double(args[4]) ?? 0.5))
let panY = min(1.0, max(0.0, Double(args[5]) ?? 0.5))
let paneCols = args.count >= 7 ? max(10.0, Double(args[6]) ?? 80.0) : 80.0
let paneRows = args.count >= 8 ? max(10.0, Double(args[7]) ?? 40.0) : 40.0

// 현재 터미널(/dev/tty)의 실제 물리 픽셀 셀 크기를 조회하여 프리뷰 영역의 정확한 픽셀 크기 계산
var cellW = 18.0
var cellH = 36.0
let ttyFd = Darwin.open("/dev/tty", O_RDONLY | O_NOCTTY)
if ttyFd >= 0 {
    var ws = winsize()
    if ioctl(ttyFd, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0 && ws.ws_row > 0 && ws.ws_xpixel > 0 && ws.ws_ypixel > 0 {
        cellW = Double(ws.ws_xpixel) / Double(ws.ws_col)
        cellH = Double(ws.ws_ypixel) / Double(ws.ws_row)
    }
    Darwin.close(ttyFd)
}

let panePixelW = max(100.0, paneCols * cellW)
let panePixelH = max(100.0, paneRows * cellH)

let inputUrl = URL(fileURLWithPath: inputPath)
guard let src = CGImageSourceCreateWithURL(inputUrl as CFURL, nil) else {
    exit(2)
}

let opts: [CFString: Any] = [
    kCGImageSourceCreateThumbnailFromImageAlways: true,
    kCGImageSourceCreateThumbnailWithTransform: true,
    kCGImageSourceShouldCacheImmediately: true,
    kCGImageSourceThumbnailMaxPixelSize: 4096
]

guard let fullImage = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
    exit(3)
}

let imgW = Double(fullImage.width)
let imgH = Double(fullImage.height)

// 1. 초기 상태(zoom = 1.0)에서 프리뷰 패널 안에 들어가는 기준 픽셀 크기(initW, initH) 계산
//    작은 이미지는 원본 크기 그대로(최대 1.0배), 큰 이미지는 패널 크기에 맞게 축소된 크기가 1.0x 기준이 됨
let initScale = min(1.0, min(panePixelW / imgW, panePixelH / imgH))
let initW = imgW * initScale
let initH = imgH * initScale

// 2. 현재 줌 배율(1.25x 단위 등)을 초기 크기(initW, initH)에 정확히 비례하여 곱함
let virtualW = initW * zoom
let virtualH = initH * zoom

// 3. 실제 출력할 캔버스 픽셀 크기는 프리뷰 패널 크기를 넘지 않도록 클램핑
let outW = max(1, Int(min(panePixelW, virtualW).rounded()))
let outH = max(1, Int(min(panePixelH, virtualH).rounded()))

// 4. 패널을 넘어가는 부분만 원본 이미지에서 비례하여 크롭 (패널보다 작을 때는 크롭 없이 전체 이미지가 확대됨)
let visibleFractionX = min(1.0, Double(outW) / max(1.0, virtualW))
let visibleFractionY = min(1.0, Double(outH) / max(1.0, virtualH))

let cropW = max(1.0, imgW * visibleFractionX)
let cropH = max(1.0, imgH * visibleFractionY)

let maxX = max(0.0, imgW - cropW)
let maxY = max(0.0, imgH - cropH)

let rectX = (maxX * panX).rounded()
let rectY = (maxY * panY).rounded()
let cropRect = CGRect(
    x: rectX,
    y: rectY,
    width: min(imgW - rectX, cropW.rounded()),
    height: min(imgH - rectY, cropH.rounded())
)

guard let cropped = fullImage.cropping(to: cropRect) else {
    exit(4)
}

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: outW,
    height: outH,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    exit(5)
}

ctx.interpolationQuality = .high
ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))

guard let scaledImage = ctx.makeImage() else {
    exit(6)
}

let outUrl = URL(fileURLWithPath: outputPath)
guard let dest = CGImageDestinationCreateWithURL(outUrl as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
    exit(7)
}

let destOpts: [CFString: Any] = [
    kCGImageDestinationLossyCompressionQuality: 0.92
]
CGImageDestinationAddImage(dest, scaledImage, destOpts as CFDictionary)
if !CGImageDestinationFinalize(dest) {
    exit(8)
}
