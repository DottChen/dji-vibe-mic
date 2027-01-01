// Vector icons ported from Tabler Icons (MIT License, © Paweł Kuna / Tabler).
// All icons use the canonical 24×24 Tabler viewBox with round caps and joins for unified stroke weight.
import SwiftUI

enum TablerGlyph: String, CaseIterable {
  case bolt
  case boltFilled
  case command
  case waveform
  case sparkles
  case microphone
  case settings
  case link
  case power
  case infoCircle
  case refresh
  case rotateCcw
  case playerPlay
  case playerPause
  case playerStop
  case fileText
  case folder
  case wand
  case usb
  case download
  case key
  case shieldCheck
  case alertTriangle
  case chevronLeft
  case chevronRight
  case check
  case keyboard
  case headphones
  case calendar
  case trash
}

struct TablerIcon: View {
  let glyph: TablerGlyph
  var size: CGFloat = 16
  var strokeWidth: CGFloat = 1.85

  var body: some View {
    if glyph == .boltFilled {
      TablerFilledShape(glyph: glyph)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    } else {
      TablerStrokeShape(glyph: glyph)
        .stroke(
          style: StrokeStyle(
            lineWidth: strokeWidth * (size / 20.0),
            lineCap: .round,
            lineJoin: .round))
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
  }
}

private struct TablerFilledShape: Shape {
  let glyph: TablerGlyph

  func path(in rect: CGRect) -> Path {
    let sx = rect.width / 24.0
    let sy = rect.height / 24.0
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
    }
    var p = Path()
    switch glyph {
    case .boltFilled:
      // Canonical Tabler `bolt` polygon (M13 3l0 7l6 0l-8 11l0 -7l-6 0l8 -11)
      p.move(to: pt(13, 3))
      p.addLine(to: pt(13, 10))
      p.addLine(to: pt(19, 10))
      p.addLine(to: pt(11, 21))
      p.addLine(to: pt(11, 14))
      p.addLine(to: pt(5, 14))
      p.closeSubpath()
    default:
      break
    }
    return p
  }
}

private struct TablerStrokeShape: Shape {
  let glyph: TablerGlyph

  func path(in rect: CGRect) -> Path {
    let sx = rect.width / 24.0
    let sy = rect.height / 24.0
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
    }
    func rRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGRect {
      CGRect(x: rect.minX + x * sx, y: rect.minY + y * sy, width: w * sx, height: h * sy)
    }

    var p = Path()
    switch glyph {
    case .bolt, .boltFilled:
      // Tabler: bolt
      p.move(to: pt(13, 3))
      p.addLine(to: pt(13, 10))
      p.addLine(to: pt(19, 10))
      p.addLine(to: pt(11, 21))
      p.addLine(to: pt(11, 14))
      p.addLine(to: pt(5, 14))
      p.closeSubpath()

    case .command:
      // Tabler: command
      let c = 2.0 * sx
      p.addRoundedRect(in: rRect(5, 5, 4, 4, 2), cornerSize: CGSize(width: c, height: c))
      p.addRoundedRect(in: rRect(15, 5, 4, 4, 2), cornerSize: CGSize(width: c, height: c))
      p.addRoundedRect(in: rRect(5, 15, 4, 4, 2), cornerSize: CGSize(width: c, height: c))
      p.addRoundedRect(in: rRect(15, 15, 4, 4, 2), cornerSize: CGSize(width: c, height: c))
      p.addRect(rRect(9, 9, 6, 6, 0))

    case .waveform:
      // Tabler: audio-waveform (5 clean vertical bars)
      let bars: [(CGFloat, CGFloat, CGFloat)] = [
        (4, 10, 14), (8, 7, 17), (12, 4, 20), (16, 7, 17), (20, 10, 14),
      ]
      for (x, y1, y2) in bars {
        p.move(to: pt(x, y1))
        p.addLine(to: pt(x, y2))
      }

    case .sparkles:
      // Tabler: sparkles
      p.move(to: pt(12, 3))
      p.addQuadCurve(to: pt(19, 10), control: pt(13, 9))
      p.addQuadCurve(to: pt(12, 17), control: pt(13, 11))
      p.addQuadCurve(to: pt(5, 10), control: pt(11, 11))
      p.addQuadCurve(to: pt(12, 3), control: pt(11, 9))
      // Secondary small star
      p.move(to: pt(18.5, 15))
      p.addLine(to: pt(18.5, 20))
      p.move(to: pt(16, 17.5))
      p.addLine(to: pt(21, 17.5))

    case .microphone:
      // Tabler: microphone
      let cap = 3.0 * sx
      p.addRoundedRect(in: rRect(9, 3, 6, 10, 3), cornerSize: CGSize(width: cap, height: cap))
      p.addArc(
        center: pt(12, 11), radius: 6.5 * sx, startAngle: .degrees(10), endAngle: .degrees(170),
        clockwise: false)
      p.move(to: pt(12, 17.5))
      p.addLine(to: pt(12, 21))
      p.move(to: pt(8.5, 21))
      p.addLine(to: pt(15.5, 21))

    case .settings:
      // Tabler: settings (simplified crisp gear + center circle)
      p.addEllipse(in: rRect(9, 9, 6, 6, 3))
      p.addEllipse(in: rRect(4.8, 4.8, 14.4, 14.4, 7.2))
      for deg in stride(from: 0.0, to: 360.0, by: 45.0) {
        let rad = deg * .pi / 180.0
        let x1 = 12 + cos(rad) * 7.4
        let y1 = 12 + sin(rad) * 7.4
        let x2 = 12 + cos(rad) * 9.5
        let y2 = 12 + sin(rad) * 9.5
        p.move(to: pt(x1, y1))
        p.addLine(to: pt(x2, y2))
      }

    case .link:
      // Tabler: circle-dot / link pairing ring
      p.addEllipse(in: rRect(4, 4, 16, 16, 8))
      p.addEllipse(in: rRect(9, 9, 6, 6, 3))

    case .power:
      // Tabler: power
      p.move(to: pt(12, 3.5))
      p.addLine(to: pt(12, 11.5))
      p.addArc(
        center: pt(12, 13), radius: 7.2 * sx, startAngle: .degrees(-52), endAngle: .degrees(232),
        clockwise: false)

    case .infoCircle:
      // Tabler: info-circle
      p.addEllipse(in: rRect(3, 3, 18, 18, 9))
      p.move(to: pt(12, 8.2))
      p.addLine(to: pt(12, 8.3))
      p.move(to: pt(11, 12))
      p.addLine(to: pt(12, 12))
      p.addLine(to: pt(12, 16))
      p.addLine(to: pt(13, 16))

    case .refresh:
      // Tabler: refresh
      p.addArc(
        center: pt(12, 12), radius: 7.5 * sx, startAngle: .degrees(-150), endAngle: .degrees(130),
        clockwise: false)
      p.move(to: pt(17.5, 4.5))
      p.addLine(to: pt(19.5, 8.5))
      p.addLine(to: pt(15.2, 8.8))

    case .rotateCcw:
      // Tabler: rotate-ccw
      p.addArc(
        center: pt(12, 12), radius: 7.5 * sx, startAngle: .degrees(-145), endAngle: .degrees(145),
        clockwise: false)
      p.move(to: pt(5, 4.5))
      p.addLine(to: pt(5, 9.2))
      p.addLine(to: pt(9.7, 9.2))

    case .playerPlay:
      // Tabler: player-play
      p.move(to: pt(7, 4.5))
      p.addLine(to: pt(19, 12))
      p.addLine(to: pt(7, 19.5))
      p.closeSubpath()

    case .playerPause:
      // Tabler: player-pause
      let cr = 1.2 * sx
      p.addRoundedRect(in: rRect(6, 5, 4, 14, 1.2), cornerSize: CGSize(width: cr, height: cr))
      p.addRoundedRect(in: rRect(14, 5, 4, 14, 1.2), cornerSize: CGSize(width: cr, height: cr))

    case .playerStop:
      // Tabler: player-stop
      let cr = 2.0 * sx
      p.addRoundedRect(in: rRect(5, 5, 14, 14, 2), cornerSize: CGSize(width: cr, height: cr))

    case .fileText:
      // Tabler: file-text
      p.move(to: pt(14, 3))
      p.addLine(to: pt(14, 7))
      p.addQuadCurve(to: pt(15, 8), control: pt(14, 8))
      p.addLine(to: pt(19, 8))
      p.move(to: pt(17, 21))
      p.addLine(to: pt(7, 21))
      p.addQuadCurve(to: pt(5, 19), control: pt(5, 21))
      p.addLine(to: pt(5, 5))
      p.addQuadCurve(to: pt(7, 3), control: pt(5, 3))
      p.addLine(to: pt(14, 3))
      p.addLine(to: pt(19, 8))
      p.addLine(to: pt(19, 19))
      p.addQuadCurve(to: pt(17, 21), control: pt(19, 21))
      p.move(to: pt(9, 13))
      p.addLine(to: pt(15, 13))
      p.move(to: pt(9, 17))
      p.addLine(to: pt(13, 17))

    case .folder:
      // Tabler: folder
      p.move(to: pt(5, 4))
      p.addLine(to: pt(9, 4))
      p.addLine(to: pt(12, 7))
      p.addLine(to: pt(19, 7))
      p.addQuadCurve(to: pt(21, 9), control: pt(21, 7))
      p.addLine(to: pt(21, 18))
      p.addQuadCurve(to: pt(19, 20), control: pt(21, 20))
      p.addLine(to: pt(5, 20))
      p.addQuadCurve(to: pt(3, 18), control: pt(3, 20))
      p.addLine(to: pt(3, 6))
      p.addQuadCurve(to: pt(5, 4), control: pt(3, 4))

    case .wand:
      // Tabler: wand
      p.move(to: pt(6, 21))
      p.addLine(to: pt(21, 6))
      p.addLine(to: pt(18, 3))
      p.addLine(to: pt(3, 18))
      p.closeSubpath()
      p.move(to: pt(15, 6))
      p.addLine(to: pt(18, 9))
      p.move(to: pt(9, 4))
      p.addLine(to: pt(9, 7))
      p.move(to: pt(7.5, 5.5))
      p.addLine(to: pt(10.5, 5.5))

    case .usb:
      // Tabler: usb
      p.addEllipse(in: rRect(10.5, 17.5, 3, 3, 1.5))
      p.move(to: pt(12, 17.5))
      p.addLine(to: pt(12, 4.5))
      p.move(to: pt(10, 6.5))
      p.addLine(to: pt(12, 4.5))
      p.addLine(to: pt(14, 6.5))
      p.move(to: pt(12, 14))
      p.addLine(to: pt(8, 11.5))
      p.addLine(to: pt(8, 9.5))
      p.move(to: pt(12, 12.5))
      p.addLine(to: pt(16, 10))
      p.addLine(to: pt(16, 8))

    case .download:
      // Tabler: download
      p.move(to: pt(4, 17))
      p.addLine(to: pt(4, 19))
      p.addQuadCurve(to: pt(6, 21), control: pt(4, 21))
      p.addLine(to: pt(18, 21))
      p.addQuadCurve(to: pt(20, 19), control: pt(20, 21))
      p.addLine(to: pt(20, 17))
      p.move(to: pt(7, 11))
      p.addLine(to: pt(12, 16))
      p.addLine(to: pt(17, 11))
      p.move(to: pt(12, 4))
      p.addLine(to: pt(12, 16))

    case .key:
      // Tabler: key
      p.addEllipse(in: rRect(12.5, 3.5, 8, 8, 4))
      p.move(to: pt(13.5, 10.5))
      p.addLine(to: pt(4, 20))
      p.move(to: pt(6.5, 17.5))
      p.addLine(to: pt(9, 20))
      p.move(to: pt(9.5, 14.5))
      p.addLine(to: pt(12, 17))

    case .shieldCheck:
      // Tabler: shield-check
      p.move(to: pt(12, 3))
      p.addLine(to: pt(19, 6))
      p.addLine(to: pt(19, 11.5))
      p.addQuadCurve(to: pt(12, 21), control: pt(19, 17.5))
      p.addQuadCurve(to: pt(5, 11.5), control: pt(5, 17.5))
      p.addLine(to: pt(5, 6))
      p.closeSubpath()
      p.move(to: pt(9, 12))
      p.addLine(to: pt(11, 14))
      p.addLine(to: pt(15.5, 9.5))

    case .alertTriangle:
      // Tabler: alert-triangle
      p.move(to: pt(12, 4))
      p.addLine(to: pt(21, 19.5))
      p.addLine(to: pt(3, 19.5))
      p.closeSubpath()
      p.move(to: pt(12, 10))
      p.addLine(to: pt(12, 13.5))
      p.move(to: pt(12, 16.5))
      p.addLine(to: pt(12, 16.6))

    case .chevronLeft:
      // Tabler: chevron-left
      p.move(to: pt(15, 6))
      p.addLine(to: pt(9, 12))
      p.addLine(to: pt(15, 18))

    case .chevronRight:
      // Tabler: chevron-right
      p.move(to: pt(9, 6))
      p.addLine(to: pt(15, 12))
      p.addLine(to: pt(9, 18))

    case .check:
      // Tabler: check
      p.move(to: pt(5, 12))
      p.addLine(to: pt(10, 17))
      p.addLine(to: pt(19, 7))

    case .keyboard:
      // Tabler: keyboard
      let cr = 2.0 * sx
      p.addRoundedRect(in: rRect(2.5, 6, 19, 12, 2), cornerSize: CGSize(width: cr, height: cr))
      p.move(to: pt(6, 10))
      p.addLine(to: pt(6.1, 10))
      p.move(to: pt(10, 10))
      p.addLine(to: pt(10.1, 10))
      p.move(to: pt(14, 10))
      p.addLine(to: pt(14.1, 10))
      p.move(to: pt(18, 10))
      p.addLine(to: pt(18.1, 10))
      p.move(to: pt(8, 14))
      p.addLine(to: pt(16, 14))

    case .headphones:
      // Tabler: headphones
      let cr = 2.0 * sx
      p.addRoundedRect(in: rRect(4, 13, 4, 7, 2), cornerSize: CGSize(width: cr, height: cr))
      p.addRoundedRect(in: rRect(16, 13, 4, 7, 2), cornerSize: CGSize(width: cr, height: cr))
      p.move(to: pt(4, 15))
      p.addLine(to: pt(4, 12))
      p.addArc(
        center: pt(12, 12), radius: 8 * sx, startAngle: .degrees(180), endAngle: .degrees(0),
        clockwise: false)
      p.addLine(to: pt(20, 15))

    case .calendar:
      // Tabler: calendar
      let cr = 2.0 * sx
      p.addRoundedRect(in: rRect(4, 5, 16, 16, 2), cornerSize: CGSize(width: cr, height: cr))
      p.move(to: pt(16, 3))
      p.addLine(to: pt(16, 7))
      p.move(to: pt(8, 3))
      p.addLine(to: pt(8, 7))
      p.move(to: pt(4, 11))
      p.addLine(to: pt(20, 11))

    case .trash:
      // Tabler: trash
      p.move(to: pt(4, 7))
      p.addLine(to: pt(20, 7))
      p.move(to: pt(10, 11))
      p.addLine(to: pt(10, 17))
      p.move(to: pt(14, 11))
      p.addLine(to: pt(14, 17))
      p.move(to: pt(5, 7))
      p.addLine(to: pt(6, 19))
      p.addQuadCurve(to: pt(8, 21), control: pt(6.1, 21))
      p.addLine(to: pt(16, 21))
      p.addQuadCurve(to: pt(18, 19), control: pt(17.9, 21))
      p.addLine(to: pt(19, 7))
      p.move(to: pt(9, 7))
      p.addLine(to: pt(9, 4))
      p.addQuadCurve(to: pt(10, 3), control: pt(9, 3))
      p.addLine(to: pt(14, 3))
      p.addQuadCurve(to: pt(15, 4), control: pt(15, 3))
      p.addLine(to: pt(15, 7))
    }
    return p
  }
}
